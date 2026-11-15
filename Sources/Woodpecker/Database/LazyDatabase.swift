import FluentSQLiteDriver
import Foundation

/// Opens and migrates a ``DatabaseManager`` lazily on first use, retries cleanly if opening
/// fails, and runs every operation and ``shutdown()`` one at a time in FIFO order.
///
/// Serializing operations keeps concurrent callers from racing migrations or colliding on
/// check-then-insert writes, and prevents ``shutdown()`` from closing the database while an
/// in-flight query is still running on NIO.
public actor LazyDatabase {
  private let manager: DatabaseManager
  private let migrations: [any Migration]
  private let directoryURL: URL?
  private let onOpen: (@Sendable (any Database) async throws -> Void)?
  private let onOpenError: (@Sendable (any Error) -> Void)?
  private var hasRegisteredMigrations = false
  private var openDatabase: (any Database)?
  private var waitForLastStep: (@Sendable () async -> Void)?

  /// Creates a lazy database backed by the SQLite file at `databaseURL`.
  ///
  /// When opened, the parent directory of `databaseURL` is created if needed.
  ///
  /// - Parameters:
  ///   - databaseURL: The file URL where the SQLite database is stored.
  ///   - migrations: The Fluent migrations to register once and run when opening.
  ///   - logLevel: The level for database and migration logs.
  ///   - onOpen: An optional hook run against the database immediately after ``DatabaseManager/start()`` succeeds.
  ///   - onOpenError: An optional callback invoked when opening or migrating the database fails.
  public init(
    databaseURL: URL,
    migrations: [any Migration] = [],
    logLevel: Logger.Level? = nil,
    onOpen: (@Sendable (any Database) async throws -> Void)? = nil,
    onOpenError: (@Sendable (any Error) -> Void)? = nil
  ) {
    self.manager = DatabaseManager(
      configuration: SQLiteConfiguration(storage: .file(path: databaseURL.path)),
      logLevel: logLevel
    )
    self.migrations = migrations
    self.directoryURL = databaseURL.deletingLastPathComponent()
    self.onOpen = onOpen
    self.onOpenError = onOpenError
  }

  /// Creates a lazy database with an explicit ``SQLiteConfiguration`` (such as `.memory`).
  ///
  /// - Parameters:
  ///   - configuration: The SQLite configuration to pass to ``DatabaseManager``.
  ///   - migrations: The Fluent migrations to register once and run when opening.
  ///   - logLevel: The level for database and migration logs.
  ///   - onOpen: An optional hook run against the database immediately after ``DatabaseManager/start()`` succeeds.
  ///   - onOpenError: An optional callback invoked when opening or migrating the database fails.
  public init(
    configuration: sending SQLiteConfiguration,
    migrations: [any Migration] = [],
    logLevel: Logger.Level? = nil,
    onOpen: (@Sendable (any Database) async throws -> Void)? = nil,
    onOpenError: (@Sendable (any Error) -> Void)? = nil
  ) {
    self.manager = DatabaseManager(configuration: configuration, logLevel: logLevel)
    self.migrations = migrations
    self.directoryURL = nil
    self.onOpen = onOpen
    self.onOpenError = onOpenError
  }

  /// Opens and migrates the database if it is not already open.
  public func prepare() async throws {
    try await withDatabase { _ in }
  }

  /// Runs `operation` against the open database after all earlier queued operations complete,
  /// opening and migrating the database first if needed.
  public func withDatabase<Result: Sendable>(
    _ operation: @escaping @Sendable (any Database) async throws -> Result
  ) async throws -> Result {
    let previous = waitForLastStep
    let step = Task { () async throws -> Result in
      await previous?()
      try Task.checkCancellation()
      let database = try await self.openIfNeeded()
      try Task.checkCancellation()
      return try await operation(database)
    }
    waitForLastStep = { _ = await step.result }
    return try await withTaskCancellationHandler {
      try await step.value
    } onCancel: {
      step.cancel()
    }
  }

  /// Closes the database after all earlier queued operations finish and waits for its threads
  /// to stop. A later call to ``withDatabase(_:)`` or ``prepare()`` opens it again.
  public func shutdown() async {
    let previous = waitForLastStep
    let step = Task {
      await previous?()
      self.openDatabase = nil
      await self.manager.shutdown()
    }
    waitForLastStep = { await step.value }
    await step.value
  }

  private func openIfNeeded() async throws -> any Database {
    if let openDatabase {
      return openDatabase
    }
    if !hasRegisteredMigrations {
      hasRegisteredMigrations = true
      await manager.add(migrations: migrations)
    }
    do {
      if let directoryURL {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
      }
      try await manager.start()
      let database: any Database
      do {
        database = try await manager.database()
        if let onOpen {
          try await onOpen(database)
        }
      } catch {
        await manager.shutdown()
        throw error
      }
      openDatabase = database
      return database
    } catch {
      onOpenError?(error)
      throw error
    }
  }
}

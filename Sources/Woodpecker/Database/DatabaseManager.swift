import FluentSQLiteDriver
import Foundation

/// The Database Manager is responsible for managing the local database.
public actor DatabaseManager {
  private let configuration: SQLiteConfiguration
  private var eventLoopGroup: EventLoopGroup?
  private var threadPool: NIOThreadPool?
  private var databases: Databases?
  private var logger: Logger = Logger(label: "database.logger")
  private var migrations = Migrations()
  private var migrator: Migrator {
    guard let databases = databases, let eventLoop = eventLoopGroup?.next() else {
      fatalError("DatabaseManager not setup. Call `start` before using.")
    }

    return Migrator(
      databases: databases,
      migrations: migrations,
      logger: logger,
      on: eventLoop)
  }

  public func database() -> Database {
    guard let eventLoop = eventLoopGroup?.next() else {
      fatalError("DatabaseManager not setup. Call `start` before using.")
    }

    guard let database = databases?.database(logger: logger, on: eventLoop) else {
      fatalError("Database does not exist.")
    }

    return database
  }

  /// - Parameters:
  ///   - configuration: Where the SQLite database lives.
  ///   - logLevel: The level for database and migration logs. Defaults to `.trace` in debug
  ///     builds, which logs every query; command-line tools should pass a quieter level.
  public init(configuration: SQLiteConfiguration = .defaultConfiguration(), logLevel: Logger.Level? = nil) {
    self.configuration = configuration
    #if DEBUG
      logger.logLevel = .trace
    #endif
    if let logLevel {
      logger.logLevel = logLevel
    }
  }

  /// Only starts shutting down. Waiting here would block whichever thread releases the manager,
  /// often a Swift concurrency thread, and NIO finishes its shutdown on `DispatchQueue.global()`,
  /// which a loaded process can starve: a blocking deinit can then hang forever. Call `shutdown()`
  /// to wait for it.
  deinit {
    let (databases, threadPool, eventLoopGroup, logger) = (databases, threadPool, eventLoopGroup, logger)
    guard databases != nil || threadPool != nil || eventLoopGroup != nil else { return }
    Task.detached {
      await Self.shutDown(databases: databases, threadPool: threadPool, eventLoopGroup: eventLoopGroup, logger: logger)
    }
  }

  /// Closes the database and stops the manager's threads, returning once they have stopped.
  /// Calling it again does nothing; calling `start` afterwards starts the manager again.
  public func shutdown() async {
    let (databases, threadPool, eventLoopGroup) = (databases, threadPool, eventLoopGroup)
    self.databases = nil
    self.threadPool = nil
    self.eventLoopGroup = nil
    await Self.shutDown(databases: databases, threadPool: threadPool, eventLoopGroup: eventLoopGroup, logger: logger)
  }

  private static func shutDown(
    databases: Databases?, threadPool: NIOThreadPool?, eventLoopGroup: EventLoopGroup?, logger: Logger
  ) async {
    await databases?.shutdownAsync()
    do {
      try await threadPool?.shutdownGracefully()
    } catch {
      logger.log(level: .error, "\(error.localizedDescription)")
    }
    do {
      try await eventLoopGroup?.shutdownGracefully()
    } catch {
      logger.log(level: .error, "\(error.localizedDescription)")
    }
  }

  /// Starts the database manager and all of its dependencies. Must be called before use.
  public func start() async throws {
    guard databases == nil else { return }
    
    // Priority passed explicitly to prevent thread sanitizer warning.
    // EventLoopGroup's init uses a dispatch queue with the default priority.
    await Task(priority: .medium) {
      let eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 2)
      self.eventLoopGroup = eventLoopGroup
      let threadPool = NIOThreadPool(numberOfThreads: 2)
      threadPool.start()
      self.threadPool = threadPool
      let databases = Databases(threadPool: threadPool, on: eventLoopGroup)
      databases.use(.sqlite(configuration), as: .sqlite)
      databases.default(to: .sqlite)
      self.databases = databases
    }.value
    try await migrator.setupIfNeeded().get()
    try await migrator.prepareBatch().get()
  }

  /// Add migrations to be run on the database when `start` is called.
  public func add(migrations: [any Migration]) {
    self.migrations.add(migrations)
  }

  /// Add a migration to be run on the database when `start` is called.
  public func add(migration: any Migration) {
    self.migrations.add(migration)
  }

  /// Revert all migrations.
  public func revert() async throws {
    try await migrator.revertAllBatches().get()
  }

  /// Clear all data from the database and rebuild.
  public func reset() async throws {
    try await revert()
    try await migrator.setupIfNeeded().get()
    try await migrator.prepareBatch().get()
  }
}

extension SQLiteConfiguration {
  public static func defaultConfiguration() -> SQLiteConfiguration {
    SQLiteConfiguration(
      storage: .file(path: URL.documentsDirectory.appendingPathComponent("database").absoluteString)
    )
  }
}

import FluentSQLiteDriver
import Foundation

/// The Database Manager is responsible for managing the local database.
public actor DatabaseManager {
  private let configuration: SQLiteConfiguration
  private var eventLoopGroup: EventLoopGroup?
  private var threadPool: NIOThreadPool?
  private var databases: Databases?
  private var startTask: Task<Void, any Error>?
  private var logger: Logger = Logger(label: "database.logger")
  private var migrations = Migrations()

  private func migrator() throws -> Migrator {
    guard let databases = databases, let eventLoop = eventLoopGroup?.next() else {
      throw DatabaseManagerError.notStarted
    }

    return Migrator(
      databases: databases,
      migrations: migrations,
      logger: logger,
      on: eventLoop)
  }

  /// Returns a handle to the active database.
  ///
  /// - Throws: ``DatabaseManagerError/notStarted`` if ``start()`` has not succeeded or ``shutdown()`` was called.
  public func database() throws -> Database {
    guard let eventLoop = eventLoopGroup?.next(), let databases = databases else {
      throw DatabaseManagerError.notStarted
    }

    guard let database = databases.database(logger: logger, on: eventLoop) else {
      throw DatabaseManagerError.databaseNotAvailable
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
    if let inFlightStart = startTask {
      startTask = nil
      _ = try? await inFlightStart.value
    }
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

  /// Starts the database manager and runs pending migrations. Must be called before use.
  ///
  /// Concurrent calls coalesce onto the same in-flight startup task. If any migration fails,
  /// the newly created connection pool and threads are shut down and the manager remains
  /// unstarted so a subsequent `start()` retries cleanly.
  public func start() async throws {
    if databases != nil { return }
    if let existingTask = startTask {
      try await existingTask.value
      return
    }

    let task = Task {
      try await self.performStart()
    }
    startTask = task
    defer {
      if startTask == task {
        startTask = nil
      }
    }
    try await task.value
  }

  private func performStart() async throws {
    guard databases == nil else { return }

    // Priority passed explicitly to prevent thread sanitizer warning.
    // EventLoopGroup's init uses a dispatch queue with the default priority.
    let (eventLoopGroup, threadPool, databases) = await Task(priority: .medium) {
      let eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 2)
      let threadPool = NIOThreadPool(numberOfThreads: 2)
      threadPool.start()
      let databases = Databases(threadPool: threadPool, on: eventLoopGroup)
      databases.use(.sqlite(self.configuration), as: .sqlite)
      databases.default(to: .sqlite)
      return (eventLoopGroup, threadPool, databases)
    }.value

    let migrator = Migrator(
      databases: databases,
      migrations: migrations,
      logger: logger,
      on: eventLoopGroup.next()
    )
    do {
      try await migrator.setupIfNeeded().get()
      try await migrator.prepareBatch().get()
    } catch {
      await Self.shutDown(
        databases: databases,
        threadPool: threadPool,
        eventLoopGroup: eventLoopGroup,
        logger: logger
      )
      throw error
    }

    self.eventLoopGroup = eventLoopGroup
    self.threadPool = threadPool
    self.databases = databases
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
    let migrator = try migrator()
    try await migrator.revertAllBatches().get()
  }

  /// Clear all data from the database and rebuild.
  public func reset() async throws {
    try await revert()
    let migrator = try migrator()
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

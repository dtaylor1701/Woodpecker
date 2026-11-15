import FluentKit
import FluentSQLiteDriver
import Foundation
import Testing
import Woodpecker

@Suite("LazyDatabase")
struct LazyDatabaseTests {
  @Test("Opens lazily on first use and registers migrations only once across retries and reopen")
  func opensLazilyAndRegistersMigrationsOnce() async throws {
    let tempDir = URL.temporaryDirectory.appendingPathComponent("lazy-db-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let databaseURL = tempDir.appendingPathComponent("nested/store.sqlite")

    let gate = LazyMigrationGate()
    let counter = MigrationCallCounter()
    let lazyDB = LazyDatabase(
      databaseURL: databaseURL,
      migrations: [
        CountingFlakyMigration(gate: gate, counter: counter),
        TestModelMigration(),
      ],
      logLevel: .warning
    )

    // Not opened yet: parent folder does not exist.
    #expect(!FileManager.default.fileExists(atPath: databaseURL.deletingLastPathComponent().path))

    // First attempt fails in CountingFlakyMigration.
    await #expect(throws: LazyTestError.self) {
      try await lazyDB.prepare()
    }
    #expect(await counter.prepareCalls == 1)

    // Second attempt succeeds: CountingFlakyMigration runs once more (not twice from duplicate registration),
    // and TestModelMigration creates the table.
    await gate.allowSuccess()
    try await lazyDB.withDatabase { database in
      try await TestModel(name: "first").save(on: database)
    }
    #expect(await counter.prepareCalls == 2)

    // Subsequent operations reuse the open database without re-running migrations.
    let names = try await lazyDB.withDatabase { database in
      try await TestModel.query(on: database).all().map(\.name)
    }
    #expect(names == ["first"])

    // A throwing operation propagates its error without closing the database or wedging the queue.
    await #expect(throws: LazyTestError.failed) {
      try await lazyDB.withDatabase { _ in
        throw LazyTestError.failed
      }
    }
    #expect(await counter.prepareCalls == 2)

    // Shutting down and reopening preserves data and does not duplicate migrations.
    await lazyDB.shutdown()
    let countAfterReopen = try await lazyDB.withDatabase { database in
      try await TestModel.query(on: database).count()
    }
    #expect(countAfterReopen == 1)
    #expect(await counter.prepareCalls == 2)
    await lazyDB.shutdown()
  }

  @Test("Recovers when the parent directory cannot be created on the first attempt")
  func recoversWhenParentDirectoryBlocked() async throws {
    let tempDir = URL.temporaryDirectory.appendingPathComponent("lazy-dir-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // Write a regular file where the parent directory needs to be.
    let blocker = tempDir.appendingPathComponent("blocked")
    try Data("not a folder".utf8).write(to: blocker)
    let databaseURL = blocker.appendingPathComponent("store.sqlite")

    let lazyDB = LazyDatabase(
      databaseURL: databaseURL,
      migrations: [TestModelMigration()],
      logLevel: .warning
    )

    await #expect(throws: (any Error).self) {
      try await lazyDB.prepare()
    }

    try FileManager.default.removeItem(at: blocker)
    try await lazyDB.withDatabase { database in
      try await TestModel(name: "recovered").save(on: database)
    }
    let count = try await lazyDB.withDatabase { database in
      try await TestModel.query(on: database).count()
    }
    #expect(count == 1)
    await lazyDB.shutdown()
  }

  @Test("Runs onOpen hook on each open and shuts down if onOpen throws")
  func runsOnOpenHookAndRecoversOnFailure() async throws {
    let gate = LazyMigrationGate()
    let hookCounter = MigrationCallCounter()
    let errorCounter = MigrationCallCounter()
    let lazyDB = LazyDatabase(
      configuration: .memory,
      migrations: [TestModelMigration()],
      logLevel: .warning,
      onOpen: { database in
        await hookCounter.recordCall()
        try await gate.check()
        if let sql = database as? any SQLDatabase {
          try await sql.raw("PRAGMA user_version = 42").run()
        }
      },
      onOpenError: { _ in
        Task { await errorCounter.recordCall() }
      }
    )

    // First open fails in onOpen; manager is shut down so retry runs migrations on a fresh database.
    await #expect(throws: LazyTestError.self) {
      try await lazyDB.prepare()
    }
    #expect(await hookCounter.prepareCalls == 1)

    await gate.allowSuccess()
    let userVersion = try await lazyDB.withDatabase { database -> Int in
      let sql = try #require(database as? any SQLDatabase)
      let row = try #require(try await sql.raw("PRAGMA user_version").first())
      return try row.decode(column: "user_version", as: Int.self)
    }
    #expect(userVersion == 42)
    #expect(await hookCounter.prepareCalls == 2)

    // Subsequent call while already open skips onOpen.
    try await lazyDB.withDatabase { _ in }
    #expect(await hookCounter.prepareCalls == 2)

    // Shutting down and reopening runs onOpen again.
    await lazyDB.shutdown()
    let userVersionAfterReopen = try await lazyDB.withDatabase { database -> Int in
      let sql = try #require(database as? any SQLDatabase)
      let row = try #require(try await sql.raw("PRAGMA user_version").first())
      return try row.decode(column: "user_version", as: Int.self)
    }
    #expect(userVersionAfterReopen == 42)
    #expect(await hookCounter.prepareCalls == 3)
    await lazyDB.shutdown()
  }

  @Test("Serializes concurrent operations and shutdown without trapping or colliding")
  func serializesConcurrentOperationsAndShutdown() async throws {
    let tempDir = URL.temporaryDirectory.appendingPathComponent("lazy-race-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let databaseURL = tempDir.appendingPathComponent("race.sqlite")

    let lazyDB = LazyDatabase(
      databaseURL: databaseURL,
      migrations: [TestModelMigration()],
      logLevel: .warning
    )

    let sharedID = UUID()
    for iteration in 0..<15 {
      async let firstWrite: Void = lazyDB.withDatabase { database in
        if let existing = try await TestModel.find(sharedID, on: database) {
          existing.name = "first-\(iteration)"
          try await existing.update(on: database)
        } else {
          try await TestModel(id: sharedID, name: "first-\(iteration)").create(on: database)
        }
      }
      async let secondWrite: Void = lazyDB.withDatabase { database in
        if let existing = try await TestModel.find(sharedID, on: database) {
          existing.name = "second-\(iteration)"
          try await existing.update(on: database)
        } else {
          try await TestModel(id: sharedID, name: "second-\(iteration)").create(on: database)
        }
      }
      async let closing: Void = lazyDB.shutdown()
      _ = try await (firstWrite, secondWrite)
      await closing
    }

    let models = try await lazyDB.withDatabase { database in
      try await TestModel.query(on: database).all()
    }
    #expect(models.map(\.id) == [sharedID])
    await lazyDB.shutdown()
  }
}

private enum LazyTestError: Error, Equatable {
  case failed
}

private actor LazyMigrationGate {
  private var shouldFail = true

  func allowSuccess() {
    shouldFail = false
  }

  func check() throws {
    if shouldFail {
      throw LazyTestError.failed
    }
  }
}

private actor MigrationCallCounter {
  private(set) var prepareCalls = 0

  func recordCall() {
    prepareCalls += 1
  }
}

private struct CountingFlakyMigration: AsyncMigration {
  var name: String { "WoodpeckerTests.CountingFlakyMigration" }
  let gate: LazyMigrationGate
  let counter: MigrationCallCounter

  func prepare(on database: Database) async throws {
    await counter.recordCall()
    try await gate.check()
  }

  func revert(on database: Database) async throws {}
}

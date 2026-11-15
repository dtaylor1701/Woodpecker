import FluentKit
import Foundation
import Testing
import Woodpecker
import FluentSQLiteDriver

final class TestModel: Model, @unchecked Sendable {
    static let schema = "test_models"

    @ID(key: .id)
    var id: UUID?

    @Field(key: "name")
    var name: String

    init() { }

    init(id: UUID? = nil, name: String) {
        self.id = id
        self.name = name
    }
}

struct TestModelMigration: Migration {
    func prepare(on database: Database) -> EventLoopFuture<Void> {
        database.schema(TestModel.schema)
            .id()
            .field("name", .string, .required)
            .create()
    }

    func revert(on database: Database) -> EventLoopFuture<Void> {
        database.schema(TestModel.schema).delete()
    }
}

final class DatabaseManagerTests {
    let databaseManager: DatabaseManager

    var database: Database {
        get async throws {
            try await databaseManager.database()
        }
    }

    init() async throws {
        databaseManager = DatabaseManager(configuration: .memory)
        await databaseManager.add(migration: TestModelMigration())
        try await databaseManager.start()
    }

    @Test func revert() async throws {
        // 1. Arrange
        let model = TestModel(name: "test")
        try await model.save(on: try await database)
        let countBefore = try await TestModel.query(on: try await database).count()
        #expect(countBefore == 1)

        // 2. Act
        try await databaseManager.revert()

        // 3. Assert
        await #expect(throws: SQLiteError.self) {
            _ = try await TestModel.query(on: try await self.database).count()
        }
    }

    @Test func reset() async throws {
        // 1. Arrange
        let model = TestModel(name: "test")
        try await model.save(on: try await database)
        let countBefore = try await TestModel.query(on: try await database).count()
        #expect(countBefore == 1)

        // 2. Act
        try await databaseManager.reset()

        // 3. Assert
        let countAfter = try await TestModel.query(on: try await database).count()
        #expect(countAfter == 0)
    }

    @Test func failedStartDoesNotLeaveHalfStartedManager() async throws {
        let databaseURL = URL.temporaryDirectory.appendingPathComponent("woodpecker-retry-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: databaseURL) }

        let gate = FlakyMigrationGate()
        let manager = DatabaseManager(
            configuration: SQLiteConfiguration(storage: .file(path: databaseURL.path)),
            logLevel: .warning
        )
        await manager.add(migrations: [
            FlakyMigration(gate: gate),
            TestModelMigration(),
        ])

        await #expect(throws: FlakyMigrationError.self) {
            try await manager.start()
        }
        await #expect(throws: DatabaseManagerError.notStarted) {
            _ = try await manager.database()
        }

        await gate.allowSuccess()
        try await manager.start()

        let database = try await manager.database()
        try await TestModel(name: "after-retry").save(on: database)
        #expect(try await TestModel.query(on: database).count() == 1)
        await manager.shutdown()
    }

    @Test func concurrentStartAndRepeatedStartCoalesceWithoutDuplicateMigrations() async throws {
        let databaseURL = URL.temporaryDirectory.appendingPathComponent("woodpecker-concurrent-start-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: databaseURL) }

        let gate = FlakyMigrationGate()
        await gate.allowSuccess()
        let manager = DatabaseManager(
            configuration: SQLiteConfiguration(storage: .file(path: databaseURL.path)),
            logLevel: .warning
        )
        await manager.add(migrations: [
            FlakyMigration(gate: gate),
            TestModelMigration(),
        ])

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await manager.start()
                }
            }
            try await group.waitForAll()
        }

        // Calling start() again when already started is a no-op.
        try await manager.start()
        #expect(await gate.checkCalls == 1)

        let database = try await manager.database()
        try await TestModel(name: "coalesced").save(on: database)
        #expect(try await TestModel.query(on: database).count() == 1)
        await manager.shutdown()
    }
}

private enum FlakyMigrationError: Error, Equatable {
    case transientFailure
}

private actor FlakyMigrationGate {
    private var shouldFail = true
    private(set) var checkCalls = 0

    func allowSuccess() {
        shouldFail = false
    }

    func check() throws {
        checkCalls += 1
        if shouldFail {
            throw FlakyMigrationError.transientFailure
        }
    }
}

private struct FlakyMigration: AsyncMigration {
    var name: String { "WoodpeckerTests.FlakyMigration" }
    let gate: FlakyMigrationGate

    func prepare(on database: Database) async throws {
        try await gate.check()
    }

    func revert(on database: Database) async throws {}
}

import FluentSQLiteDriver
import Foundation
import Testing
import Woodpecker
import WoodpeckerTesting

@Suite("AdditiveColumnMigration", .timeLimit(.minutes(1)))
struct AdditiveColumnMigrationTests {
  @Test("Fresh table creation prepare and revert lifecycle succeeds through DatabaseManager")
  func freshTableCreationPrepareAndRevert() async throws {
    let migration = AdditiveColumnMigration(
      name: "WoodpeckerTests.FreshAdditiveColumns",
      additions: [
        ColumnAddition(schema: TestModel.schema, field: "nickname", dataType: .string),
        ColumnAddition(schema: TestModel.schema, field: "priority", dataType: .int),
      ]
    )

    let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
    await manager.add(migrations: [
      TestModelMigration(),
      migration,
    ])

    do {
      try await manager.start()
      let db = try await manager.database()
      let sql = try #require(db as? any SQLDatabase)
      #expect(try await sql.hasTable(TestModel.schema))
      #expect(try await sql.columnNames(in: TestModel.schema) == [
        "id", "name", "nickname", "priority",
      ])
      #expect(try await columnType(for: "nickname", in: TestModel.schema, on: sql) == "TEXT")
      #expect(try await columnType(for: "priority", in: TestModel.schema, on: sql) == "INTEGER")

      try await TestModel(id: StorableID.fixed(1).value, name: "initial").save(on: db)
      let saved = try await TestModel.query(on: db).all()
      #expect(saved.map(\.name) == ["initial"])

      try await manager.revert()
      #expect(try await sql.hasTable(TestModel.schema) == false)
      await manager.shutdown()
    } catch {
      await manager.shutdown()
      throw error
    }
  }

  @Test("Existing table skips matching columns case-insensitively, adds missing columns, and preserves rows")
  func existingTableSkipApplyAndIdempotency() async throws {
    let tester = UpgradeTester()
    defer { tester.cleanup() }

    let seededID = StorableID.fixed(11).value
    let secondSchema = "extra_records"
    let v1Migrations: [any Migration] = [
      TestModelMigration(),
      SecondaryTableMigration(schema: secondSchema),
    ]

    try await tester.simulateLegacyState(migrations: v1Migrations) { db in
      try await TestModel(id: seededID, name: "kept-row").save(on: db)
      let sql = try #require(db as? any SQLDatabase)
      try await sql.raw(
        "INSERT INTO extra_records (id, title) VALUES (\(bind: StorableID.fixed(12).value.uuidString), 'row-a')"
      ).run()
    }

    let additive = AdditiveColumnMigration(
      name: "WoodpeckerTests.V2MultiTableAdditive",
      additions: [
        // Already exists with different case -> skipped via schema introspection
        ColumnAddition(schema: TestModel.schema, field: "NAME", dataType: .string),
        // Missing columns (including case-colliding duplicate in same batch) -> added once in order
        ColumnAddition(schema: TestModel.schema, field: "nickname", dataType: .string),
        ColumnAddition(schema: TestModel.schema, field: "NICKNAME", dataType: .string),
        ColumnAddition(schema: TestModel.schema, field: "login_count", dataType: .int64),
        ColumnAddition(schema: secondSchema, field: "notes", dataType: .string),
      ]
    )

    let upgradedManager = try await tester.upgrade(to: v1Migrations + [additive])
    do {
      let db = try await upgradedManager.database()
      let sql = try #require(db as? any SQLDatabase)

      #expect(try await sql.columnNames(in: TestModel.schema) == [
        "id", "name", "nickname", "login_count",
      ])
      #expect(try await sql.columnNames(in: secondSchema) == [
        "id", "title", "notes",
      ])

      // Re-running prepare directly is idempotent and does not duplicate or error
      try await additive.prepare(on: db)
      #expect(try await sql.columnNames(in: TestModel.schema) == [
        "id", "name", "nickname", "login_count",
      ])

      // Retained row keeps its V1 data and defaults new columns to NULL, which can be updated
      let retained = try await TestModel.query(on: db).all()
      #expect(retained.count == 1)
      #expect(retained.first?.id == seededID)
      #expect(retained.first?.name == "kept-row")

      try await sql.raw(
        "UPDATE test_models SET nickname = 'buddy', login_count = 3 WHERE name = 'kept-row'"
      ).run()
      let updatedRow = try #require(
        try await sql.raw("SELECT nickname, login_count FROM test_models").first()
      )
      #expect(try updatedRow.decode(column: "nickname", as: String.self) == "buddy")
      #expect(try updatedRow.decode(column: "login_count", as: Int64.self) == 3)

      let secondaryRows = try await sql.raw("SELECT title FROM extra_records").all()
      #expect(try secondaryRows.map { try $0.decode(column: "title", as: String.self) } == ["row-a"])

      await upgradedManager.shutdown()
    } catch {
      await upgradedManager.shutdown()
      throw error
    }
  }

  @Test("Direct revert preserves added columns and existing rows")
  func directRevertPreservesColumnsAndRows() async throws {
    let migration = AdditiveColumnMigration(
      name: "WoodpeckerTests.RevertNoOp",
      additions: [
        ColumnAddition(schema: TestModel.schema, field: "nickname", dataType: .string),
      ]
    )

    let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
    await manager.add(migrations: [TestModelMigration(), migration])

    do {
      try await manager.start()
      let db = try await manager.database()
      let sql = try #require(db as? any SQLDatabase)

      try await TestModel(id: StorableID.fixed(20).value, name: "preserved").save(on: db)
      try await migration.revert(on: db)

      #expect(try await sql.columnNames(in: TestModel.schema) == [
        "id", "name", "nickname",
      ])
      let retained = try await TestModel.query(on: db).all()
      #expect(retained.map(\.name) == ["preserved"])

      await manager.shutdown()
    } catch {
      await manager.shutdown()
      throw error
    }
  }

  @Test("Empty additions prepare and revert cleanly as no-ops even on non-SQL database")
  func emptyAdditionsAreNoOps() async throws {
    let emptyMigration = AdditiveColumnMigration(
      name: "WoodpeckerTests.EmptyAdditions",
      additions: []
    )
    #expect(emptyMigration.additions.isEmpty)
    #expect(emptyMigration.name == "WoodpeckerTests.EmptyAdditions")

    let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
    await manager.add(migrations: [TestModelMigration(), emptyMigration])

    do {
      try await manager.start()
      let db = try await manager.database()
      let sql = try #require(db as? any SQLDatabase)
      #expect(try await sql.columnNames(in: TestModel.schema) == ["id", "name"])

      try await emptyMigration.prepare(on: db)
      try await emptyMigration.revert(on: db)
      #expect(try await sql.columnNames(in: TestModel.schema) == ["id", "name"])

      let nonSQL = NonSQLStubDatabase(context: db.context)
      try await emptyMigration.prepare(on: nonSQL)
      try await emptyMigration.revert(on: nonSQL)

      await manager.shutdown()
    } catch {
      await manager.shutdown()
      throw error
    }
  }

  @Test("Mid-migration failure propagates SQLite error and retry skips already-applied columns")
  func midMigrationPartialFailureAndIdempotentRetry() async throws {
    let deferredSchema = "deferred_records"
    let multiMigration = AdditiveColumnMigration(
      name: "WoodpeckerTests.PartialFailureRetry",
      additions: [
        ColumnAddition(schema: TestModel.schema, field: "nickname", dataType: .string),
        ColumnAddition(schema: deferredSchema, field: "notes", dataType: .string),
      ]
    )

    let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
    await manager.add(migration: TestModelMigration())

    do {
      try await manager.start()
      let db = try await manager.database()
      let sql = try #require(db as? any SQLDatabase)

      do {
        try await multiMigration.prepare(on: db)
        Issue.record("Expected SQLiteError when deferred_records table is missing")
      } catch let sqliteError as SQLiteError {
        #expect(String(describing: sqliteError).contains(deferredSchema))
      }

      // First addition succeeded before failure on the second addition
      #expect(try await sql.columnNames(in: TestModel.schema) == ["id", "name", "nickname"])

      // Once the missing table exists, retrying the same migration skips the first column and applies the second
      try await SecondaryTableMigration(schema: deferredSchema).prepare(on: db)
      try await multiMigration.prepare(on: db)
      #expect(try await sql.columnNames(in: TestModel.schema) == ["id", "name", "nickname"])
      #expect(try await sql.columnNames(in: deferredSchema) == ["id", "title", "notes"])

      await manager.shutdown()
    } catch {
      await manager.shutdown()
      throw error
    }
  }

  @Test("Missing target table propagates SQLite error and non-SQL database throws WoodpeckerSchemaError.notSQLDatabase")
  func sqliteAndNonSQLErrorPropagation() async throws {
    let missingTableMigration = AdditiveColumnMigration(
      name: "WoodpeckerTests.MissingTable",
      additions: [
        ColumnAddition(schema: "nonexistent_table", field: "extra", dataType: .string),
      ]
    )

    let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
    do {
      try await manager.start()
      let db = try await manager.database()

      do {
        try await missingTableMigration.prepare(on: db)
        Issue.record("Expected SQLiteError for missing table")
      } catch let sqliteError as SQLiteError {
        #expect(String(describing: sqliteError).contains("nonexistent_table"))
      }

      let nonSQL = NonSQLStubDatabase(context: db.context)
      let validTableMigration = AdditiveColumnMigration(
        name: "WoodpeckerTests.NonSQLCheck",
        additions: [
          ColumnAddition(schema: TestModel.schema, field: "extra", dataType: .string),
        ]
      )
      await #expect(throws: WoodpeckerSchemaError.notSQLDatabase) {
        try await validTableMigration.prepare(on: nonSQL)
      }

      await manager.shutdown()
    } catch {
      await manager.shutdown()
      throw error
    }
  }

  private func columnType(for column: String, in table: String, on sql: any SQLDatabase) async throws -> String? {
    let row = try await sql.raw("SELECT name, type FROM pragma_table_info(\(bind: table))")
      .all()
      .first { (try? $0.decode(column: "name", as: String.self)) == column }
    return try row?.decode(column: "type", as: String.self)
  }
}

private struct SecondaryTableMigration: AsyncMigration {
  let schema: String
  var name: String { "WoodpeckerTests.SecondaryTable.\(schema)" }

  func prepare(on database: any Database) async throws {
    try await database.schema(schema)
      .id()
      .field("title", .string, .required)
      .create()
  }

  func revert(on database: any Database) async throws {
    try await database.schema(schema).delete()
  }
}

private struct NonSQLStubDatabase: Database {
  let context: DatabaseContext
  let inTransaction = false

  func execute(
    query: DatabaseQuery,
    onOutput: @escaping @Sendable (any DatabaseOutput) -> Void
  ) -> EventLoopFuture<Void> {
    context.eventLoop.makeSucceededVoidFuture()
  }

  func execute(schema: DatabaseSchema) -> EventLoopFuture<Void> {
    context.eventLoop.makeSucceededVoidFuture()
  }

  func execute(enum: DatabaseEnum) -> EventLoopFuture<Void> {
    context.eventLoop.makeSucceededVoidFuture()
  }

  func transaction<T>(_ closure: @escaping @Sendable (any Database) -> EventLoopFuture<T>) -> EventLoopFuture<T> {
    closure(self)
  }

  func withConnection<T>(_ closure: @escaping @Sendable (any Database) -> EventLoopFuture<T>) -> EventLoopFuture<T> {
    closure(self)
  }
}

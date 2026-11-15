import FluentSQLiteDriver
import Testing
import Woodpecker

struct IdempotentSchemaTests {
  let databaseManager: DatabaseManager

  init() async throws {
    databaseManager = DatabaseManager(configuration: .memory)
    await databaseManager.add(migration: TestModelMigration())
    try await databaseManager.start()
  }

  private var database: any Database {
    get async throws { try await databaseManager.database() }
  }

  private func columnInfo(_ column: String, in table: String) async throws -> SQLRow? {
    let sql = try #require(try await database as? any SQLDatabase)
    return try await sql.raw("SELECT * FROM pragma_table_info(\(bind: table))").all()
      .first { (try? $0.decode(column: "name", as: String.self)) == column }
  }

  @Test func addsMissingField() async throws {
    let added = try await database.addFieldIfMissing("nickname", .string, to: TestModel.schema)

    #expect(added)
    let sql = try #require(try await database as? any SQLDatabase)
    #expect(try await sql.hasColumn("nickname", in: TestModel.schema))
  }

  @Test func skipsExistingFieldWithoutThrowing() async throws {
    let added = try await database.addFieldIfMissing("name", .string, to: TestModel.schema)

    #expect(added == false)
  }

  @Test func skipsExistingFieldSpelledWithDifferentCase() async throws {
    let added = try await database.addFieldIfMissing("NAME", .string, to: TestModel.schema)

    #expect(added == false)
  }

  @Test func isIdempotentAcrossRepeatedCalls() async throws {
    let first = try await database.addFieldIfMissing("recipe_id", .uuid, to: TestModel.schema)
    let second = try await database.addFieldIfMissing("recipe_id", .uuid, to: TestModel.schema)

    #expect(first)
    #expect(second == false)
    let sql = try #require(try await database as? any SQLDatabase)
    #expect(try await sql.columnNames(in: TestModel.schema) == ["id", "name", "recipe_id"])
  }

  @Test func honorsTypeAndConstraints() async throws {
    try await database.addFieldIfMissing(
      "servings", .int, .required, .sql(.default(4)), to: TestModel.schema)

    let info = try #require(try await columnInfo("servings", in: TestModel.schema))
    #expect(try info.decode(column: "type", as: String.self) == "INTEGER")
    #expect(try info.decode(column: "notnull", as: Int.self) == 1)
    #expect(try info.decode(column: "dflt_value", as: String.self) == "4")
  }

  @Test func existingRowsSurviveAddingField() async throws {
    try await TestModel(name: "kept").save(on: database)

    try await database.addFieldIfMissing("nickname", .string, to: TestModel.schema)

    let models = try await TestModel.query(on: database).all()
    #expect(models.map(\.name) == ["kept"])
  }
}

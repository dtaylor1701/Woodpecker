import FluentSQLiteDriver
import Testing
import Woodpecker

struct SchemaIntrospectionTests {
  let databaseManager: DatabaseManager

  init() async throws {
    databaseManager = DatabaseManager(configuration: .memory)
    await databaseManager.add(migration: TestModelMigration())
    try await databaseManager.start()
  }

  private func sql() async throws -> any SQLDatabase {
    try #require(try await databaseManager.database() as? any SQLDatabase)
  }

  @Test func columnNamesListsEveryColumnInOrder() async throws {
    let columns = try await sql().columnNames(in: TestModel.schema)

    #expect(columns == ["id", "name"])
  }

  @Test func columnNamesIsEmptyForMissingTable() async throws {
    let columns = try await sql().columnNames(in: "missing_table")

    #expect(columns.isEmpty)
  }

  @Test func hasColumnFindsExistingColumn() async throws {
    #expect(try await sql().hasColumn("name", in: TestModel.schema))
  }

  @Test func hasColumnIsFalseForMissingColumn() async throws {
    #expect(try await sql().hasColumn("nickname", in: TestModel.schema) == false)
  }

  @Test func hasTableFindsExistingTable() async throws {
    #expect(try await sql().hasTable(TestModel.schema))
  }

  @Test func hasTableIsFalseForMissingTable() async throws {
    #expect(try await sql().hasTable("missing_table") == false)
  }

  @Test func introspectionIgnoresCaseLikeSQLite() async throws {
    #expect(try await sql().hasTable("TEST_MODELS"))
    #expect(try await sql().hasColumn("NAME", in: "Test_Models"))
  }

  @Test func introspectionHandlesTableNamesThatNeedQuoting() async throws {
    let database = try await databaseManager.database()
    try await database.schema("recipe+ingredient_amount")
      .id()
      .field("recipe_id", .uuid)
      .create()

    #expect(try await sql().hasTable("recipe+ingredient_amount"))
    #expect(try await sql().hasColumn("recipe_id", in: "recipe+ingredient_amount"))
  }
}

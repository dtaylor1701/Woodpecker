import FluentSQLiteDriver

/// SQLite schema introspection, for migrations that must adapt to the schema already on disk.
extension SQLDatabase {
  /// The column names of `table`, in declaration order, or an empty array when the table doesn't exist.
  public func columnNames(in table: String) async throws -> [String] {
    try await raw("SELECT name FROM pragma_table_info(\(bind: table))")
      .all()
      .map { try $0.decode(column: "name", as: String.self) }
  }

  /// Whether `table` has a column named `column`, ignoring case as SQLite does.
  public func hasColumn(_ column: String, in table: String) async throws -> Bool {
    try await columnNames(in: table).contains { $0.caseInsensitiveCompare(column) == .orderedSame }
  }

  /// Whether a table named `table` exists, ignoring case as SQLite does.
  public func hasTable(_ table: String) async throws -> Bool {
    try await raw("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = \(bind: table) COLLATE NOCASE")
      .first() != nil
  }
}

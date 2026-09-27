import FluentSQLiteDriver

/// Schema changes that are safe to repeat, since SQLite has no `ADD COLUMN IF NOT EXISTS`.
extension Database {
  /// Adds a field to `schema` unless a column with that name already exists.
  ///
  /// - Returns: `true` if the field was added, `false` if it was already there.
  /// - Throws: `WoodpeckerSchemaError.notSQLDatabase` when the database can't be inspected.
  @discardableResult
  public func addFieldIfMissing(
    _ key: FieldKey,
    _ dataType: DatabaseSchema.DataType,
    _ constraints: DatabaseSchema.FieldConstraint...,
    to schema: String
  ) async throws -> Bool {
    guard let sql = self as? any SQLDatabase else {
      throw WoodpeckerSchemaError.notSQLDatabase
    }
    let column = key.description
    if try await sql.hasColumn(column, in: schema) {
      logger.debug("Skipping existing column \(column) on \(schema)")
      return false
    }

    let builder = self.schema(schema)
    builder.schema.createFields.append(.definition(name: .key(key), dataType: dataType, constraints: constraints))
    try await builder.update()
    logger.info("Added column \(column) to \(schema)")
    return true
  }
}

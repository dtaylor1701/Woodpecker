import FluentKit

/// Declarative, idempotent additive column migration backed by ``Database/addFieldIfMissing(_:_:to:)``.
///
/// Each entry in ``additions`` is applied in order only when the column is absent from its target
/// table, allowing schema evolution across releases while preserving existing rows.
public struct AdditiveColumnMigration: AsyncMigration, Sendable {
  /// The unique Fluent migration identifier recorded in the migrations table.
  public let name: String

  /// The ordered list of column additions applied by ``prepare(on:)``.
  public let additions: [ColumnAddition]

  /// Creates an additive migration that applies `additions` in order.
  ///
  /// - Parameters:
  ///   - name: The unique migration name registered with Fluent.
  ///   - additions: The columns to add if missing during ``prepare(on:)``.
  public init(name: String, additions: [ColumnAddition]) {
    self.name = name
    self.additions = additions
  }

  /// Applies every column in ``additions`` in order via ``Database/addFieldIfMissing(_:_:to:)``.
  ///
  /// - Parameter database: The database on which to inspect and alter schemas.
  /// - Throws: ``WoodpeckerSchemaError/notSQLDatabase`` if `database` does not conform to
  ///   `SQLDatabase`, or any SQLite/Fluent error raised while altering a table.
  public func prepare(on database: any Database) async throws {
    for addition in additions {
      try await database.addFieldIfMissing(addition.field, addition.dataType, to: addition.schema)
    }
  }

  /// Leaves added columns and existing rows intact on rollback.
  ///
  /// Additive SQLite migrations omit `DROP COLUMN` statements during revert so rollbacks remain
  /// non-destructive.
  ///
  /// - Parameter database: The database being reverted.
  public func revert(on database: any Database) async throws {
    // SQLite column drops are omitted on additive rollback to keep existing data intact.
  }
}

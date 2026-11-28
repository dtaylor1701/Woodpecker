import FluentKit

/// Describes a single column to add if missing from a database table during an ``AdditiveColumnMigration``.
public struct ColumnAddition: Sendable {
  /// The target table (schema) name to inspect and alter.
  public let schema: String

  /// The column key to check and add when absent.
  public let field: FieldKey

  /// The Fluent schema data type for the new column.
  public let dataType: DatabaseSchema.DataType

  /// Creates a column addition descriptor for ``AdditiveColumnMigration``.
  ///
  /// - Parameters:
  ///   - schema: The target table name.
  ///   - field: The column key to add if missing.
  ///   - dataType: The column's Fluent schema data type.
  public init(schema: String, field: FieldKey, dataType: DatabaseSchema.DataType) {
    self.schema = schema
    self.field = field
    self.dataType = dataType
  }
}

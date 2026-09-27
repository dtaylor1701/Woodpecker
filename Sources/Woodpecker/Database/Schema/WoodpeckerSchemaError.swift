/// Errors thrown by Woodpecker's schema helpers.
public enum WoodpeckerSchemaError: Error, Equatable {
  /// The database can't run SQL, so its schema can't be inspected.
  case notSQLDatabase
}

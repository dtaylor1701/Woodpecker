import Foundation

/// Errors thrown by ``DatabaseManager`` when its connection lifecycle is invalid.
public enum DatabaseManagerError: Error, Equatable, LocalizedError, Sendable {
  /// ``DatabaseManager/start()`` has not succeeded or ``DatabaseManager/shutdown()`` has closed the manager.
  case notStarted

  /// The configured default database could not be resolved from Fluent's ``Databases`` registry.
  case databaseNotAvailable

  public var errorDescription: String? {
    switch self {
    case .notStarted:
      return "DatabaseManager is not started. Call `start()` before using the database."
    case .databaseNotAvailable:
      return "DatabaseManager could not resolve the configured default database."
    }
  }
}

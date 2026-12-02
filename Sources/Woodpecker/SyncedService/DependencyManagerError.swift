import Foundation

/// Errors thrown by ``DependencyManager`` and ``DependencyGraph`` when resolving sync dependencies.
public enum DependencyManagerError: Error, Equatable, LocalizedError, Sendable {
  /// No dependency graph has been registered for the requested service.
  case graphForServiceNotFound

  /// One or more services participate in or depend on a dependency cycle and cannot be ordered.
  case circularDependency(serviceIDs: Set<UUID>)

  public var errorDescription: String? {
    switch self {
    case .graphForServiceNotFound:
      return "No dependency graph was found for the requested service."
    case .circularDependency(let serviceIDs):
      let formattedIDs = serviceIDs.map(\.uuidString).sorted().joined(separator: ", ")
      return "Circular dependency detected among services: \(formattedIDs)."
    }
  }
}

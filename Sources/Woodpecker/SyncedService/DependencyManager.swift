import Foundation

/// Coordinates dependency graphs across registered ``SyncedServicing`` instances and resolves
/// their deterministic synchronization order.
public actor DependencyManager<SyncContext> {
  /// A synchronization-capable service parameterized by `SyncContext`.
  public typealias Service = any SyncedServicing<SyncContext>

  private var graphs: [DependencyGraph<SyncContext>] = []
  private var graphForServiceID: [UUID: DependencyGraph<SyncContext>] = [:]

  /// Creates an empty dependency manager.
  public init() {}

  /// Registers `service` along with the `dependencies` that must be populated before it.
  public func add(_ service: Service, dependencies: [Service] = []) {
    var graph = graphForServiceID[service.serviceID] ?? DependencyGraph<SyncContext>()
    graph.add(service, with: dependencies)

    // Merge every existing graph that shares any service ID with the updated subgraph
    // (including `service`'s prior graph when re-registered and all newly bridged components).
    let overlappingGraphs = graphs.filter { !$0.serviceIDs.isDisjoint(with: graph.serviceIDs) }
    var mergedGraph = graph
    for overlapping in overlappingGraphs {
      mergedGraph = mergedGraph.merged(with: overlapping)
    }

    graphs.removeAll { !$0.serviceIDs.isDisjoint(with: graph.serviceIDs) }
    graphs.append(mergedGraph)

    // Update the mapping for all services in the resulting graph.
    for serviceID in mergedGraph.serviceIDs {
      graphForServiceID[serviceID] = mergedGraph
    }
  }

  /// Returns the connected component containing `service` in deterministic dependency order.
  public func dependencySortedServices(forService service: Service) throws -> [Service] {
    guard let graph = graphForServiceID[service.serviceID] else {
      throw DependencyManagerError.graphForServiceNotFound
    }

    return try graph.dependencySortedServices()
  }
}

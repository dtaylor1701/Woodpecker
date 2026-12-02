import Foundation
import Weaver

/// A directed dependency graph over ``SyncedServicing`` instances that resolves a deterministic
/// synchronization order with ``Weaver/TopologicalOrdering``.
public struct DependencyGraph<SyncContext>: Sendable {
  typealias Service = any SyncedServicing<SyncContext>

  private struct Node: Sendable {
    let service: Service
    var dependencyIDs: Set<UUID> = []

    var serviceID: UUID { service.serviceID }

    init(_ service: Service) {
      self.service = service
    }
  }

  private var nodeForServiceID: [UUID: Node] = [:]

  var serviceIDs: Set<UUID> {
    Set(nodeForServiceID.keys)
  }

  init() {}

  mutating func add(_ service: Service, with dependencies: [Service] = []) {
    var serviceNode = nodeForServiceID[service.serviceID] ?? Node(service)
    for dependency in dependencies {
      serviceNode.dependencyIDs.insert(dependency.serviceID)
      if nodeForServiceID[dependency.serviceID] == nil {
        nodeForServiceID[dependency.serviceID] = Node(dependency)
      }
    }
    nodeForServiceID[service.serviceID] = serviceNode
  }

  func merged(with graph: DependencyGraph) -> DependencyGraph<SyncContext> {
    var newGraph = self

    for node in nodeForServiceID.values {
      newGraph.add(node.service, with: node.dependencyIDs.compactMap { nodeForServiceID[$0]?.service })
    }

    for node in graph.nodeForServiceID.values {
      newGraph.add(node.service, with: node.dependencyIDs.compactMap { graph.nodeForServiceID[$0]?.service })
    }

    return newGraph
  }

  func dependencySortedServices() throws -> [Service] {
    let ordering = TopologicalOrdering(
      nodeForServiceID.keys,
      parents: { Array(nodeForServiceID[$0]?.dependencyIDs ?? []) },
      by: { $0.uuidString < $1.uuidString }
    )

    if !ordering.unsortable.isEmpty {
      throw DependencyManagerError.circularDependency(serviceIDs: ordering.unsortable)
    }

    return ordering.order.compactMap { nodeForServiceID[$0]?.service }
  }
}

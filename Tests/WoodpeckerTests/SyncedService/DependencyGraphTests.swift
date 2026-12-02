import Foundation
import Testing
@testable import Woodpecker

private struct GraphTestContext: Sendable {}

private actor GraphStubService: SyncedServicing {
  typealias SyncContext = GraphTestContext

  let serviceID: UUID

  init(fixedID suffix: UInt8) {
    self.serviceID = StorableID.fixed(suffix).value
  }

  func sync() async throws {}
  func clear(withContext context: GraphTestContext) async throws {}
  func populate(withContext context: GraphTestContext, strategy: SyncStrategy) async throws {}
}

@Suite("DependencyGraph")
struct DependencyGraphTests {
  @Test("Empty graph returns an empty ordering")
  func emptyGraph() throws {
    let graph = DependencyGraph<GraphTestContext>()
    let sorted = try graph.dependencySortedServices()
    #expect(sorted.isEmpty)
  }

  @Test("Diamond graph produces deterministic tie-broken order across insertion orders")
  func deterministicDiamondAcrossInsertionOrders() throws {
    let root = GraphStubService(fixedID: 1)
    let smallBranch = GraphStubService(fixedID: 2)
    let largeBranch = GraphStubService(fixedID: 3)
    let leaf = GraphStubService(fixedID: 4)

    var forwardGraph = DependencyGraph<GraphTestContext>()
    forwardGraph.add(root)
    forwardGraph.add(smallBranch, with: [root])
    forwardGraph.add(largeBranch, with: [root])
    forwardGraph.add(leaf, with: [smallBranch, largeBranch])

    var reverseGraph = DependencyGraph<GraphTestContext>()
    reverseGraph.add(leaf, with: [largeBranch, smallBranch])
    reverseGraph.add(largeBranch, with: [root])
    reverseGraph.add(smallBranch, with: [root])
    reverseGraph.add(root)

    let expectedIDs = [root.serviceID, smallBranch.serviceID, largeBranch.serviceID, leaf.serviceID]
    #expect(try forwardGraph.dependencySortedServices().map(\.serviceID) == expectedIDs)
    #expect(try reverseGraph.dependencySortedServices().map(\.serviceID) == expectedIDs)
  }

  @Test("Independent nodes are ordered deterministically by UUID regardless of addition order")
  func independentNodesDeterministicTieBreak() throws {
    let services = (UInt8(1)...UInt8(8)).map { GraphStubService(fixedID: $0) }
    var graph = DependencyGraph<GraphTestContext>()
    for service in [services[7], services[2], services[5], services[0], services[6], services[3], services[1], services[4]] {
      graph.add(service)
    }

    let sortedIDs = try graph.dependencySortedServices().map(\.serviceID)
    #expect(sortedIDs == services.map(\.serviceID))
  }

  @Test("Merged graphs preserve deterministic topological order")
  func mergedGraphsDeterministic() throws {
    let shared = GraphStubService(fixedID: 1)
    let branchA = GraphStubService(fixedID: 2)
    let branchB = GraphStubService(fixedID: 3)
    let disjoint = GraphStubService(fixedID: 4)

    var first = DependencyGraph<GraphTestContext>()
    first.add(branchB, with: [shared])

    var second = DependencyGraph<GraphTestContext>()
    second.add(disjoint)
    second.add(branchA, with: [shared])

    let merged = first.merged(with: second)
    let sortedIDs = try merged.dependencySortedServices().map(\.serviceID)
    #expect(sortedIDs == [shared.serviceID, branchA.serviceID, branchB.serviceID, disjoint.serviceID])
  }

  @Test("Topological precedence overrides higher parent UUIDs while tie-breaking ready nodes")
  func parentPrecedenceOverridesDescendingUUIDs() throws {
    let leaf = GraphStubService(fixedID: 1)
    let ready = GraphStubService(fixedID: 2)
    let mid = GraphStubService(fixedID: 3)
    let root = GraphStubService(fixedID: 4)

    var graph = DependencyGraph<GraphTestContext>()
    graph.add(leaf, with: [mid])
    graph.add(mid, with: [root])
    graph.add(root)
    graph.add(ready)

    let sortedIDs = try graph.dependencySortedServices().map(\.serviceID)
    // Initially ready: root(4) and ready(2) -> ready(2) wins tie-break.
    // Next ready: root(4) -> mid(3) -> leaf(1).
    #expect(sortedIDs == [ready.serviceID, root.serviceID, mid.serviceID, leaf.serviceID])
  }

  @Test("Incremental and duplicate dependency additions accumulate without overwriting")
  func incrementalAndDuplicateDependencies() throws {
    // depA(3) > depB(2) > leaf(1): if add overwrote leaf's dependencies, depA would sort after leaf ([2, 1, 3]).
    let leaf = GraphStubService(fixedID: 1)
    let depB = GraphStubService(fixedID: 2)
    let depA = GraphStubService(fixedID: 3)

    var graph = DependencyGraph<GraphTestContext>()
    graph.add(leaf, with: [depA])
    graph.add(leaf, with: [depB, depB])
    graph.add(leaf)

    let sortedIDs = try graph.dependencySortedServices().map(\.serviceID)
    #expect(sortedIDs == [depB.serviceID, depA.serviceID, leaf.serviceID])
  }

  @Test("Merging graphs with the same dependent node combines dependencies from both sides")
  func mergeSharedDependentCombinesDependencies() throws {
    let dependent = GraphStubService(fixedID: 1)
    let depB = GraphStubService(fixedID: 2)
    let depA = GraphStubService(fixedID: 3)

    var first = DependencyGraph<GraphTestContext>()
    first.add(dependent, with: [depA])

    var second = DependencyGraph<GraphTestContext>()
    second.add(dependent, with: [depB])

    let merged = first.merged(with: second)
    let sortedIDs = try merged.dependencySortedServices().map(\.serviceID)
    #expect(sortedIDs == [depB.serviceID, depA.serviceID, dependent.serviceID])
  }

  @Test("Merging with an empty graph in either direction preserves ordering")
  func mergeWithEmptyGraph() throws {
    let dep = GraphStubService(fixedID: 2)
    let child = GraphStubService(fixedID: 1)
    var nonEmpty = DependencyGraph<GraphTestContext>()
    nonEmpty.add(child, with: [dep])
    let empty = DependencyGraph<GraphTestContext>()

    let expectedIDs = [dep.serviceID, child.serviceID]
    #expect(try nonEmpty.merged(with: empty).dependencySortedServices().map(\.serviceID) == expectedIDs)
    #expect(try empty.merged(with: nonEmpty).dependencySortedServices().map(\.serviceID) == expectedIDs)
  }

  @Test("Merging two acyclic graphs that form a cycle throws circularDependency")
  func crossMergeCycleThrows() {
    let a = GraphStubService(fixedID: 1)
    let b = GraphStubService(fixedID: 2)

    var first = DependencyGraph<GraphTestContext>()
    first.add(a, with: [b])

    var second = DependencyGraph<GraphTestContext>()
    second.add(b, with: [a])

    let merged = first.merged(with: second)
    #expect(throws: DependencyManagerError.circularDependency(serviceIDs: [a.serviceID, b.serviceID])) {
      _ = try merged.dependencySortedServices()
    }
  }

  @Test("Self-loop throws circularDependency with the looping service ID")
  func selfLoopThrows() {
    let a = GraphStubService(fixedID: 1)
    var graph = DependencyGraph<GraphTestContext>()
    graph.add(a, with: [a])

    #expect(throws: DependencyManagerError.circularDependency(serviceIDs: [a.serviceID])) {
      _ = try graph.dependencySortedServices()
    }
  }

  @Test("Two-node cycle throws circularDependency with both service IDs")
  func twoNodeCycleThrows() {
    let a = GraphStubService(fixedID: 1)
    let b = GraphStubService(fixedID: 2)
    var graph = DependencyGraph<GraphTestContext>()
    graph.add(a, with: [b])
    graph.add(b, with: [a])

    #expect(throws: DependencyManagerError.circularDependency(serviceIDs: [a.serviceID, b.serviceID])) {
      _ = try graph.dependencySortedServices()
    }
  }

  @Test("Cycle with upstream root and downstream dependent reports only cyclic and downstream IDs")
  func cycleWithUpstreamAndDownstreamThrowsUnsortableSet() {
    let root = GraphStubService(fixedID: 1)
    let cycleB = GraphStubService(fixedID: 2)
    let cycleC = GraphStubService(fixedID: 3)
    let downstream = GraphStubService(fixedID: 4)

    var graph = DependencyGraph<GraphTestContext>()
    graph.add(root)
    graph.add(cycleB, with: [root, cycleC])
    graph.add(cycleC, with: [cycleB])
    graph.add(downstream, with: [cycleC])

    #expect(
      throws: DependencyManagerError.circularDependency(
        serviceIDs: [cycleB.serviceID, cycleC.serviceID, downstream.serviceID]
      )
    ) {
      _ = try graph.dependencySortedServices()
    }
  }

  @Test("Error descriptions are deterministic and descriptive")
  func errorDescriptions() {
    let firstID = StorableID.fixed(2).value
    let secondID = StorableID.fixed(1).value
    let cycleError = DependencyManagerError.circularDependency(serviceIDs: [firstID, secondID])
    let notFoundError = DependencyManagerError.graphForServiceNotFound

    #expect(
      cycleError.errorDescription
        == "Circular dependency detected among services: \(secondID.uuidString), \(firstID.uuidString)."
    )
    #expect(notFoundError.errorDescription == "No dependency graph was found for the requested service.")
    #expect(
      DependencyManagerError.circularDependency(serviceIDs: [firstID, secondID])
        == DependencyManagerError.circularDependency(serviceIDs: [secondID, firstID])
    )
  }
}

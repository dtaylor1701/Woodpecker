import FluentKit
import Foundation
import Testing
@testable import Woodpecker

struct TestAsyncContext: Sendable {}

actor TestService: SyncedServicing {
  let serviceID: UUID

  var calledClear: Bool = false
  var calledPopulate: Bool = false

  init(serviceID: UUID = UUID()) {
    self.serviceID = serviceID
  }

  typealias SyncContext = TestAsyncContext

  func sync() async throws {
    let context = TestAsyncContext()
    try await clear(withContext: context)
    try await populate(withContext: context, strategy: .fullReplace)
  }

  func clear(withContext context: TestAsyncContext) async throws {
    calledClear = true
  }

  func populate(withContext context: TestAsyncContext, strategy: SyncStrategy) async throws {
    calledPopulate = true
  }
}

private actor StaleLocalServiceStub<Model: Storable>: LocalModelServicing {
  typealias SyncContext = TestAsyncContext

  private(set) var calledWithContext = false
  private(set) var calledClear = false
  private(set) var calledPopulate = false

  func add(_ model: Model) async throws -> Model { model }
  func update(_ model: Model) async throws -> Model { model }
  func delete(_ model: Model) async throws {}
  func all() async throws -> [Model] { [] }
  func find(withId id: StorableID) async throws -> Model? { nil }

  func isStale() async throws -> Bool { true }
  func markStale() async throws {}

  func withContext(_ perform: @escaping @Sendable (TestAsyncContext) async throws -> Void) async throws {
    calledWithContext = true
    try await perform(TestAsyncContext())
  }

  func clear(withContext context: TestAsyncContext) async throws {
    calledClear = true
  }

  func populate(
    with remoteService: any ModelServicing<Model>,
    conflictResolutionStrategy: (any ConflictResolutionStrategy)?,
    context: TestAsyncContext
  ) async throws {
    calledPopulate = true
  }
}

final class DependencyManagerTest {
  @Test func addDependency() async throws {
    let manager = DependencyManager<TestAsyncContext>()

    let firstService = TestService(serviceID: StorableID.fixed(1).value)
    let secondService = TestService(serviceID: StorableID.fixed(2).value)

    await manager.add(firstService, dependencies: [secondService])
    await manager.add(secondService)

    let firstServiceDependencies = try await manager.dependencySortedServices(
      forService: firstService)
    #expect(
      firstServiceDependencies.map(\.serviceID) == [
        secondService.serviceID, firstService.serviceID,
      ])

    let secondServiceDependencies = try await manager.dependencySortedServices(
      forService: secondService)
    #expect(
      secondServiceDependencies.map(\.serviceID) == [
        secondService.serviceID, firstService.serviceID,
      ])
  }

  @Test func addDisjointService() async throws {
    let manager = DependencyManager<TestAsyncContext>()

    let firstService = TestService(serviceID: StorableID.fixed(1).value)
    let secondService = TestService(serviceID: StorableID.fixed(2).value)
    let disjointService = TestService(serviceID: StorableID.fixed(3).value)

    await manager.add(firstService, dependencies: [secondService])
    await manager.add(secondService)
    await manager.add(disjointService)

    let disjointServiceDependencies = try await manager.dependencySortedServices(
      forService: disjointService)
    #expect(disjointServiceDependencies.map(\.serviceID) == [disjointService.serviceID])
  }

  @Test func deepDependency() async throws {
    let manager = DependencyManager<TestAsyncContext>()

    let a = TestService(serviceID: StorableID.fixed(1).value)
    let b = TestService(serviceID: StorableID.fixed(2).value)
    let c = TestService(serviceID: StorableID.fixed(3).value)

    // Add A -> B first.
    await manager.add(a, dependencies: [b])
    // Then add B -> C.
    await manager.add(b, dependencies: [c])
    // Ensure both are registered.
    await manager.add(c)

    let aDependencies = try await manager.dependencySortedServices(forService: a)
    let aIDs = aDependencies.map(\.serviceID)
    
    // Expected: [C, B, A] because A -> B and B -> C (opposes ascending UUID order [1, 2, 3]).
    #expect(aIDs == [c.serviceID, b.serviceID, a.serviceID])
  }

  @Test func unregisteredServiceThrowsGraphForServiceNotFound() async {
    let manager = DependencyManager<TestAsyncContext>()
    let unregistered = TestService(serviceID: StorableID.fixed(1).value)

    await #expect(throws: DependencyManagerError.graphForServiceNotFound) {
      _ = try await manager.dependencySortedServices(forService: unregistered)
    }
  }

  @Test func deterministicOrderAcrossInsertionOrders() async throws {
    // Diamond with higher parent UUIDs than children:
    // root(4) <- ready(2), root(4) <- mid(3), [mid(3), ready(2)] <- leaf(1).
    // Expected order [4, 2, 3, 1] proves topological precedence overrides UUIDs
    // while tie-breaking concurrently ready nodes (2 before 3).
    let leafA = TestService(serviceID: StorableID.fixed(1).value)
    let readyA = TestService(serviceID: StorableID.fixed(2).value)
    let midA = TestService(serviceID: StorableID.fixed(3).value)
    let rootA = TestService(serviceID: StorableID.fixed(4).value)

    let forwardManager = DependencyManager<TestAsyncContext>()
    await forwardManager.add(rootA)
    await forwardManager.add(readyA, dependencies: [rootA])
    await forwardManager.add(midA, dependencies: [rootA])
    await forwardManager.add(leafA, dependencies: [midA, readyA])

    let leafB = TestService(serviceID: StorableID.fixed(1).value)
    let readyB = TestService(serviceID: StorableID.fixed(2).value)
    let midB = TestService(serviceID: StorableID.fixed(3).value)
    let rootB = TestService(serviceID: StorableID.fixed(4).value)

    let reverseManager = DependencyManager<TestAsyncContext>()
    await reverseManager.add(leafB, dependencies: [readyB, midB])
    await reverseManager.add(midB, dependencies: [rootB])
    await reverseManager.add(readyB, dependencies: [rootB])
    await reverseManager.add(rootB)

    let expectedIDs = [rootA.serviceID, readyA.serviceID, midA.serviceID, leafA.serviceID]
    let forwardIDs = try await forwardManager.dependencySortedServices(forService: leafA).map(\.serviceID)
    let reverseIDs = try await reverseManager.dependencySortedServices(forService: leafB).map(\.serviceID)
    #expect(forwardIDs == expectedIDs)
    #expect(reverseIDs == expectedIDs)
  }

  @Test func reRegisteringExistingServiceMergesOverlappingGraphsDeterministically() async throws {
    let manager = DependencyManager<TestAsyncContext>()
    let a = TestService(serviceID: StorableID.fixed(1).value)
    let b = TestService(serviceID: StorableID.fixed(2).value)
    let c = TestService(serviceID: StorableID.fixed(3).value)
    let d = TestService(serviceID: StorableID.fixed(4).value)

    await manager.add(a, dependencies: [b])
    await manager.add(c, dependencies: [d])
    await manager.add(a, dependencies: [c])

    let expectedIDs = [b.serviceID, d.serviceID, c.serviceID, a.serviceID]
    for service in [a, b, c, d] {
      let resolvedIDs = try await manager.dependencySortedServices(forService: service).map(\.serviceID)
      #expect(resolvedIDs == expectedIDs)
    }
  }

  @Test func circularComponentDoesNotBlockDisjointAcyclicComponent() async throws {
    let manager = DependencyManager<TestAsyncContext>()
    let root = TestService(serviceID: StorableID.fixed(1).value)
    let cycleB = TestService(serviceID: StorableID.fixed(2).value)
    let cycleC = TestService(serviceID: StorableID.fixed(3).value)
    let disjointD = TestService(serviceID: StorableID.fixed(4).value)

    await manager.add(root)
    await manager.add(cycleB, dependencies: [root, cycleC])
    await manager.add(cycleC, dependencies: [cycleB])
    await manager.add(disjointD)

    await #expect(
      throws: DependencyManagerError.circularDependency(serviceIDs: [cycleB.serviceID, cycleC.serviceID])
    ) {
      _ = try await manager.dependencySortedServices(forService: root)
    }

    let disjointIDs = try await manager.dependencySortedServices(forService: disjointD).map(\.serviceID)
    #expect(disjointIDs == [disjointD.serviceID])
  }

  @Test func circularDependencyThrowsFromDependencyManager() async {
    let manager = DependencyManager<TestAsyncContext>()
    let a = TestService(serviceID: StorableID.fixed(1).value)
    let b = TestService(serviceID: StorableID.fixed(2).value)

    await manager.add(a, dependencies: [b])
    await manager.add(b, dependencies: [a])

    await #expect(throws: DependencyManagerError.circularDependency(serviceIDs: [a.serviceID, b.serviceID])) {
      _ = try await manager.dependencySortedServices(forService: a)
    }
  }

  @Test func syncedModelServiceSyncPropagatesCycleWithoutMutatingStores() async {
    let manager = DependencyManager<TestAsyncContext>()
    let localService = StaleLocalServiceStub<Ingredient>()
    let remoteService = TestRemoteService<Ingredient>()
    let syncedService = SyncedModelService(
      remoteService: remoteService,
      localService: localService,
      dependencyManager: manager
    )
    let peerService = TestService(serviceID: StorableID.fixed(9).value)

    await manager.add(syncedService, dependencies: [peerService])
    await manager.add(peerService, dependencies: [syncedService])

    await #expect(
      throws: DependencyManagerError.circularDependency(
        serviceIDs: [syncedService.serviceID, peerService.serviceID]
      )
    ) {
      try await syncedService.sync()
    }

    #expect(await !localService.calledWithContext)
    #expect(await !localService.calledClear)
    #expect(await !localService.calledPopulate)
    #expect(await !peerService.calledClear)
    #expect(await !peerService.calledPopulate)
  }
}

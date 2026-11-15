import FluentKit
import Foundation
import Testing
import Woodpecker

struct DatabaseManagerShutdownTests {
    /// Holds the only reference to a manager, so releasing it deinitializes the manager.
    private final class Holder: @unchecked Sendable {
        var manager: DatabaseManager?
    }

    /// NIO finishes a shutdown on `DispatchQueue.global()`, so a shutdown that waits for it hangs while
    /// that queue can't get a thread, as on a heavily loaded machine. Blocking more work items than a
    /// process may have constrained worker threads (`kern.wq_max_constrained_threads`) starves it.
    @Test func releasingAManagerDoesNotWaitForItsShutdown() async throws {
        let holder = Holder()
        let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
        await manager.add(migration: TestModelMigration())
        try await manager.start()
        try await TestModel(name: "test").save(on: try await manager.database())
        holder.manager = manager

        let unblock = DispatchSemaphore(value: 0)
        let blockerCount = 600
        for _ in 0..<blockerCount {
            DispatchQueue.global().async { unblock.wait() }
        }
        defer {
            for _ in 0..<blockerCount { unblock.signal() }
        }

        #expect(Self.release(holder, within: .seconds(5)), "Releasing the manager blocked on its shutdown.")
    }

    /// Releases the holder's manager on a thread of its own, returning whether that finished in time.
    private static func release(_ holder: Holder, within timeout: DispatchTimeInterval) -> Bool {
        let released = DispatchSemaphore(value: 0)
        Thread {
            holder.manager = nil
            released.signal()
        }.start()
        return released.wait(timeout: .now() + timeout) == .success
    }

    @Test func shutdownCanBeAwaitedAndRepeated() async throws {
        let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
        await manager.add(migration: TestModelMigration())
        try await manager.start()
        try await TestModel(name: "test").save(on: try await manager.database())

        await manager.shutdown()
        await manager.shutdown()
    }

    @Test func databaseRevertAndResetThrowNotStartedBeforeStartAndAfterShutdown() async throws {
        let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
        await manager.add(migration: TestModelMigration())

        await #expect(throws: DatabaseManagerError.notStarted) {
            _ = try await manager.database()
        }
        await #expect(throws: DatabaseManagerError.notStarted) {
            try await manager.revert()
        }
        await #expect(throws: DatabaseManagerError.notStarted) {
            try await manager.reset()
        }

        try await manager.start()
        try await TestModel(name: "test").save(on: try await manager.database())

        await manager.shutdown()

        await #expect(throws: DatabaseManagerError.notStarted) {
            _ = try await manager.database()
        }
        await #expect(throws: DatabaseManagerError.notStarted) {
            try await manager.revert()
        }
        await #expect(throws: DatabaseManagerError.notStarted) {
            try await manager.reset()
        }

        // Can start again after shutdown
        try await manager.start()
        try await TestModel(name: "restarted").save(on: try await manager.database())
        #expect(try await TestModel.query(on: try await manager.database()).all().map(\.name) == ["test", "restarted"])
        #expect(DatabaseManagerError.notStarted.errorDescription != nil)
        #expect(DatabaseManagerError.databaseNotAvailable.errorDescription != nil)
        await manager.shutdown()
    }

    @Test func managersReleasedFromManyTasksAtOnceShutDown() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 4) {
                group.addTask {
                    let manager = DatabaseManager(configuration: .memory, logLevel: .warning)
                    await manager.add(migration: TestModelMigration())
                    try await manager.start()
                    try await TestModel(name: "test").save(on: try await manager.database())
                    // The task holds the last reference, so the manager deinitializes on a cooperative thread.
                }
            }
            try await group.waitForAll()
        }
    }
}

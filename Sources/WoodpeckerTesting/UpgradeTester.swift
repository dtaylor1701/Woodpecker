import Foundation
import FluentKit
import FluentSQLiteDriver
import Woodpecker

/// A testing utility designed to verify safe database schema evolution and catch "Schema Drift" bugs.
/// It allows you to simulate an old version of your app by running legacy migrations,
/// and then simulate an App Store upgrade by running current migrations on the exact same database.
public struct UpgradeTester {
    public let databaseURL: URL
    
    /// Initializes a new UpgradeTester with an isolated temporary SQLite file.
    public init(databaseURL: URL = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)) {
        self.databaseURL = databaseURL
    }
    
    /// Simulates a legacy version of your app.
    /// - Parameters:
    ///   - migrations: The exact set of Fluent migrations that were used in the legacy version.
    ///   - seedData: An optional closure to insert raw data into the legacy database before upgrading.
    public func simulateLegacyState(migrations: [any Migration], seedData: (Database) async throws -> Void = { _ in }) async throws {
        let config = SQLiteConfiguration(storage: .file(path: databaseURL.path))
        let dbManager = DatabaseManager(configuration: config)
        await dbManager.add(migrations: migrations)
        try await dbManager.start()
        
        let db = await dbManager.database()
        try await seedData(db)
        
        // Wait briefly to ensure file handles are released if any other async cleanup happens.
        // Woodpecker's DatabaseManager handles graceful shutdown on deinit.
    }
    
    /// Simulates the user downloading the update and upgrading their local database.
    /// - Parameter migrations: The current set of Fluent migrations in your app.
    /// - Returns: A fully initialized `DatabaseManager` pointing to the upgraded database.
    public func upgrade(to migrations: [any Migration]) async throws -> DatabaseManager {
        let config = SQLiteConfiguration(storage: .file(path: databaseURL.path))
        let dbManager = DatabaseManager(configuration: config)
        await dbManager.add(migrations: migrations)
        try await dbManager.start()
        return dbManager
    }
    
    /// Cleans up the temporary database file. Call this in a `defer` block in your test.
    public func cleanup() {
        try? FileManager.default.removeItem(at: databaseURL)
    }
}

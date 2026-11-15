import Foundation
import XCTest
import FluentKit
import SQLKit
import Woodpecker
import WoodpeckerTesting

final class UpgradeTesterTests: XCTestCase {
    
    struct V1Migration: AsyncMigration {
        var name: String { "V1Migration" }
        
        func prepare(on database: Database) async throws {
            try await database.schema("test_items")
                .id()
                .field("name", .string, .required)
                .create()
        }
        
        func revert(on database: Database) async throws {
            try await database.schema("test_items").delete()
        }
    }
    
    struct V2Migration: AsyncMigration {
        var name: String { "V2Migration" }
        
        func prepare(on database: Database) async throws {
            try await database.schema("test_items")
                .field("score", .int)
                .update()
        }
        
        func revert(on database: Database) async throws {
            try await database.schema("test_items")
                .deleteField("score")
                .update()
        }
    }
    
    func testUpgradeTesterFlow() async throws {
        let tester = UpgradeTester()
        defer { tester.cleanup() }
        
        // 1. Simulate V1 Database and Seed Data
        try await tester.simulateLegacyState(migrations: [V1Migration()]) { db in
            if let sql = db as? SQLDatabase {
                try await sql.raw("INSERT INTO test_items (id, name) VALUES ('\(UUID().uuidString)', 'Test Name')").run()
            }
        }
        
        // 2. Upgrade to V2
        let currentDbManager = try await tester.upgrade(to: [V1Migration(), V2Migration()])
        let db = try await currentDbManager.database()
        
        // 3. Verify data persisted and schema upgraded
        if let sql = db as? SQLDatabase {
            let countRows = try await sql.raw("SELECT * FROM test_items").all()
            XCTAssertEqual(countRows.count, 1, "Data should be retained after upgrade")
            
            // Should not crash because V2 added the score column
            let _ = try await sql.raw("SELECT score FROM test_items").all()
        }
    }
}

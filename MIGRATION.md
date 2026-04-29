# Data Migration & Schema Evolution

When building persistent applications with Woodpecker and FluentKit, handling data migrations gracefully is critical to ensuring existing users do not lose data or experience crashes when upgrading to new App Store releases.

This guide covers the best practices for migrating from legacy systems, handling schema evolution, and avoiding common pitfalls.

## Migrating from Legacy Storage Systems

If your app previously used CoreData, pure SQLite, or another persistence mechanism, you will need to map your old schema to Woodpecker's `Storable` models.

The best approach is to recreate your legacy database state using a set of "Legacy Migrations" that perfectly mimic your old schema. Once the database matches the legacy state, you can run new FluentKit migrations to adapt the tables and use raw SQL queries to migrate any existing data.

> [!TIP]
> Use the built-in `UpgradeTester` utility in your XCTest suite to confidently simulate a user upgrading from the legacy App Store build to your new Woodpecker implementation.

## The Schema Drift Pitfall

FluentKit tracks which migrations have been applied by saving the migration's **name** in a `fluent_migrations` table. By default, this name is the Swift struct's fully qualified name (e.g., `MyApp.Stored.MyMigration`).

### What is Schema Drift?

Schema Drift occurs when a developer modifies the `prepare(on:)` function of an *existing* migration that has already been shipped to users.

**Example Scenario:**
1. You ship `UserCreateMigration` with columns: `id`, `name`.
2. Existing users download the app. Their database executes `UserCreateMigration`.
3. In your next update, you edit `UserCreateMigration` to add an `email` column.
4. You release the update.

**The Crash:**
When existing users install the update, FluentKit checks the `fluent_migrations` table. It sees that `UserCreateMigration` has already been run. **It skips the migration entirely.** The `email` column is never created. The moment your app tries to query the `User` model, it crashes with a `no such column: email` SQLite error.

### How to Avoid Schema Drift

1. **Never edit an existing migration:** Once a migration is in production, treat it as immutable. If you need a new column, create a *new* migration (e.g., `AddEmailToUserMigration`).
2. **Beware of Refactoring:** If you move a migration struct to a new namespace or extension, its implicit name (`String(reflecting: Self)`) changes. FluentKit will think it's a brand new migration and try to run it again, causing a "table already exists" crash.
   - *Fix:* If you must move a struct, manually override its `name` property to match the old implicit name:
     ```swift
     struct MyMigration: AsyncMigration {
         var name: String { "OldNamespace.MyMigration" }
     }
     ```

## Automated Upgrade Testing

Always write automated tests to verify your upgrade path. Woodpecker provides `UpgradeTester` for exactly this purpose.

```swift
func testAppStoreUpgrade() async throws {
    let tester = UpgradeTester()
    defer { tester.cleanup() }
    
    // 1. Simulate the exact migrations from your last App Store release
    try await tester.simulateLegacyState(migrations: LegacyMigrations.all) { db in
        // Optionally insert raw legacy data here
    }
    
    // 2. Simulate the user installing the update
    let dbManager = try await tester.upgrade(to: CurrentMigrations.all)
    
    // 3. Assert your queries don't crash and data was migrated
    let users = try await ModelDatabaseService<User>(databaseManager: dbManager).all()
    XCTAssertNotNil(users)
}
```

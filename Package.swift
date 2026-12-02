// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Woodpecker",
    platforms: [
        .macOS(.v13),
        .iOS(.v17),
        // Only WoodpeckerCore is meant for watchOS; the Fluent-backed targets are untested there.
        .watchOS(.v10),
    ],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "Woodpecker",
            targets: ["Woodpecker"]),
        // Fluent-free storable types, safe for watchOS and lightweight file-backed stores.
        .library(
            name: "WoodpeckerCore",
            targets: ["WoodpeckerCore"]),
        .library(
            name: "WoodpeckerTesting",
            targets: ["WoodpeckerTesting"])
    ],
    dependencies: [
        .package(path: "../Weaver"),
        .package(url: "https://github.com/vapor/fluent-sqlite-driver.git", from: "4.0.0"),
        .package(url: "https://github.com/vapor/fluent-kit.git", from: "1.56.0"),
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "WoodpeckerCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "Woodpecker",
            dependencies: [
                "WoodpeckerCore",
                .product(name: "Weaver", package: "Weaver"),
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "FluentKit", package: "fluent-kit"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "WoodpeckerTesting",
            dependencies: [
                "Woodpecker",
                .product(name: "FluentSQLiteDriver", package: "fluent-sqlite-driver"),
                .product(name: "FluentKit", package: "fluent-kit"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "WoodpeckerTests",
            dependencies: ["Woodpecker", "WoodpeckerTesting"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)

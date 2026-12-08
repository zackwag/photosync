// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PhotoSync",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/zackwag/auraframes-swift", from: "0.2.0"),
        // Already pulled in by auraframes-swift; named here for `ClientError`.
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.0.0"),
    ],
    targets: [
        .target(name: "SkylightClient"),
        .target(
            name: "State",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "SyncEngine", dependencies: ["State"]),
        .target(
            name: "Config",
            dependencies: ["SkylightClient", .product(name: "AuraFrames", package: "auraframes-swift")]
        ),
        .target(name: "PhotoReader"),
        .target(name: "Notify"),
        .executableTarget(
            name: "PhotoSyncCLI",
            dependencies: [
                "SkylightClient",
                "SyncEngine",
                "State",
                "Config",
                "PhotoReader",
                "Notify",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "AuraFrames", package: "auraframes-swift"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
            ]
        ),
        .testTarget(name: "SkylightClientTests", dependencies: ["SkylightClient"]),
        .testTarget(name: "SyncEngineTests", dependencies: ["SyncEngine"]),
        .testTarget(name: "StateTests", dependencies: ["State"]),
        .testTarget(name: "ConfigTests", dependencies: ["Config"]),
        .testTarget(name: "PhotoReaderTests", dependencies: ["PhotoReader"]),
        .testTarget(
            name: "PhotoSyncCLITests",
            dependencies: [
                "PhotoSyncCLI",
                .product(name: "AuraFrames", package: "auraframes-swift"),
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
    ]
)

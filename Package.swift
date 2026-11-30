// swift-tools-version: 6.2

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("ExistentialAny"),
    .strictMemorySafety(),
]

let package = Package(
    name: "swift-xcode-build",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "XcodeBuild", targets: ["XcodeBuild"]),
        .executable(name: "swift-xcode-build", targets: ["SwiftXcodeBuildCommand"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.2"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
    ],
    targets: [
        .target(
            name: "XcodeBuild",
            dependencies: [
                .product(name: "Subprocess", package: "swift-subprocess"),
            ],
            swiftSettings: swiftSettings
        ),
        // Everything the swift-xcode-build command does. A target of its own so the tests can reach
        // it; not a product, because the command line is the only contract.
        .target(
            name: "XcodeBuildCommandLine",
            dependencies: [
                "XcodeBuild",
                .product(name: "Subprocess", package: "swift-subprocess"),
            ],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "SwiftXcodeBuildCommand",
            dependencies: [
                "XcodeBuild",
                "XcodeBuildCommandLine",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: swiftSettings
        ),
        // Shared test infrastructure. Not a product, so nothing outside this package can link it.
        .target(
            name: "TestingSupport",
            dependencies: ["XcodeBuild"],
            path: "Tests/TestingSupport",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "XcodeBuildTests",
            dependencies: ["XcodeBuild", "TestingSupport"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "XcodeBuildCommandLineTests",
            dependencies: ["XcodeBuild", "XcodeBuildCommandLine", "TestingSupport"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "SwiftXcodeBuildCommandTests",
            dependencies: [
                "SwiftXcodeBuildCommand",
                "XcodeBuildCommandLine",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: swiftSettings
        ),
    ]
)

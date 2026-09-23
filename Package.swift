// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tick",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TickCore", targets: ["TickCore"]),
        .executable(name: "Tick", targets: ["Tick"]),
    ],
    dependencies: [
        // GRDB 7.9+ requires a swift-tools-version 6.1 toolchain; 7.8.0 is the current
        // 7.x release that builds with Swift 6.0 / Xcode 16.
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.8.0"),
    ],
    targets: [
        .target(
            name: "TickCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .executableTarget(
            name: "Tick",
            dependencies: ["TickCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        // The keyboard surface and the focus machine live in the app target, so the
        // tests that lock them down have to reach into it.
        .testTarget(
            name: "TickAppTests",
            dependencies: ["Tick", "TickCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
        .testTarget(
            name: "TickCoreTests",
            dependencies: ["TickCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .enableUpcomingFeature("ExistentialAny"),
            ]
        ),
    ]
)

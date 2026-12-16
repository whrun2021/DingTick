// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DingTick",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DingTick", targets: ["DingTick"])],
    targets: [
        .target(name: "DingTickCore"),
        .executableTarget(
            name: "DingTick",
            dependencies: ["DingTickCore"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
            ]
        ),
        .testTarget(name: "DingTickCoreTests", dependencies: ["DingTickCore"]),
    ]
)

// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "GlobalAIRadar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GlobalAIRadar", targets: ["GlobalAIRadar"]),
        .executable(name: "radar-cli", targets: ["RadarCLI"]),
    ],
    targets: [
        .target(
            name: "RadarCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "GlobalAIRadar",
            dependencies: ["RadarCore"]
        ),
        .executableTarget(
            name: "RadarCLI",
            dependencies: ["RadarCore"]
        ),
        .testTarget(
            name: "RadarCoreTests",
            dependencies: ["RadarCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)

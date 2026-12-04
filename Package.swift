// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "T3Notch",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "T3Notch", targets: ["T3Notch"]),
        .library(name: "T3NotchCore", targets: ["T3NotchCore"]),
    ],
    targets: [
        .target(
            name: "T3NotchCore",
            path: "Sources/T3NotchCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "T3Notch",
            dependencies: ["T3NotchCore"],
            path: "Sources/T3Notch"
        ),
        .testTarget(
            name: "T3NotchTests",
            dependencies: ["T3NotchCore"],
            path: "Tests/T3NotchTests"
        ),
    ]
)

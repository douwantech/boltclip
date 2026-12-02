// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "BoltClip",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BoltClipCore", targets: ["BoltClipCore"]),
        .executable(name: "BoltClip", targets: ["BoltClip"]),
    ],
    targets: [
        .target(
            name: "BoltClipCore",
            path: "Sources/BoltClipCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "BoltClip",
            dependencies: ["BoltClipCore"],
            path: "Sources/BoltClip"
        ),
        .testTarget(
            name: "BoltClipTests",
            dependencies: ["BoltClipCore"],
            path: "Tests/BoltClipTests"
        ),
    ]
)

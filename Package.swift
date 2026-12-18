// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DevDock",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "DevDockCore",
            targets: ["DevDockCore"]
        ),
        .executable(
            name: "DevDock",
            targets: ["DevDockApp"]
        )
    ],
    targets: [
        .target(
            name: "DevDockCore",
            path: "Sources/DevDockCore"
        ),
        .executableTarget(
            name: "DevDockApp",
            dependencies: ["DevDockCore"],
            path: "Sources/DevDockApp"
        ),
        .testTarget(
            name: "DevDockTests",
            dependencies: ["DevDockCore"],
            path: "Tests/DevDockTests"
        )
    ]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WheelGlide",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "WheelGlideCore",
            targets: ["WheelGlideCore"]
        ),
        .executable(
            name: "WheelGlide",
            targets: ["WheelGlideApp"]
        )
    ],
    targets: [
        .target(
            name: "WheelGlideCore",
            path: "Sources/WheelGlideCore"
        ),
        .executableTarget(
            name: "WheelGlideApp",
            dependencies: ["WheelGlideCore"],
            path: "Sources/WheelGlideApp"
        ),
        .testTarget(
            name: "WheelGlideCoreTests",
            dependencies: ["WheelGlideCore"],
            path: "Tests/WheelGlideCoreTests"
        )
    ]
)

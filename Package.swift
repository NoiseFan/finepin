// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Finepin",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "FinepinCore", targets: ["FinepinCore"])
    ],
    targets: [
        .target(
            name: "FinepinCore",
            path: "Sources/FinepinCore"
        ),
        .testTarget(
            name: "FinepinCoreTests",
            dependencies: ["FinepinCore"]
        )
    ]
)

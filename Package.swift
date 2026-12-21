// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ModelMemBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ModelMemBarCore", targets: ["ModelMemBarCore"]),
        .executable(name: "ModelMemBar", targets: ["ModelMemBar"]),
        .executable(name: "modelmem-cli", targets: ["ModelMemBarCLI"])
    ],
    targets: [
        .target(
            name: "ModelMemBarCore",
            dependencies: [],
            path: "Sources/ModelMemBarCore",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .executableTarget(
            name: "ModelMemBar",
            dependencies: ["ModelMemBarCore"],
            path: "Sources/ModelMemBar"
        ),
        .executableTarget(
            name: "ModelMemBarCLI",
            dependencies: ["ModelMemBarCore"],
            path: "Sources/ModelMemBarCLI"
        ),
        .testTarget(
            name: "ModelMemBarTests",
            dependencies: ["ModelMemBarCore"],
            path: "Tests/ModelMemBarTests"
        )
    ]
)

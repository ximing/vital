// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VitalMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VitalMac", targets: ["VitalMac"])
    ],
    targets: [
        .executableTarget(
            name: "VitalMac",
            path: "Sources/VitalMac"
        ),
        .testTarget(
            name: "VitalMacTests",
            dependencies: ["VitalMac"],
            path: "Tests/VitalMacTests"
        ),
    ]
)

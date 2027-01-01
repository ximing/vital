// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "VitalMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VitalMac", targets: ["VitalMac"])
    ],
    targets: [
        .target(
            name: "MarkdownEngine",
            path: "Vendor/MarkdownEngine/Sources/MarkdownEngine"
        ),
        .executableTarget(
            name: "VitalMac",
            dependencies: ["MarkdownEngine"],
            path: "Sources/VitalMac"
        ),
        .testTarget(
            name: "VitalMacTests",
            dependencies: ["VitalMac", "MarkdownEngine"],
            path: "Tests/VitalMacTests"
        ),
    ]
)

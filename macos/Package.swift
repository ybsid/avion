// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AvionApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AvionApp", targets: ["AvionApp"])
    ],
    targets: [
        .executableTarget(
            name: "AvionApp",
            path: "Sources/AvionApp"
        )
    ]
)

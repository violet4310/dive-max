// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiveMax",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DiveMax", targets: ["DiveMax"])],
    targets: [
        .executableTarget(name: "DiveMax"),
        .testTarget(name: "DiveMaxTests", dependencies: ["DiveMax"])
    ],
    swiftLanguageModes: [.v5]
)

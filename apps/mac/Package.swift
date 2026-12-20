// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Jotfinch", platforms: [.macOS(.v14)],
    products: [.executable(name: "Jotfinch", targets: ["Jotfinch"])],
    targets: [
        .executableTarget(name: "Jotfinch"),
        .testTarget(name: "JotfinchTests", dependencies: ["Jotfinch"])
    ]
)

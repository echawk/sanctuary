// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FixtureDep",
    platforms: [.macOS(.v14)],
    products: [.library(name: "FixtureDep", targets: ["FixtureDep"])],
    targets: [
        .target(name: "CFixture"),
        .target(name: "FixtureDep", dependencies: ["CFixture"]),
    ]
)

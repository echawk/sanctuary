// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "App",
    platforms: [.macOS(.v14)],
    products: [.library(name: "App", targets: ["App"])],
    dependencies: [.package(path: "../FixtureDep")],
    targets: [
        .target(name: "App", dependencies: [.product(name: "FixtureDep", package: "FixtureDep")])
    ]
)

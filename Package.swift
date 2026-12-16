// swift-tools-version: 6.0
import CompilerPluginSupport
import PackageDescription

let package = Package(
    name: "sanctuary",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Sanctuary", targets: ["Sanctuary"]),
        .executable(name: "sanctuary", targets: ["SanctuaryCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        // "from", not "exact": a host package may pin a newer Yams, and SwiftPM needs one version across a path dependency.
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.2.2"),
        // Not semver-tagged: pinned to the release/6.4.4 commit that matches the toolchain.
        .package(
            url: "https://github.com/swiftlang/indexstore-db.git",
            revision: "64aa0b26913249c4e7c21d351a215fba02702003"),
    ],
    targets: [
        .macro(
            name: "SanctuaryMacros",
            dependencies: [
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            ]
        ),
        .target(name: "Sanctuary", dependencies: ["SanctuaryMacros"]),
        .target(
            name: "SanctuaryCore",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
                .product(name: "Yams", package: "Yams"),
                .product(name: "IndexStoreDB", package: "indexstore-db"),
            ]
        ),
        // Named SanctuaryCLI so its module directory cannot collide with the
        // `Sanctuary` library on case-insensitive file systems.
        .executableTarget(name: "SanctuaryCLI", dependencies: ["SanctuaryCore"]),
        .testTarget(
            name: "SanctuaryTests",
            dependencies: [
                "Sanctuary",
                "SanctuaryCore",
                "SanctuaryMacros",
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacrosTestSupport", package: "swift-syntax"),
            ],
            exclude: ["Fixtures"]
        ),
    ]
)

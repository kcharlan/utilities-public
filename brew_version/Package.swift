// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BrewVersion",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "BrewVersionCore", targets: ["BrewVersionCore"]),
        .library(name: "BrewVersionCLI", targets: ["BrewVersionCLI"]),
        .executable(name: "brew-version", targets: ["brew-version"]),
        .executable(name: "BrewVersion", targets: ["BrewVersion"]),
        .executable(name: "BrewVersionTerminal", targets: ["BrewVersionTerminal"])
    ],
    targets: [
        .target(name: "BrewVersionCore"),
        .target(name: "BrewVersionPTY"),
        .executableTarget(name: "BrewVersionTerminal", dependencies: ["BrewVersionPTY", "BrewVersionCore"]),
        .target(name: "BrewVersionCLI", dependencies: ["BrewVersionCore"]),
        .executableTarget(name: "brew-version", dependencies: ["BrewVersionCLI", "BrewVersionCore"]),
        .executableTarget(name: "BrewVersion", dependencies: ["BrewVersionCore"]),
        .testTarget(name: "BrewVersionAppTests", dependencies: ["BrewVersion", "BrewVersionCore"]),
        .testTarget(name: "BrewVersionCoreTests", dependencies: ["BrewVersionCore", "BrewVersionPTY", "BrewVersionTerminal"], resources: [.copy("Fixtures")]),
        .testTarget(name: "BrewVersionCLITests", dependencies: ["BrewVersionCLI", "BrewVersionCore"], resources: [.copy("Fixtures")])
    ],
    swiftLanguageModes: [.v6]
)

// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskWear",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "DiskWearCore", targets: ["DiskWearCore"]),
        .library(name: "DiskWearCLI", targets: ["DiskWearCLI"]),
        .executable(name: "diskwear", targets: ["diskwear"]),
        .executable(name: "DiskWearApp", targets: ["DiskWearApp"])
    ],
    targets: [
        .target(name: "DiskWearCore"),
        .target(name: "DiskWearCLI", dependencies: ["DiskWearCore"]),
        .executableTarget(name: "diskwear", dependencies: ["DiskWearCLI"]),
        .executableTarget(name: "DiskWearApp", dependencies: ["DiskWearCLI"]),
        .testTarget(name: "CoreTests", dependencies: ["DiskWearCore"]),
        .testTarget(name: "CLITests", dependencies: ["DiskWearCLI"]),
        .testTarget(name: "AppTests", dependencies: ["DiskWearApp", "DiskWearCore"])
    ],
    swiftLanguageModes: [.v6]
)

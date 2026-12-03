// swift-tools-version: 6.0
// Port: telltale/Package.swift; Tripwire has no external dependencies.
import PackageDescription
let package = Package(
    name: "Tripwire", platforms: [.macOS("27.0")],
    products: [.library(name: "TripwireCore", targets: ["TripwireCore"]), .executable(name: "Tripwire", targets: ["Tripwire"])],
    targets: [
        .target(name: "TripwireCore"),
        .executableTarget(name: "Tripwire", dependencies: ["TripwireCore"]),
        .testTarget(name: "TripwireAppTests", dependencies: ["Tripwire", "TripwireCore", "TripwireTestSupport"]),
        .target(name: "TripwireTestSupport", dependencies: ["TripwireCore"], path: "Tests/TripwireTestSupport"),
        .testTarget(name: "TripwireCoreTests", dependencies: ["TripwireCore", "TripwireTestSupport"])
    ], swiftLanguageModes: [.v6])

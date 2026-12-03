// swift-tools-version: 6.0
// Port: telltale/Package.swift; Tripwire has no external dependencies.
import PackageDescription
let package = Package(
    name: "Tripwire", platforms: [.macOS("27.0")],
    products: [.library(name: "TripwireCore", targets: ["TripwireCore"])],
    targets: [
        .target(name: "TripwireCore"),
        .target(name: "TripwireTestSupport", dependencies: ["TripwireCore"], path: "Tests/TripwireTestSupport"),
        .testTarget(name: "TripwireCoreTests", dependencies: ["TripwireCore", "TripwireTestSupport"])
    ], swiftLanguageModes: [.v6])

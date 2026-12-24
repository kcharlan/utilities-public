// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "LegacyTransfer",
  platforms: [.macOS("27.0")],
  dependencies: [.package(path: "../..")],
  targets: [
    .executableTarget(name: "LegacyTransfer", dependencies: [
      .product(name: "DiskWearCore", package: "diskwear")
    ]),
    .testTarget(name: "TransferTests", dependencies: ["LegacyTransfer"])
  ]
)

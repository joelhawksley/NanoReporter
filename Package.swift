// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NanoReporter",
    platforms: [.macOS(.v13), .watchOS(.v10)],
    products: [.library(name: "ReporterCore", targets: ["ReporterCore"])],
    targets: [
        .target(name: "ReporterCore"),
        .testTarget(name: "ReporterCoreTests", dependencies: ["ReporterCore"])
    ]
)

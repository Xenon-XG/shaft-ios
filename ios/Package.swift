// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PixShaftCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PixShaftCore", targets: ["PixShaftCore"])],
    targets: [
        .target(name: "PixShaftCore"),
        .testTarget(name: "PixShaftCoreTests", dependencies: ["PixShaftCore"]),
    ]
)

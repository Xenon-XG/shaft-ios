// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PixShaftCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PixShaftCore", targets: ["PixShaftCore"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")
    ],
    targets: [
        .target(name: "PixShaftCore", dependencies: ["ZIPFoundation"]),
        .testTarget(name: "PixShaftCoreTests", dependencies: ["PixShaftCore"]),
    ]
)

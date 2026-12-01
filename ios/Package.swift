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
        .systemLibrary(name: "PixShaftZlib", providers: [.apt(["zlib1g-dev"])]),
        .target(
            name: "PixShaftCore", dependencies: ["ZIPFoundation", "PixShaftZlib"],
            resources: [.copy("Resources/Shaft-SynonymDict.json")]
        ),
        .testTarget(name: "PixShaftCoreTests", dependencies: ["PixShaftCore"]),
    ]
)

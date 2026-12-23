// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BeltCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "BeltCore", targets: ["BeltCore"])],
    targets: [
        .target(name: "BeltCore"),
        .testTarget(name: "BeltCoreTests", dependencies: ["BeltCore"]),
    ]
)

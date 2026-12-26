// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacLockerCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "MacLockerCore", targets: ["MacLockerCore"])],
    targets: [
        .target(name: "MacLockerCore"),
        .testTarget(name: "MacLockerCoreTests", dependencies: ["MacLockerCore"])
    ]
)

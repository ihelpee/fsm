// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "IhelpeeFsm",
    products: [
        .library(name: "IhelpeeFsm", targets: ["IhelpeeFsm"]),
    ],
    targets: [
        .target(name: "IhelpeeFsm"),
        .testTarget(name: "IhelpeeFsmTests", dependencies: ["IhelpeeFsm"]),
    ]
)
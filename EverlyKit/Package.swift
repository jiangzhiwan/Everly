// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "EverlyKit",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "EverlyKit", targets: ["EverlyKit"])
    ],
    targets: [
        .target(name: "EverlyKit")
    ]
)

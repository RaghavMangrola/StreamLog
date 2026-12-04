// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StreamLog",
    platforms: [
        .iOS(.v14),
        .macOS(.v11)
    ],
    products: [
        .library(
            name: "StreamLog",
            targets: ["StreamLog"]
        )
    ],
    targets: [
        .target(
            name: "StreamLog",
            dependencies: []
        ),
        .testTarget(
            name: "StreamLogTests",
            dependencies: ["StreamLog"]
        )
    ],
    swiftLanguageModes: [.v6]
)

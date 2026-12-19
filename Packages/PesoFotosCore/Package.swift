// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PesoFotosCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "PesoFotosCore",
            targets: ["PesoFotosCore"]
        ),
    ],
    targets: [
        .target(
            name: "PesoFotosCore",
            path: "Sources/PesoFotosCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "PesoFotosCoreTests",
            dependencies: ["PesoFotosCore"],
            path: "Tests/PesoFotosCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)

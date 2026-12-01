// swift-tools-version: 6.2
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "TetherClient",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "TetherClient", targets: ["TetherClient"]),
    ],
    dependencies: [
        .package(path: "../TetherCore"),
    ],
    targets: [
        .target(
            name: "TetherClient",
            dependencies: [
                .product(name: "TetherTransport", package: "TetherCore"),
            ],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "TetherClientTests",
            dependencies: [
                "TetherClient",
                .product(name: "TetherCore", package: "TetherCore"),
                .product(name: "TetherTransport", package: "TetherCore"),
            ],
            swiftSettings: strictSettings
        ),
    ]
)

// swift-tools-version: 6.2
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "TetherCore",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "TetherCore", targets: ["TetherCore"]),
        .library(name: "TetherTransport", targets: ["TetherTransport"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.2"),
    ],
    targets: [
        .target(
            name: "TetherCore",
            swiftSettings: strictSettings
        ),
        .target(
            name: "TetherTransport",
            dependencies: [
                "TetherCore",
                .product(name: "X509", package: "swift-certificates"),
            ],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "TetherCoreTests",
            dependencies: ["TetherCore"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "TetherTransportTests",
            dependencies: ["TetherTransport", "TetherCore"],
            swiftSettings: strictSettings
        ),
    ]
)

// swift-tools-version: 6.2
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "TetherHost",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "TetherHost", targets: ["TetherHost"]),
    ],
    dependencies: [
        .package(path: "../TetherCore"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.4"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.2"),
    ],
    targets: [
        .target(
            name: "TetherHost",
            dependencies: [
                .product(name: "TetherTransport", package: "TetherCore"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "TetherHostTests",
            dependencies: ["TetherHost"],
            swiftSettings: strictSettings
        ),
    ]
)

// swift-tools-version: 6.2
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .treatAllWarnings(as: .error),
]

let package = Package(
    name: "TetherUI",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "TetherUI", targets: ["TetherUI"]),
    ],
    dependencies: [
        .package(path: "../TetherCore"),
        .package(path: "../TetherClient"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.4"),
    ],
    targets: [
        .target(
            name: "TetherUI",
            dependencies: [
                .product(name: "TetherClient", package: "TetherClient"),
                .product(name: "TetherCore", package: "TetherCore"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "TetherUITests",
            dependencies: ["TetherUI"],
            swiftSettings: strictSettings
        ),
    ]
)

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
        .package(path: "../../Vendor/SwiftTerm"), // Vendored SwiftTerm 1.99.4 without its build-tool plugin; see Vendor/SwiftTerm/VENDORED.md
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
            resources: [.copy("Fixtures")],
            swiftSettings: strictSettings
        ),
    ]
)

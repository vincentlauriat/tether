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
        // Installs and removes Tether's Claude Code hooks (E03 story 2); the Mac app and tetherd call it.
        .executable(name: "tether-hooks", targets: ["tether-hooks"]),
        // Imports the owner's APNs .p8 key into the login Keychain (E03 story 4).
        .executable(name: "tether-push", targets: ["tether-push"]),
    ],
    dependencies: [
        .package(path: "../TetherCore"),
        // Tests only: end-to-end attach through the real client (the TetherHost target never links it).
        .package(path: "../TetherClient"),
        .package(path: "../../Vendor/SwiftTerm"), // Vendored SwiftTerm 1.99.4 without its build-tool plugin; see Vendor/SwiftTerm/VENDORED.md
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.2"),
    ],
    targets: [
        .target(
            name: "TetherHost",
            dependencies: [
                .product(name: "TetherTransport", package: "TetherCore"),
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ],
            swiftSettings: strictSettings
        ),
        .executableTarget(
            name: "tether-hooks",
            dependencies: ["TetherHost"],
            swiftSettings: strictSettings
        ),
        .executableTarget(
            name: "tether-push",
            dependencies: ["TetherHost"],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "TetherHostTests",
            dependencies: [
                "TetherHost",
                .product(name: "TetherClient", package: "TetherClient"),
            ],
            swiftSettings: strictSettings
        ),
    ]
)

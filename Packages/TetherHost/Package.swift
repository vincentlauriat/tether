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
        // The Linux host's daemon (E05). The Mac's tetherd is the Xcode target Apps/tetherd, embedded in Tether.app.
        .executable(name: "tetherd", targets: ["tetherd"]),
    ],
    dependencies: [
        .package(path: "../TetherCore"),
        // Tests only: end-to-end attach through the real client (the TetherHost target never links it).
        .package(path: "../TetherClient"),
        .package(path: "../../Vendor/SwiftTerm"), // Vendored SwiftTerm 1.99.4 without its build-tool plugin; see Vendor/SwiftTerm/VENDORED.md
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.2"),
        // The Linux host's TLS listener (E05); built on every platform so the Mac tests drive it with the real
        // Network.framework client. Apple's tetherd still listens through Network.framework.
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
        // Linux host only (E05): CryptoKit's API where CryptoKit does not exist.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0"),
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
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "NIOTLS", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ],
            swiftSettings: strictSettings
        ),
        .executableTarget(
            name: "tether-hooks",
            dependencies: ["TetherHost"],
            swiftSettings: strictSettings
        ),
        .executableTarget(
            name: "tetherd",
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
                // Network.framework client: the end-to-end tests run on Apple platforms only.
                .product(name: "TetherClient", package: "TetherClient", condition: .when(platforms: [.macOS])),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
                // The NIO test client: on Linux it replaces the Network.framework one, so the TSP tests drive the
                // Linux host's own listener.
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
            ],
            swiftSettings: strictSettings
        ),
    ]
)

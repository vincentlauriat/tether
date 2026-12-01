// swift-tools-version:6.2

// Vendored copy of SwiftTerm 1.99.4 for Tether. See VENDORED.md.
//
// Differences from the upstream manifest:
// - No SwiftTermBuildInfoPlugin / SwiftTermBuildInfoGenerator: their two outputs are committed
//   under Sources/SwiftTerm/Generated/, so Xcode never asks to trust a build-tool plugin.
// - Only the SwiftTerm library product; tests, samples, Termcast, the fuzzer and the WASM/web
//   targets are not vendored.
// - No package dependencies: swift-png was only linked on Linux/Windows/WASI/Android (PortableGraphics),
//   swift-argument-parser only by Termcast, swift-docc-plugin only for documentation builds.
//   The SwiftTerm target compiles the same sources with the same settings on Apple platforms.

import PackageDescription
import Foundation

let environment = ProcessInfo.processInfo.environment

// A package manifest is compiled and run on the HOST, so `os(Linux)` is false
// when cross-compiling from macOS to Linux. Allow Apple sources to be excluded
// explicitly for that case.
let excludeAppleSources =
    environment["SWIFTTERM_EXCLUDE_APPLE"] == "1"
#if os(Linux) || os(Windows)
let platformExcludes = ["Apple", "Mac", "iOS"]
#else
let platformExcludes: [String] = excludeAppleSources ? ["Apple", "Mac", "iOS"] : []
#endif

var portableTraitSettings: [SwiftSetting] = [
    .define("SWIFTTERM_EMBEDDED", .when(traits: ["Embedded"])),
    .define("SWIFTTERM_WASM", .when(traits: ["Wasm"])),
]

#if compiler(>=6.3)
portableTraitSettings.append(.enableExperimentalFeature("Embedded", .when(traits: ["Embedded"])))
#else
portableTraitSettings.append(.define("SWIFTTERM_EMBEDDED_NEEDS_SWIFT_6_3", .when(traits: ["Embedded"])))
#endif

let package = Package(
    name: "SwiftTerm",
    platforms: [
        .iOS(.v14),
        .macOS(.v11),
        .tvOS(.v13),
        .visionOS(.v1)
    ],
    products: [
        .library(name: "SwiftTerm", targets: ["SwiftTerm"]),
    ],
    traits: [
        .default(enabledTraits: ["PortableGraphics"]),
        .trait(name: "PortableGraphics", description: "PNG and zlib decoders for the full non-Apple core (not vendored)"),
        .trait(
            name: "Embedded",
            description: "Foundation-free portable core for Embedded Swift"
        ),
        .trait(
            name: "Wasm",
            description: "Full WASI core with Foundation and graphics; use Embedded separately for the reduced core",
            enabledTraits: ["PortableGraphics"]
        ),
    ],
    targets: [
        .target(
            name: "SwiftTerm",
            path: "Sources/SwiftTerm",
            exclude: platformExcludes + [
                "Mac/README.md",
                "Apple/Metal/Shaders.metal",
            ],
            swiftSettings: portableTraitSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)

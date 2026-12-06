// swift-tools-version: 6.2
import PackageDescription

// Builds Detta without Xcode: `swift build` only needs the Command Line Tools.
// The Xcode project next to this file still works and stays the reference; this
// is the same sources and the same FluidAudio pin, assembled into an app bundle
// by `scripts/build_app.sh`.
let package = Package(
    name: "Detta",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7"),
    ],
    targets: [
        .executableTarget(
            name: "Detta",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Detta",
            // The asset catalog needs Xcode's actool; the icon is built from the
            // PNGs with iconutil instead.
            exclude: ["Assets.xcassets"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

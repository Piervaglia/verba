// swift-tools-version: 6.2
import PackageDescription

// Builds Verba without Xcode: `swift build` only needs the Command Line Tools.
// `scripts/build_app.sh` (or `make app`) assembles the result into Verba.app.
// To work in Xcode, open this file: Xcode reads Swift packages directly.
let package = Package(
    name: "Verba",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.7"),
    ],
    targets: [
        .executableTarget(
            name: "Verba",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Verba",
            // The asset catalog needs Xcode's actool; the icon is built from the
            // PNGs with iconutil instead.
            exclude: ["Assets.xcassets"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)

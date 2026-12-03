// swift-tools-version: 6.0
import PackageDescription

// Draws Home's spine: the hand-sketched bones and the fibres through them, from the mark's tail down the whole feed.
// It is its own package only so it can be compiled optimized in every build: every bone is its own few dozen strokes,
// worked out again on every frame of a tile opening, which takes 10 to 15 times longer unoptimized (Spine Dev's Debug
// build) than optimized.
// Xcode Cloud starts a TestFlight build only for changes under ios/Spine/Spine, Spine.xcodeproj or Configs, not this
// folder: a change made only here ships no new build.
let package = Package(
    name: "SketchedSpine",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SketchedSpine", targets: ["SketchedSpine"]),
    ],
    targets: [
        .target(
            name: "SketchedSpine",
            swiftSettings: [.unsafeFlags(["-O"])]
        ),
        .testTarget(name: "SketchedSpineTests", dependencies: ["SketchedSpine"]),
    ]
)

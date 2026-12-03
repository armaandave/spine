// swift-tools-version: 6.0
import PackageDescription

// The app's hand-sketched spine, in two places: Home's (the bones and the fibres through them, from the mark's tail down
// the whole feed) and the AI tab's Guide (the mark as a living creature on a big spine, with strands that hold things).
// It is its own package only so it can be compiled optimized in every build: each of Home's bones is a few dozen strokes,
// worked out again on every frame of a tile opening, which takes 10 to 15 times longer unoptimized (Spine Dev's Debug
// build) than optimized, and the Guide's simulation runs on every frame too.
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

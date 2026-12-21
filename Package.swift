// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EchoLens",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: ["Diarizer"]),
        .package(path: "Packages/OverlapONNXRuntime")
    ],
    targets: [
        .executableTarget(
            name: "EchoLens",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "OverlapONNXRuntime", package: "OverlapONNXRuntime"),
            ],
            path: "Sources/EchoLens",
            resources: [.process("Resources")],
            swiftSettings: [
                // Swift 5 language mode keeps strict-concurrency friction low for
                // the real-time audio code (callbacks on Core Audio threads).
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(name: "EchoLensTests", dependencies: ["EchoLens"])
    ]
)

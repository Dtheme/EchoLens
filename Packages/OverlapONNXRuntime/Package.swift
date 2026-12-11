// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OverlapONNXRuntime",
    platforms: [.macOS(.v26)],
    products: [.library(name: "OverlapONNXRuntime", type: .static, targets: ["OverlapONNXRuntime"])],
    targets: [
        .binaryTarget(
            name: "onnxruntime",
            url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.1/onnxruntime-macos-static-xcframework-1.28.1.xcframework.zip",
            checksum: "38c9a1e8bcf2497ff5eb721195743e4b4367ade3cd1eb9869c0cfd1bd367c36b"
        ),
        .target(
            name: "OverlapONNXRuntime",
            dependencies: ["onnxruntime"],
            linkerSettings: [
                .linkedFramework("CoreML"),
                .linkedFramework("Network"),
                .linkedLibrary("c++"),
            ]
        ),
    ]
)

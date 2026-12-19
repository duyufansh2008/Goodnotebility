// swift-tools-version: 5.9
import PackageDescription

// Pin only the iOS frameworks. OCR and speech share one static ONNX Runtime.
// See Vendor/sherpa-onnx/README.md for the upstream manifests and Swift source.
let package = Package(
    name: "NoteOCR", platforms: [.iOS(.v17)],
    products: [
        .library(name: "NoteOCR", targets: ["NoteOCR"]),
        .library(name: "sherpa-onnx", targets: ["SherpaOnnx"])
    ],
    targets: [
        .binaryTarget(
            name: "OnnxruntimeIOS",
            url: "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip",
            checksum: "2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"
        ),
        .binaryTarget(
            name: "SherpaOnnxIOS",
            url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-static.xcframework.zip",
            checksum: "4a4e58ea56acfb240003cb2fcf15c88117b3afbc75e779ab7fa12c7a005c8979"
        ),
        .target(name: "NoteOCR", dependencies: ["OnnxruntimeIOS"],
                linkerSettings: [.linkedFramework("CoreML"), .linkedLibrary("c++")]),
        .target(name: "SherpaOnnx", dependencies: ["OnnxruntimeIOS", "SherpaOnnxIOS"],
                path: "Vendor/sherpa-onnx", exclude: ["LICENSE", "README.md"],
                sources: ["SherpaOnnx.swift"], linkerSettings: [.linkedLibrary("c++")])
    ],
    cxxLanguageStandard: .cxx17
)

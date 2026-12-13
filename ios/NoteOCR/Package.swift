// swift-tools-version: 5.9
import PackageDescription

// Both OCR and sherpa-onnx must use the same iOS binary in the final app.
let package = Package(
    name: "NoteOCR", platforms: [.iOS(.v17)],
    products: [.library(name: "NoteOCR", targets: ["NoteOCR"])],
    dependencies: [.package(url: "https://github.com/csukuangfj/onnxruntime-libs", exact: "1.28.2")],
    targets: [.target(name: "NoteOCR", dependencies: [
        .product(name: "onnxruntime-ios", package: "onnxruntime-libs")
    ], linkerSettings: [.linkedFramework("CoreML"), .linkedLibrary("c++")])],
    cxxLanguageStandard: .cxx17
)

# SherpaOnnx iOS Swift bindings

`SherpaOnnx.swift` is the unmodified [Swift wrapper from sherpa-onnx v2.0.4](https://github.com/k2-fsa/sherpa-onnx/blob/4d40f91e0ddedf4bc7937aee5a2ca5862785a745/swift-api-examples/SherpaOnnx.swift). See [LICENSE](LICENSE). Keep the wrapper, the static Sherpa framework and its ONNX Runtime version in sync with the upstream package manifest when updating.

The app only ships iOS code. Resolving the entire upstream package also extracts macOS frameworks with dangling resource symlinks. Xcode 27.3 rejects those archives before compiling iOS. The local package selects the same two iOS archives and SHA-256 values as [Sherpa 2.0.4](https://github.com/k2-fsa/sherpa-onnx/blob/v2.0.4/Package.swift) and [ONNX Runtime 1.28.2](https://github.com/csukuangfj/onnxruntime-libs/blob/1.28.2/Package.swift).

#import "NoteOCR.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <array>
#include <vector>
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <memory>

static void report(NSError **outError, const std::exception &e) {
    if (outError) *outError = [NSError errorWithDomain:@"bar.miles.ocr" code:1
        userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:e.what()] ?: @"OCR"}];
}

@implementation NoteOCRSession {
    std::unique_ptr<Ort::Session> _session;
    BOOL _checkAcceleratedOutput;
}
- (instancetype)initWithPath:(NSString *)path error:(NSError **)error {
    return [self initWithPath:path preferCoreML:NO error:error];
}

- (instancetype)initWithPath:(NSString *)path preferCoreML:(BOOL)preferCoreML error:(NSError **)error {
    return [self initWithPath:path coreMLWidth:preferCoreML ? 320 : 0 error:error];
}

- (instancetype)initWithPath:(NSString *)path coreMLWidth:(NSInteger)width error:(NSError **)error {
    BOOL preferCoreML = width > 0;
    self = [super init];
    if (!self) return nil;
    try {
        static Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "LocalOCR");
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetGraphOptimizationLevel(preferCoreML ? GraphOptimizationLevel::ORT_ENABLE_BASIC
                                                      : GraphOptimizationLevel::ORT_ENABLE_ALL);
        _checkAcceleratedOutput = preferCoreML;
        if (preferCoreML) {
            auto providers = Ort::GetAvailableProviders();
            if (std::find(providers.begin(), providers.end(), "CoreMLExecutionProvider") == providers.end())
                throw std::runtime_error("Core ML unavailable");
            // Both recognizers use fixed batches and zero-padded widths.
            // Resolve its symbolic dimensions before partitioning the graph.
            options.AddFreeDimensionOverrideByName("DynamicDimension.0", 1);
            options.AddFreeDimensionOverrideByName("DynamicDimension.1", width);
            // Keep the GPU available for handwriting. ORT runs unsupported graph partitions on CPU.
            options.AppendExecutionProvider("CoreML", {{"ModelFormat", "MLProgram"},
                                                        {"MLComputeUnits", "CPUAndNeuralEngine"},
                                                        {"RequireStaticInputShapes", "1"}});
        }
        _session = std::make_unique<Ort::Session>(env, path.fileSystemRepresentation, options);
        if (preferCoreML) {
            const auto shape = _session->GetInputTypeInfo(0).GetTensorTypeAndShapeInfo().GetShape();
            if (shape != std::vector<int64_t>{1, 3, 48, width})
                throw std::runtime_error("Core ML input shape mismatch");
        }
        return self;
    } catch (const std::exception &e) {
        report(error, e);
        return nil;
    }
}

- (NSData *)run:(NSMutableData *)pixels width:(NSInteger)width height:(NSInteger)height
        classes:(NSInteger)classes error:(NSError **)error {
    try {
        if (width < 1 || width > 4096 || height < 1 || height > 4096 ||
            pixels.length != 3 * width * height * sizeof(float)) throw std::invalid_argument("Invalid OCR input");
        Ort::AllocatorWithDefaultOptions allocator;
        auto input = _session->GetInputNameAllocated(0, allocator);
        auto output = _session->GetOutputNameAllocated(0, allocator);
        const char *ins[] = {input.get()}, *outs[] = {output.get()};
        const std::array<int64_t, 4> shape = {1, 3, height, width};
        auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        auto tensor = Ort::Value::CreateTensor<float>(memory, static_cast<float *>(pixels.mutableBytes),
            pixels.length / sizeof(float), shape.data(), shape.size());
        auto result = _session->Run(Ort::RunOptions{nullptr}, ins, &tensor, 1, outs, 1);
        auto meta = result.at(0).GetTensorTypeAndShapeInfo();
        auto dims = meta.GetShape();
        size_t count = meta.GetElementCount();
        if (meta.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || count == 0 || dims.empty() ||
            (classes == 0 ? count != width * height : dims.back() != classes))
            throw std::invalid_argument("Invalid OCR output");
        const auto *scores = result[0].GetTensorData<float>();
        if (_checkAcceleratedOutput) {
            if (dims.size() != 3 || dims[0] != 1 || dims[1] != (width + 3) / 8 ||
                !std::all_of(scores, scores + count, [](float value) { return std::isfinite(value); }))
                throw std::runtime_error("Invalid accelerated OCR output");
        }
        return [NSData dataWithBytes:scores length:count * sizeof(float)];
    } catch (const std::exception &e) {
        report(error, e);
        return nil;
    }
}
@end

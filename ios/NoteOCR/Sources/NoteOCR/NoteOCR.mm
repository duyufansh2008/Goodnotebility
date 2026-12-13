#import "NoteOCR.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <array>
#include <stdexcept>
#include <memory>

static void report(NSError **outError, const std::exception &e) {
    if (outError) *outError = [NSError errorWithDomain:@"bar.miles.ocr" code:1
        userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithUTF8String:e.what()] ?: @"OCR"}];
}

@implementation NoteOCRSession {
    std::unique_ptr<Ort::Session> _session;
}
- (instancetype)initWithPath:(NSString *)path error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    try {
        static Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "LocalOCR");
        Ort::SessionOptions options;
        options.SetIntraOpNumThreads(2);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
        _session = std::make_unique<Ort::Session>(env, path.fileSystemRepresentation, options);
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
        return [NSData dataWithBytes:result[0].GetTensorData<float>() length:count * sizeof(float)];
    } catch (const std::exception &e) {
        report(error, e);
        return nil;
    }
}
@end

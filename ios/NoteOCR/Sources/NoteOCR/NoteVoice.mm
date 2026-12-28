#import "NoteOCR.h"
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <memory>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
using Values = std::vector<Ort::Value>;
using Names = std::vector<const char *>;

template <typename T>
Ort::Value tensor(T *p, std::initializer_list<int64_t> dims) {
    static const auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    size_t count = 1;
    for (auto n : dims) count *= n;
    return Ort::Value::CreateTensor<T>(cpu, p, count, dims.begin(), dims.size());
}

int32_t integer(const Ort::Value &v, size_t index = 0) {
    auto info = v.GetTensorTypeAndShapeInfo();
    if (index >= info.GetElementCount()) throw std::runtime_error("Invalid voice output");
    switch (info.GetElementType()) {
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32: return v.GetTensorData<int32_t>()[index];
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64: return int32_t(v.GetTensorData<int64_t>()[index]);
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL: return v.GetTensorData<bool>()[index];
        default: throw std::runtime_error("Unexpected voice output type");
    }
}

Values run(Ort::Session &graph, const Names &inputs, Values &values, const Names &outputs) {
    if (inputs.size() != values.size()) throw std::runtime_error("Invalid voice inputs");
    return graph.Run(Ort::RunOptions{nullptr}, inputs.data(), values.data(), values.size(),
                     outputs.data(), outputs.size());
}

NSData *waveform(const Values &decoded) {
    auto info = decoded.at(0).GetTensorTypeAndShapeInfo();
    auto shape = info.GetShape();
    const int n = integer(decoded.at(1));
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || shape.size() != 3 ||
        shape[0] != 1 || shape[1] != 2 || n < 2400 || n > shape[2] || n > 960000) return nil;
    auto waves = decoded[0].GetTensorData<float>();
    const uint32_t length = n * 2;
    NSMutableData *data = [NSMutableData dataWithLength:length + 44];
    auto bytes = static_cast<uint8_t *>(data.mutableBytes);
    auto put = [&](int offset, uint32_t value) { std::memcpy(bytes + offset, &value, 4); };
    std::memcpy(bytes, "RIFF", 4);
    put(4, length + 36);
    std::memcpy(bytes + 8, "WAVEfmt ", 8);
    put(16, 16); put(20, 0x00010001); put(24, 48000); put(28, 96000); put(32, 0x00100002);
    std::memcpy(bytes + 36, "data", 4);
    put(40, length);
    auto pcm = reinterpret_cast<int16_t *>(bytes + 44);
    float peak = 0;
    for (int i = 0; i < n; ++i) {
        float x = (waves[i] + waves[i + shape[2]]) * 0.5f;
        if (!std::isfinite(x)) return nil;
        peak = std::max(peak, std::abs(x));
        float fade = std::min({i, n - i - 1, 240}) / 240.f;
        pcm[i] = int16_t(std::clamp(x, -1.f, 1.f) * 32767.f * fade);
    }
    return peak > 0.001f ? data : nil;
}
}

@implementation NoteVoice {
    std::unique_ptr<Ort::Session> _prefill, _step, _sampler, _codec;
}

- (instancetype)initWithDirectory:(NSString *)directory cantonese:(BOOL)cantonese {
    self = [super init];
    if (!self) return nil;
    try {
        static Ort::Env env(ORT_LOGGING_LEVEL_ERROR, "LiveSpeech");
        Ort::SessionOptions opts;
        opts.SetIntraOpNumThreads(3);
        opts.SetInterOpNumThreads(1);
        opts.DisableCpuMemArena();
        opts.SetGraphOptimizationLevel(ORT_ENABLE_ALL);
        auto load = [&](NSString *file) {
            auto path = [directory stringByAppendingPathComponent:file];
            return std::make_unique<Ort::Session>(env, path.fileSystemRepresentation, opts);
        };
        NSString *group = cantonese ? @"yue" : @"base";
        _prefill = load([group stringByAppendingPathComponent:@"moss_tts_prefill.onnx"]);
        _step = load([group stringByAppendingPathComponent:@"moss_tts_decode_step.onnx"]);
        _sampler = load([group stringByAppendingPathComponent:@"moss_tts_local_fixed_sampled_frame.onnx"]);
        _codec = load(@"codec/moss_audio_tokenizer_decode_full.onnx");
        return self;
    } catch (const std::exception &e) {
#if DEBUG
        NSLog(@"Live voice unavailable: %s", e.what());
#endif
        return nil;
    }
}

- (NSData *)render:(NSData *)rows cancelled:(BOOL (^)(void))cancelled {
    try {
        if (!_codec || cancelled() || rows.length % (17 * 4) != 0) return nil;
        int32_t length = int32_t(rows.length / (17 * 4));
        if (length < 1 || length > 640) return nil;
        std::vector<int32_t> ids(length * 17), mask(length, 1), seen(16 * 1024, 0), frames;
        std::memcpy(ids.data(), rows.bytes, rows.length);
        // Explicit names keep the paired key/value tensors in layer order across exports.
        std::vector<std::string> names;
        names.reserve(48);
        Names past{"input_ids", "past_valid_lengths"}, present{"global_hidden"};
        for (int i = 0; i < 12; ++i) {
            for (auto stem : {"key_", "value_"}) {
                names.emplace_back(std::string("past_") + stem + std::to_string(i));
                past.push_back(names.back().c_str());
                names.emplace_back(std::string("present_") + stem + std::to_string(i));
                present.push_back(names.back().c_str());
            }
        }
        Values inputs;
        inputs.push_back(tensor(ids.data(), {1, length, 17}));
        inputs.push_back(tensor(mask.data(), {1, length}));
        auto state = run(*_prefill, {"input_ids", "attention_mask"}, inputs, present);
        std::mt19937 rng(arc4random());
        std::uniform_real_distribution<float> unit(0.f, 0.99999994f);
        for (int32_t count = 0; count < 220 && !cancelled(); ++count) {
            auto info = state[0].GetTensorTypeAndShapeInfo();
            if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
                info.GetElementCount() < 768 || info.GetShape().back() != 768) return nil;
            float *hidden = state[0].GetTensorMutableData<float>() + info.GetElementCount() - 768;
            std::array<float, 17> noise;
            for (auto &x : noise) x = unit(rng);
            Values sample;
            sample.push_back(tensor(hidden, {1, 768}));
            sample.push_back(tensor(seen.data(), {1, 16, 1024}));
            sample.push_back(tensor(noise.data(), {1}));
            sample.push_back(tensor(noise.data() + 1, {1, 16}));
            auto next = run(*_sampler, {"global_hidden", "repetition_seen_mask", "assistant_random_u",
                                        "audio_random_u"}, sample, {"should_continue", "frame_token_ids"});
            if (cancelled()) return nil;
            if (!integer(next[0])) {
                if (frames.empty()) return nil;
                Values codes;
                codes.push_back(tensor(frames.data(), {1, count, 16}));
                codes.push_back(tensor(&count, {1}));
                return waveform(run(*_codec, {"audio_codes", "audio_code_lengths"}, codes,
                                    {"audio", "audio_lengths"}));
            }
            std::array<int32_t, 17> row{9};
            for (int i = 0; i < 16; ++i) {
                auto code = integer(next[1], i);
                if (code < 0 || code >= 1024) return nil;
                seen[i * 1024 + code] = 1;
                frames.push_back(code);
                row[i + 1] = code;
            }
            Values advance;
            advance.push_back(tensor(row.data(), {1, 1, 17}));
            advance.push_back(tensor(&length, {1}));
            for (size_t i = 1; i < state.size(); ++i) advance.push_back(std::move(state[i]));
            state = run(*_step, past, advance, present);
            ++length;
        }
    } catch (const std::exception &e) {
#if DEBUG
        NSLog(@"Live voice synthesis failed: %s", e.what());
#endif
    }
    return nil;
}
@end

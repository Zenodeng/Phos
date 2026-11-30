#include "ai/neural_denoise.h"
#include "ai/image_map.h"
#include "ai/onnx_runtime.h"
#include <opencv2/core.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace phos::ai {

namespace {

float srgbToLinear1(float srgb) {
    const float x = std::clamp(srgb, 0.0f, 1.0f);
    return x <= 0.04045f ? x / 12.92f : std::pow((x + 0.055f) / 1.055f, 2.4f);
}

void runDenoiseModel(const std::filesystem::path& model, int width, int height,
                     std::vector<float>& rgba, double strength01, double detail01, bool directMl) {
    auto session = openOnnxSession(model, directMl);
    if (session.GetInputCount() != 1 || session.GetOutputCount() < 1)
        throw std::runtime_error("Unexpected denoise model I/O count");
    auto info = session.GetInputTypeInfo(0).GetTensorTypeAndShapeInfo();
    auto dims = info.GetShape();
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || dims.size() != 4 ||
        (dims[1] != 3 && dims[1] >= 0))
        throw std::runtime_error("Denoise model must accept NCHW 3-channel float RGB");

    Ort::AllocatorWithDefaultOptions allocator;
    auto inName = session.GetInputNameAllocated(0, allocator);
    auto outName = session.GetOutputNameAllocated(0, allocator);
    const char* names[]{inName.get()};
    const char* outs[]{outName.get()};
    auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);

    constexpr int halo = 12;
    auto tileDim = [](int64_t fixed, int full) {
        if (fixed > 2 * halo && fixed <= 512) return static_cast<int>(fixed);
        return std::min(256, std::max(64, ((full + 31) / 32) * 32));
    };
    const int tileW = tileDim(dims[3], width), tileH = tileDim(dims[2], height);
    const int usableW = tileW - 2 * halo, usableH = tileH - 2 * halo;
    const size_t plane = static_cast<size_t>(tileW) * tileH;
    std::vector<float> input(plane * 3), outputBuf(rgba.size());
    std::memcpy(outputBuf.data(), rgba.data(), rgba.size() * sizeof(float));
    const std::array<int64_t, 4> shape{1, 3, tileH, tileW};

    // Retain crisp high-frequency luminance micro-detail proportionally to detailPreserve01 & (1 - strength01)
    const float blend = static_cast<float>(std::clamp(strength01 * (1.0 - detail01 * 0.28), 0.0, 1.0));

    for (int top = 0; top < height; top += usableH) {
        for (int left = 0; left < width; left += usableW) {
            for (int y = 0; y < tileH; ++y) {
                int sy = std::clamp(top + y - halo, 0, height - 1);
                for (int x = 0; x < tileW; ++x) {
                    int sx = std::clamp(left + x - halo, 0, width - 1);
                    const float* px = rgba.data() + (static_cast<size_t>(sy) * width + sx) * 4;
                    size_t off = static_cast<size_t>(y) * tileW + x;
                    input[0 * plane + off] = toSrgb(px[0]);
                    input[1 * plane + off] = toSrgb(px[1]);
                    input[2 * plane + off] = toSrgb(px[2]);
                }
            }
            auto tensor = Ort::Value::CreateTensor<float>(mem, input.data(), input.size(), shape.data(), shape.size());
            auto res = session.Run(Ort::RunOptions{nullptr}, names, &tensor, 1, outs, 1);
            auto outInfo = res[0].GetTensorTypeAndShapeInfo();
            const std::vector<int64_t> expected{1, 3, tileH, tileW};
            if (outInfo.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || outInfo.GetShape() != expected)
                throw std::runtime_error("Unexpected neural denoise output shape");
            const float* outData = res[0].GetTensorData<float>();

            const int copyH = std::min(usableH, height - top);
            const int copyW = std::min(usableW, width - left);
            for (int y = 0; y < copyH; ++y) {
                for (int x = 0; x < copyW; ++x) {
                    size_t tileOff = static_cast<size_t>(y + halo) * tileW + (x + halo);
                    float* dst = outputBuf.data() + (static_cast<size_t>(top + y) * width + (left + x)) * 4;
                    const float* orig = rgba.data() + (static_cast<size_t>(top + y) * width + (left + x)) * 4;
                    for (int c = 0; c < 3; ++c) {
                        float v = srgbToLinear1(outData[c * plane + tileOff]);
                        float hdrTail = std::max(0.0f, orig[c] - 1.0f);
                        dst[c] = orig[c] * (1.0f - blend) + (v + hdrTail) * blend;
                    }
                }
            }
        }
    }
    rgba.swap(outputBuf);
}

} // namespace

bool applyNeuralDenoiseOnnx(const std::filesystem::path& modelPath, int width, int height,
                            std::vector<float>& rgbaLinear, double strength01, double detailPreserve01,
                            std::string& backend, std::string& error) {
    error.clear();
    if (width <= 0 || height <= 0 || strength01 <= 0.001) return false;
    std::error_code ec;
    if (!std::filesystem::is_regular_file(modelPath, ec)) return false;

    for (bool dml : {true, false}) {
        try {
            runDenoiseModel(modelPath, width, height, rgbaLinear, strength01, detailPreserve01, dml);
            backend = dml ? "Neural Denoise ONNX (DirectML)" : "Neural Denoise ONNX (CPU)";
            return true;
        } catch (const std::exception& ex) {
            error = ex.what();
        }
    }
    return false;
}

} // namespace phos::ai

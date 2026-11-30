#include "ai/super_resolution.h"

#include "ai/onnx_runtime.h"
#include <opencv2/imgproc.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace phos::ai {

namespace {

float toSrgb(float linear) {
    const float x = std::clamp(linear, 0.0f, 1.0f);
    return x <= 0.0031308f ? 12.92f * x : 1.055f * std::pow(x, 1.0f / 2.4f) - 0.055f;
}

float toLinear(float srgb) {
    const float x = std::clamp(srgb, 0.0f, 1.0f);
    return x <= 0.04045f ? x / 12.92f : std::pow((x + 0.055f) / 1.055f, 2.4f);
}

void runModel(const std::filesystem::path& model, const cv::Mat& source, cv::Mat& target, bool directMl) {
    auto session = openOnnxSession(model, directMl);
    if (session.GetInputCount() != 1 || session.GetOutputCount() != 1)
        throw std::runtime_error("Expected a single-input, single-output x2 model");
    auto inputType = session.GetInputTypeInfo(0);
    auto inputInfo = inputType.GetTensorTypeAndShapeInfo();
    if (inputInfo.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
        throw std::runtime_error("The x2 model expects an unsupported input type");
    const auto declared = inputInfo.GetShape();
    if (declared.size() != 4 || (declared[0] != 1 && declared[0] >= 0) || (declared[1] != 3 && declared[1] >= 0))
        throw std::runtime_error("The x2 model must accept NCHW RGB");

    Ort::AllocatorWithDefaultOptions allocator;
    auto inName = session.GetInputNameAllocated(0, allocator);
    auto outName = session.GetOutputNameAllocated(0, allocator);
    const char* names[]{inName.get()};
    const char* outputs[]{outName.get()};
    auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);

    constexpr int halo = 16;
    const auto tileShape = [&](int64_t fixed) -> int {
        if (fixed < 0) return std::min(192, std::max(64, ((std::min(source.rows, source.cols) + 1) / 2) * 2 + 32));
        if (fixed <= 2 * halo || fixed > 512 || fixed % 2 != 0)
            throw std::runtime_error("Unsupported fixed x2 tile size");
        return static_cast<int>(fixed);
    };
    const int tileHeight = tileShape(declared[2]), tileWidth = tileShape(declared[3]);
    const int usableWidth = tileWidth - 2 * halo, usableHeight = tileHeight - 2 * halo;
    const size_t inputPlane = static_cast<size_t>(tileWidth) * tileHeight;
    const size_t outputPlane = inputPlane * 4;
    std::vector<float> input(inputPlane * 3);
    const std::array<int64_t, 4> inputShape{1, 3, tileHeight, tileWidth};
    for (int top = 0; top < source.rows; top += usableHeight) {
        for (int left = 0; left < source.cols; left += usableWidth) {
            for (int y = 0; y < tileHeight; ++y) {
                const auto* row = source.ptr<cv::Vec4f>(std::clamp(top + y - halo, 0, source.rows - 1));
                for (int x = 0; x < tileWidth; ++x) {
                    const auto& px = row[std::clamp(left + x - halo, 0, source.cols - 1)];
                    for (int channel = 0; channel < 3; ++channel)
                        input[channel * inputPlane + static_cast<size_t>(y) * tileWidth + x] = toSrgb(px[channel]);
                }
            }
            auto tensor = Ort::Value::CreateTensor<float>(memory, input.data(), input.size(), inputShape.data(), inputShape.size());
            auto values = session.Run(Ort::RunOptions{nullptr}, names, &tensor, 1, outputs, 1);
            const auto shape = values[0].GetTensorTypeAndShapeInfo();
            const std::vector<int64_t> expected{1, 3, tileHeight * 2, tileWidth * 2};
            if (shape.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || shape.GetShape() != expected)
                throw std::runtime_error("The ONNX model did not return a float RGB image at 2x size");
            const auto* result = values[0].GetTensorData<float>();

            const int copyHeight = 2 * std::min(usableHeight, source.rows - top);
            const int copyWidth = 2 * std::min(usableWidth, source.cols - left);
            for (int y = 0; y < copyHeight; ++y) {
                auto* row = target.ptr<cv::Vec4f>(top * 2 + y) + left * 2;
                for (int x = 0; x < copyWidth; ++x) {
                    const size_t offset = static_cast<size_t>(y + 2 * halo) * tileWidth * 2 + x + 2 * halo;
                    for (int channel = 0; channel < 3; ++channel) {
                        const float encoded = result[channel * outputPlane + offset];
                        if (!std::isfinite(encoded)) throw std::runtime_error("The ONNX model returned non-finite output");
                        row[x][channel] = toLinear(encoded) + std::max(row[x][channel] - 1.0f, 0.0f);
                    }
                }
            }
        }
    }
}

} // namespace

bool upscale2x(const std::filesystem::path& modelPath, std::vector<float>& pixels, int& width, int& height,
               int maxEdge, std::string& backend, std::string& error) {
    try {
        const cv::Mat input(height, width, CV_32FC4, pixels.data());
        cv::Mat source = input;
        if (maxEdge > 0 && std::max(width, height) * 2 > maxEdge) {
            const double ratio = static_cast<double>(maxEdge) / (2 * std::max(width, height));
            cv::resize(input, source,
                cv::Size(std::max(1, static_cast<int>(std::lround(width * ratio))),
                         std::max(1, static_cast<int>(std::lround(height * ratio)))),
                0, 0, cv::INTER_AREA);
        }
        if (static_cast<uint64_t>(source.cols) * source.rows * 4 > 80'000'000ULL) {
            error = "Choose a smaller long-edge limit for 2x export";
            return false;
        }

        cv::Mat result;
        const cv::Size target(source.cols * 2, source.rows * 2);
        auto lanczos = [&]() {
            cv::resize(source, result, target, 0, 0, cv::INTER_LANCZOS4);
        };
        lanczos();
        backend = "Lanczos 2x";
        if (std::error_code status; std::filesystem::is_regular_file(modelPath, status)) {
            try {
                try {
                    runModel(modelPath, source, result, true);
                    backend = "ONNX DirectML 2x";
                } catch (const std::exception&) {
                    lanczos();
                    runModel(modelPath, source, result, false);
                    backend = "ONNX CPU 2x";
                }
            } catch (const std::exception&) {
                lanczos();
            }
        }

        width = result.cols;
        height = result.rows;
        const float* begin = result.ptr<float>();
        pixels.assign(begin, begin + result.total() * 4);
        return true;
    } catch (const std::exception& exception) {
        error = exception.what();
        return false;
    }
}

} // namespace phos::ai

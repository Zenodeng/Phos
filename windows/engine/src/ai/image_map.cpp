#include "ai/image_map.h"
#include "ai/onnx_runtime.h"

#include <opencv2/imgproc.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace phos::ai {

float toSrgb(float linear) {
    const float x = std::clamp(linear, 0.0f, 1.0f);
    return x <= 0.0031308f ? 12.92f * x : 1.055f * std::pow(x, 1.0f / 2.4f) - 0.055f;
}

cv::Mat predictImageMap(const std::filesystem::path& model, const cv::Mat& source, bool dml, ImageMapKind kind) {
    auto cached = acquireOnnxSession(model, dml);
    auto& session = *cached;
    if (session.GetInputCount() != 1 || session.GetOutputCount() == 0)
        throw std::runtime_error("Unexpected image model inputs");
    auto descriptor = session.GetInputTypeInfo(0);
    auto tensorInfo = descriptor.GetTensorTypeAndShapeInfo();
    auto inputDimensions = tensorInfo.GetShape();
    if (tensorInfo.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || inputDimensions.size() != 4 ||
        (inputDimensions[0] != 1 && inputDimensions[0] >= 0) || (inputDimensions[1] != 3 && inputDimensions[1] >= 0))
        throw std::runtime_error("Unexpected image model image layout");

    const bool depth = kind == ImageMapKind::InverseDepth;
    const bool sky = kind == ImageMapKind::Sky;
    const bool subject = kind == ImageMapKind::Subject;
    auto size = [depth, sky, subject](int64_t fixed, int view, int other) {
        if (fixed > 1024 || (fixed > 0 && fixed < 32)) throw std::runtime_error("Unexpected image model input size");
        if (fixed > 0) return static_cast<int>(fixed);
        if (sky || subject) return 320;
        const int edge = depth ? 518 : 512, multiple = depth ? 14 : 32;
        return std::clamp(static_cast<int>(std::lround(double(edge) * view / std::max(view, other) / multiple)) * multiple, multiple, edge);
    };
    const int cols = size(inputDimensions[3], source.cols, source.rows);
    const int rows = size(inputDimensions[2], source.rows, source.cols);
    cv::Mat resized;
    cv::resize(source, resized, cv::Size(cols, rows), 0, 0, depth ? cv::INTER_CUBIC : cv::INTER_AREA);
    const size_t plane = static_cast<size_t>(cols) * rows;
    std::vector<float> input(plane * 3);
    constexpr float mean[]{0.485f, 0.456f, 0.406f}, deviation[]{0.229f, 0.224f, 0.225f};
    for (int y = 0; y < rows; ++y) {
        const auto* px = resized.ptr<cv::Vec4f>(y);
        for (int x = 0; x < cols; ++x) {
            for (int c = 0; c < 3; ++c) {
                const float srgb = toSrgb(px[x][c]);
                input[c * plane + static_cast<size_t>(y) * cols + x] = (depth || sky || subject) ? (srgb - mean[c]) / deviation[c] : 2 * srgb - 1;
            }
        }
    }

    Ort::AllocatorWithDefaultOptions allocator;
    auto inputName = session.GetInputNameAllocated(0, allocator);
    auto matteName = session.GetOutputNameAllocated(sky || subject ? 0 : session.GetOutputCount() - 1, allocator);
    const char* names[]{inputName.get()};
    const char* results[]{matteName.get()};
    const std::array<int64_t, 4> shape{1, 3, rows, cols};
    auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    auto tensor = Ort::Value::CreateTensor<float>(memory, input.data(), input.size(), shape.data(), shape.size());
    auto output = session.Run(Ort::RunOptions{nullptr}, names, &tensor, 1, results, 1);
    auto info = output[0].GetTensorTypeAndShapeInfo();
    auto dims = info.GetShape();
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || dims.size() < 2 ||
        dims[dims.size() - 2] <= 0 || dims.back() <= 0 ||
        dims[dims.size() - 2] > 1024 || dims.back() > 1024 ||
        info.GetElementCount() != static_cast<size_t>(dims[dims.size() - 2] * dims.back()))
        throw std::runtime_error("Unexpected image model matte dimensions");

    const int outRows = static_cast<int>(dims[dims.size() - 2]), outCols = static_cast<int>(dims.back());
    cv::Mat matte(outRows, outCols, CV_32FC1);
    const auto* data = output[0].GetTensorData<float>();
    for (int y = 0; y < outRows; ++y) {
        auto* row = matte.ptr<float>(y);
        for (int x = 0; x < outCols; ++x) {
            const float value = data[static_cast<size_t>(y) * outCols + x];
            row[x] = std::isfinite(value) ? (depth ? value : std::clamp(value, 0.0f, 1.0f)) : 0.0f;
        }
    }
    if (subject) {
        double minimum, maximum;
        cv::minMaxLoc(matte, &minimum, &maximum);
        if (maximum - minimum > 1e-5) matte.convertTo(matte, CV_32F, 1.0 / (maximum - minimum), -minimum / (maximum - minimum));
    }
    if (depth) {
        double nearValue, farValue;
        cv::minMaxLoc(matte, &farValue, &nearValue);
        const double span = std::max(nearValue - farValue, 1e-5);
        matte.convertTo(matte, CV_32F, -1.0 / span, nearValue / span);
    }
    return matte;
}

} // namespace phos::ai

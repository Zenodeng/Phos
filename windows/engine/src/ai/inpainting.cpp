#include "ai/inpainting.h"
#include "ai/image_map.h"
#include "ai/onnx_runtime.h"
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace phos::ai {
namespace {

cv::Mat infer(const std::filesystem::path& model, const cv::Mat& original, const cv::Mat& mask) {
    constexpr int side = 512;
    constexpr size_t plane = side * side;
    const double scale = double(side) / std::max(original.cols, original.rows);
    const cv::Size size{std::max(1, int(std::lround(original.cols * scale))),
                        std::max(1, int(std::lround(original.rows * scale)))};
    cv::Mat resized, resizedMask, pixels, stencil;
    cv::resize(original, resized, size, 0, 0, scale < 1 ? cv::INTER_AREA : cv::INTER_LINEAR);
    cv::resize(mask, resizedMask, size, 0, 0, cv::INTER_NEAREST);
    const int x = (side - size.width) / 2, y = (side - size.height) / 2;
    cv::copyMakeBorder(resized, pixels, y, side - size.height - y, x, side - size.width - x, cv::BORDER_REPLICATE);
    cv::copyMakeBorder(resizedMask, stencil, y, side - size.height - y, x, side - size.width - x, cv::BORDER_CONSTANT);
    std::vector<float> imageInput(plane * 3), maskInput(plane);
    for (int row = 0; row < side; ++row) {
        const auto* pixel = pixels.ptr<cv::Vec4f>(row);
        const auto* marked = stencil.ptr<uint8_t>(row);
        for (int col = 0; col < side; ++col) {
            const auto i = static_cast<size_t>(row) * side + col;
            for (int c = 0; c < 3; ++c) imageInput[i + c * plane] = toSrgb(pixel[col][c]);
            maskInput[i] = marked[col] ? 1.0f : 0.0f;
        }
    }

    auto session = openOnnxSession(model, false);
    if (session.GetInputCount() != 2 || session.GetOutputCount() != 1)
        throw std::runtime_error("Unexpected LaMa model interface");
    constexpr std::array<int64_t, 4> imageShape{1, 3, side, side}, maskShape{1, 1, side, side};
    const char* names[]{"image", "mask"};
    Ort::AllocatorWithDefaultOptions allocator;
    auto outputName = session.GetOutputNameAllocated(0, allocator);
    const char* namesOut[]{outputName.get()};
    auto memory = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
    std::array<Ort::Value, 2> tensors{
        Ort::Value::CreateTensor<float>(memory, imageInput.data(), imageInput.size(), imageShape.data(), imageShape.size()),
        Ort::Value::CreateTensor<float>(memory, maskInput.data(), maskInput.size(), maskShape.data(), maskShape.size())
    };
    auto output = session.Run(Ort::RunOptions{nullptr}, names, tensors.data(), tensors.size(), namesOut, 1);
    const auto info = output.front().GetTensorTypeAndShapeInfo();
    const auto type = info.GetElementType();
    if (info.GetShape() != std::vector<int64_t>(imageShape.begin(), imageShape.end()) ||
        (type != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT && type != ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT8))
        throw std::runtime_error("Unexpected LaMa output type or size");
    const auto* floatResult = type == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ? output.front().GetTensorData<float>() : nullptr;
    const auto* bytes = floatResult ? nullptr : output.front().GetTensorData<uint8_t>();
    cv::Mat filled(size, CV_32FC4);
    for (int row = 0; row < size.height; ++row) {
        auto* pixel = filled.ptr<cv::Vec4f>(row);
        for (int col = 0; col < size.width; ++col) {
            const auto offset = static_cast<size_t>(row + y) * side + col + x;
            for (int c = 0; c < 3; ++c) {
                const auto i = offset + c * plane;
                const float value = floatResult ? floatResult[i] : static_cast<float>(bytes[i]);
                const float v = std::clamp(value / 255.0f, 0.0f, 1.0f);
                pixel[col][c] = v <= 0.04045f ? v / 12.92f : std::pow((v + 0.055f) / 1.055f, 2.4f);
            }
            pixel[col][3] = 1.0f;
        }
    }
    cv::Mat result;
    cv::resize(filled, result, original.size(), 0, 0, cv::INTER_LINEAR);
    return result;
}

} // namespace

bool inpaintLaMa(const std::filesystem::path& model, const cv::Mat& image, const cv::Mat& mask,
                 cv::Mat& replacement, std::string& backend) {
    // This export's FFT decomposition uses batched MatMul unsupported by the local DirectML provider.
    try {
        replacement = infer(model, image, mask);
        backend = "LaMa (CPU)";
        return true;
    } catch (const std::exception&) {
        return false;
    }
}
} // namespace phos::ai

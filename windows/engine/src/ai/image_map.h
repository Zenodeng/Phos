#pragma once
#include <filesystem>
#include <opencv2/core.hpp>

namespace phos::ai {
enum class ImageMapKind { Portrait, InverseDepth, Sky, Subject };
float toSrgb(float linear);
cv::Mat predictImageMap(const std::filesystem::path& model, const cv::Mat& source, bool dml, ImageMapKind kind);
cv::Mat estimateForeground(const cv::Mat& source);
cv::Mat skyMask(const std::filesystem::path& model, const cv::Mat& source);
} // namespace phos::ai

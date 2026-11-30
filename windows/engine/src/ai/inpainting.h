#pragma once
#include <filesystem>
#include <opencv2/core.hpp>
#include <string>

namespace phos::ai {
bool inpaintLaMa(const std::filesystem::path& model, const cv::Mat& image, const cv::Mat& mask,
                 cv::Mat& replacement, std::string& backend);
}

#pragma once
#include "core/edit_params.h"
#include <filesystem>
#include <opencv2/core.hpp>

namespace phos::ai {

bool isPortraitPartKind(core::MaskKind kind);

// Computes a single-channel CV_32FC1 [0..1] mask for any of the 8 portrait semantic parts.
// Uses optional BiSeNet ONNX model if installed, otherwise uses personMatte + anthropometric YCrCb/HSV fallbacks.
cv::Mat portraitPartMask(core::MaskKind kind, const cv::Mat& sourceRgba32f, const cv::Mat& personMatte,
                         const std::filesystem::path& optionalModelPath);

} // namespace phos::ai

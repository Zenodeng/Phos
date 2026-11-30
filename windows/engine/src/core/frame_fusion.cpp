#include "core/frame_fusion.h"
#include "io/image_export.h"
#include "io/raw_decoder.h"

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <opencv2/imgproc.hpp>
#include <opencv2/video/tracking.hpp>

namespace fs = std::filesystem;

namespace phos::core {

namespace {

cv::Mat centerFit(const cv::Mat& image, cv::Size target) {
    if (image.size() == target) return image;
    const double factor = static_cast<double>(target.width) / target.height;
    const int width = std::clamp(static_cast<int>(std::round(image.rows * factor)), 1, image.cols);
    const int height = std::clamp(static_cast<int>(std::round(image.cols / factor)), 1, image.rows);
    const cv::Rect crop((image.cols - width) / 2, (image.rows - height) / 2, width, height);
    cv::Mat normalized;
    cv::resize(image(crop), normalized, target, 0, 0,
               width >= target.width ? cv::INTER_AREA : cv::INTER_LINEAR);
    return normalized;
}

cv::Mat alignmentPreview(const cv::Mat& rgba, cv::Size sz) {
    cv::Mat small, gray;
    cv::resize(rgba, small, sz, 0, 0, cv::INTER_AREA);
    cv::cvtColor(small, gray, cv::COLOR_RGBA2GRAY);
    cv::max(gray, 0.01, gray);
    cv::log(gray, gray);
    return gray;
}

bool alignFrame(const cv::Mat& referenceGray, const cv::Mat& candidate, AlignmentMode method, cv::Mat& output) {
    if (method == AlignmentMode::None) {
        output = candidate;
        return true;
    }
    auto moving = alignmentPreview(candidate, referenceGray.size());
    cv::Mat window;
    cv::createHanningWindow(window, referenceGray.size(), CV_32F);
    double strength = 0.0;
    auto delta = cv::phaseCorrelate(referenceGray.clone(), moving.clone(), window, &strength);
    if (!std::isfinite(strength) || strength <= 0.03 ||
        std::abs(delta.x) > moving.cols * 0.25 || std::abs(delta.y) > moving.rows * 0.25)
        return false;

    try {
        cv::Mat homography = cv::Mat::eye(3, 3, CV_32F);
        homography.at<float>(0, 2) = static_cast<float>(delta.x);
        homography.at<float>(1, 2) = static_cast<float>(delta.y);
        if (method == AlignmentMode::Perspective) {
            const double score = cv::findTransformECC(referenceGray, moving, homography, cv::MOTION_HOMOGRAPHY,
                cv::TermCriteria(cv::TermCriteria::COUNT | cv::TermCriteria::EPS, 50, 1e-5));
            if (!std::isfinite(score) || score < 0.7) return false;
        }

        cv::Mat test, fullMask(referenceGray.size(), CV_8UC1, cv::Scalar(255)), valid;
        cv::warpPerspective(moving, test, homography, moving.size(), cv::INTER_LINEAR | cv::WARP_INVERSE_MAP);
        cv::warpPerspective(fullMask, valid, homography, moving.size(), cv::INTER_NEAREST | cv::WARP_INVERSE_MAP);
        if (cv::countNonZero(valid) < valid.rows * valid.cols * 0.65) return false;
        const double quality = cv::computeECC(referenceGray, test, valid);
        if (!std::isfinite(quality) || quality < 0.7) return false;

        cv::Matx33d previewScale(static_cast<double>(moving.cols) / candidate.cols, 0, 0,
                                 0, static_cast<double>(moving.rows) / candidate.rows, 0,
                                 0, 0, 1);
        cv::Mat h64;
        homography.convertTo(h64, CV_64F);
        cv::Mat transform = cv::Mat(previewScale.inv()) * h64 * cv::Mat(previewScale);
        cv::warpPerspective(candidate, output, transform, candidate.size(), cv::INTER_LINEAR | cv::WARP_INVERSE_MAP);
        return true;
    } catch (const cv::Exception&) {
        return false;
    }
}

float luma(const cv::Vec4f& pixel) {
    return 0.2126f * pixel[0] + 0.7152f * pixel[1] + 0.0722f * pixel[2];
}

void accumulate(const cv::Mat& reference, const cv::Mat& frame, FusionMode mode, cv::Mat& sum) {
    cv::parallel_for_(cv::Range(0, frame.rows), [&](const cv::Range& rows) {
        for (int y = rows.start; y < rows.end; ++y) {
            const auto* ref = reference.ptr<cv::Vec4f>(y);
            const auto* src = frame.ptr<cv::Vec4f>(y);
            auto* out = sum.ptr<cv::Vec4f>(y);
            for (int x = 0; x < frame.cols; ++x) {
                float weight = std::clamp(src[x][3], 0.0f, 1.0f);
                if (weight <= 0.001f) continue;
                const float luminance = std::max(luma(src[x]), 0.0f);
                if (mode == FusionMode::Exposure) {
                    const float perceptual = std::sqrt(std::clamp(luminance, 0.0f, 1.0f));
                    const float delta = (perceptual - 0.5f) * 5.0f;
                    weight *= std::exp(-0.5f * delta * delta);
                }

                const float refLuma = std::max(luma(ref[x]), 0.0f);
                const bool diverges = mode == FusionMode::Denoise &&
                    std::abs(luminance - refLuma) > 0.035f + 0.12f * std::sqrt(refLuma);
                const auto& pixel = diverges ? ref[x] : src[x];
                for (int c = 0; c < 3; ++c) out[x][c] += pixel[c] * weight;
                out[x][3] += weight;
            }
        }
    });
}

} // namespace

bool fuseFiles(const std::vector<std::string>& sourcePaths, const std::string& destination,
               FusionMode mode, AlignmentMode alignment, int& framesUsed, std::string& error) {
    framesUsed = 0;
    if (sourcePaths.size() < 2) {
        error = "Choose at least two source photos";
        return false;
    }
    try {
        const auto outputPath = fs::path(std::u8string_view(reinterpret_cast<const char8_t*>(destination.data()), destination.size()));
        io::DecodedImage first;
        cv::Mat reference, guide, sum;
        for (const std::string& path : sourcePaths) {
            const auto source = fs::path(std::u8string_view(reinterpret_cast<const char8_t*>(path.data()), path.size()));
            std::error_code ec;
            if (fs::equivalent(source, outputPath, ec)) {
                error = "Choose a different path from the source photos";
                return false;
            }

            io::DecodedImage frame;
            std::string decodeError;
            if (!io::decodeImageFile(path, true, frame, decodeError) || frame.width < 2 || frame.height < 2) continue;
            if (reference.empty()) {
                first = std::move(frame);
                reference = cv::Mat(first.height, first.width, CV_32FC4, first.rgbaLinear.data());
                const double scale = std::min(1.0, 550.0 / std::max(first.width, first.height));
                const cv::Size guideSize(std::max(2, static_cast<int>(std::round(first.width * scale))),
                                         std::max(2, static_cast<int>(std::round(first.height * scale))));
                if (alignment != AlignmentMode::None) guide = alignmentPreview(reference, guideSize);
                sum = cv::Mat::zeros(reference.size(), CV_32FC4);
                accumulate(reference, reference, mode, sum);
            } else {
                cv::Mat pixels(frame.height, frame.width, CV_32FC4, frame.rgbaLinear.data());
                auto normalized = centerFit(pixels, reference.size());
                cv::Mat aligned;
                if (!alignFrame(guide, normalized, alignment, aligned)) continue;
                accumulate(reference, aligned, mode, sum);
            }
            ++framesUsed;
        }
        if (framesUsed < 2) {
            error = "Fewer than two usable frames after decoding and alignment";
            return false;
        }
        std::vector<float> result(sum.total() * 4);
        for (int y = 0; y < sum.rows; ++y) {
            const auto* src = sum.ptr<cv::Vec4f>(y);
            const auto* ref = reference.ptr<cv::Vec4f>(y);
            float* dst = result.data() + static_cast<size_t>(y) * sum.cols * 4;
            for (int x = 0; x < sum.cols; ++x, dst += 4) {
                for (int c = 0; c < 3; ++c) dst[c] = src[x][3] > 0.0f ? src[x][c] / src[x][3] : ref[x][c];
                dst[3] = ref[x][3];
            }
        }
        io::ImageExportOptions options;
        options.depth = 16;
        options.keepAlpha = true;
        return io::encodeImageFile(destination, "", sum.cols, sum.rows, result, options, error);
    } catch (const std::exception& exception) {
        error = exception.what();
        return false;
    }
}

} // namespace phos::core

#include "ai/portrait_matte.h"
#include "ai/image_map.h"

#include <opencv2/imgproc.hpp>

#include <algorithm>
#include <array>
#include <cmath>
#include <stdexcept>

namespace phos::ai {

cv::Mat estimateForeground(const cv::Mat& source) {
    const double factor = std::min(1.0, 512.0 / std::max(source.cols, source.rows));
    const int w = std::max(4, static_cast<int>(std::lround(source.cols * factor)));
    const int h = std::max(4, static_cast<int>(std::lround(source.rows * factor)));
    cv::Mat resized, bgr(h, w, CV_8UC3);
    cv::resize(source, resized, cv::Size(w, h), 0, 0, cv::INTER_AREA);
    for (int y = 0; y < h; ++y) {
        const auto* row = resized.ptr<cv::Vec4f>(y);
        auto* color = bgr.ptr<cv::Vec3b>(y);
        for (int x = 0; x < w; ++x)
            for (int c = 0; c < 3; ++c) color[x][2 - c] = cv::saturate_cast<uint8_t>(255 * toSrgb(row[x][c]));
    }
    cv::Mat mask, foreground, background;
    const int mx = std::max(1, w / 10), my = std::max(1, h / 12);
    cv::grabCut(bgr, mask, cv::Rect(mx, my, w - 2 * mx, h - 2 * my),
                background, foreground, 2, cv::GC_INIT_WITH_RECT);
    cv::Mat selected = (mask & 1) != 0;
    cv::Mat matte;
    selected.convertTo(matte, CV_32FC1, 1.0 / 255.0);
    return matte;
}

bool portraitMatte(const std::filesystem::path& model, int width, int height, const float* rgba,
                   int& maskWidth, int& maskHeight, std::vector<float>& output) {
    try {
        cv::Mat source(height, width, CV_32FC4, const_cast<float*>(rgba));
        cv::Mat matte;
        if (std::error_code status; std::filesystem::is_regular_file(model, status)) {
            try {
                matte = predictImageMap(model, source, true, ImageMapKind::Portrait);
            } catch (const std::exception&) {
                try { matte = predictImageMap(model, source, false, ImageMapKind::Portrait); }
                catch (const std::exception&) {}
            }
        }
        if (matte.empty()) matte = estimateForeground(source);
        if (matte.empty()) return false;
        maskWidth = matte.cols;
        maskHeight = matte.rows;
        output.assign(matte.total() * 4, 0.0f);
        for (int y = 0; y < maskHeight; ++y) {
            const auto* row = matte.ptr<float>(y);
            for (int x = 0; x < maskWidth; ++x)
                output[(static_cast<size_t>(y) * maskWidth + x) * 4] = row[x];
        }
        return true;
    } catch (const std::exception&) {
        return false;
    }
}

} // namespace phos::ai

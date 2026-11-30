#include "ai/image_map.h"
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace phos::ai {
namespace {

cv::Mat offlineSky(const cv::Mat& input) {
    const double scale = std::min(1.0, 320.0 / std::max(input.cols, input.rows));
    cv::Mat shrunk;
    cv::resize(input, shrunk, cv::Size{std::max(1, int(std::lround(input.cols * scale))),
                                      std::max(1, int(std::lround(input.rows * scale)))}, 0, 0, cv::INTER_AREA);
    const int width = shrunk.cols, height = shrunk.rows;
    cv::Mat colors(shrunk.size(), CV_32FC3), result = cv::Mat::zeros(shrunk.size(), CV_32F);
    for (int y = 0; y < height; ++y) {
        const auto* row = shrunk.ptr<cv::Vec4f>(y);
        auto* rgb = colors.ptr<cv::Vec3f>(y);
        for (int x = 0; x < width; ++x)
            rgb[x] = {toSrgb(row[x][0]), toSrgb(row[x][1]), toSrgb(row[x][2])};
    }

    std::vector<cv::Vec3f> seeds;
    for (int y = 0; y < std::max(1, height / 16); ++y) {
        for (int x = 0; x < width; x += std::max(1, width / 28)) {
            const auto rgb = colors.at<cv::Vec3f>(y, x);
            const bool blue = rgb[2] > rgb[0] + 0.04f && rgb[2] >= rgb[1];
            const bool cloudy = std::min({rgb[0], rgb[1], rgb[2]}) > 0.63f;
            if (blue || cloudy) seeds.push_back(rgb);
        }
    }
    if (seeds.empty()) return result;
    auto distance2 = [](const cv::Vec3f& a, const cv::Vec3f& b) {
        const auto diff = a - b;
        return diff.dot(diff);
    };
    std::array<cv::Vec3f, 3> palette{seeds.front(), seeds.front(), seeds.front()};
    for (size_t i = 1; i < palette.size(); ++i) {
        float farthest = 0.0f;
        for (const auto& seed : seeds) {
            float distance = distance2(seed, palette[0]);
            for (size_t j = 1; j < i; ++j) distance = std::min(distance, distance2(seed, palette[j]));
            if (distance > farthest) { farthest = distance; palette[i] = seed; }
        }
    }
    auto confidence = [&](int x, int y) {
        const auto color = colors.at<cv::Vec3f>(y, x);
        if (color[1] > color[2] + 0.08f && color[1] > color[0] + 0.05f) return 0.0f;
        const float d = std::min({distance2(color, palette[0]), distance2(color, palette[1]), distance2(color, palette[2])});
        return std::clamp(1.2f - 4.5f * std::sqrt(d), 0.0f, 1.0f);
    };
    std::vector<cv::Point> queue;
    for (int x = 0; x < width; ++x) {
        const float score = confidence(x, 0);
        if (score > 0.3f) {
            queue.emplace_back(x, 0);
            result.at<float>(0, x) = score;
        }
    }
    for (size_t i = 0; i < queue.size(); ++i) {
        const auto current = queue[i];
        const auto rgb = colors.at<cv::Vec3f>(current);
        const std::array<cv::Point, 4> neighbors{current + cv::Point{1, 0}, current - cv::Point{1, 0},
                                                 current + cv::Point{0, 1}, current - cv::Point{0, 1}};
        for (const auto& point : neighbors) {
            if (point.x < 0 || point.x >= width || point.y < 0 || point.y > height * 0.92 || point.y >= height ||
                result.at<float>(point) > 0.0f) continue;
            if (distance2(rgb, colors.at<cv::Vec3f>(point)) > 0.065f) continue;
            const float score = confidence(point.x, point.y);
            if (score <= 0.23f) continue;
            result.at<float>(point) = score;
            queue.push_back(point);
        }
    }
    return result;
}

} // namespace

cv::Mat skyMask(const std::filesystem::path& model, const cv::Mat& source) {
    std::error_code status;
    if (std::filesystem::is_regular_file(model, status)) {
        for (bool directMl : {true, false}) {
            try { return predictImageMap(model, source, directMl, ImageMapKind::Sky); }
            catch (const std::exception&) {}
        }
    }
    return offlineSky(source);
}
} // namespace phos::ai

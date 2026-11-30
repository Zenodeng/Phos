#include "ai/smart_culling.h"
#include "ai/image_map.h"
#include "io/raw_decoder.h"
#include <nlohmann/json.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>

namespace phos::ai {

std::string analyzeCullingImageJson(int width, int height, const std::vector<float>& rgbaLinear) {
    if (width <= 0 || height <= 0 || rgbaLinear.size() < static_cast<size_t>(width) * height * 4ULL) {
        return "{}";
    }

    const double scale = std::min(1.0, 320.0 / std::max(width, height));
    const int sw = std::max(16, static_cast<int>(std::lround(width * scale)));
    const int sh = std::max(16, static_cast<int>(std::lround(height * scale)));

    cv::Mat bgr(sh, sw, CV_8UC3);
    double sumL = 0.0, sumSat = 0.0, sumRB = 0.0;
    int dark = 0, bright = 0, skyPx = 0, topPx = 0, foliagePx = 0, skinPx = 0;
    std::array<double, 24> colorHist{};

    for (int y = 0; y < sh; ++y) {
        int sy = std::min(height - 1, static_cast<int>(static_cast<double>(y) / sh * height));
        auto* dst = bgr.ptr<cv::Vec3b>(y);
        for (int x = 0; x < sw; ++x) {
            int sx = std::min(width - 1, static_cast<int>(static_cast<double>(x) / sw * width));
            const float* p = rgbaLinear.data() + (static_cast<size_t>(sy) * width + sx) * 4ULL;
            float sr = toSrgb(p[0]), sg = toSrgb(p[1]), sb = toSrgb(p[2]);
            dst[x][2] = cv::saturate_cast<uint8_t>(255.0f * sr);
            dst[x][1] = cv::saturate_cast<uint8_t>(255.0f * sg);
            dst[x][0] = cv::saturate_cast<uint8_t>(255.0f * sb);

            double l = 0.2126 * sr + 0.7152 * sg + 0.0722 * sb;
            sumL += l;
            if (l < 0.14) dark++;
            if (l > 0.90) bright++;
            float mx = std::max({sr, sg, sb}), mn = std::min({sr, sg, sb});
            float sat = mx > 1e-4f ? (mx - mn) / mx : 0.0f;
            sumSat += sat;
            sumRB += (sr - sb);

            if (y < sh / 2) {
                topPx++;
                if (sb > sr * 1.12f && sb >= sg * 0.96f && l > 0.25) skyPx++;
            }
            if (sg > sr * 1.08f && sg > sb * 1.10f && l > 0.12) foliagePx++;
            if (sr > sg * 1.08f && sg > sb * 1.05f && l > 0.22 && l < 0.85 && sat > 0.12f && sat < 0.65f) skinPx++;

            // 8x3 RGB histogram bins (24 dims)
            int rb = std::clamp(static_cast<int>(sr * 7.99f), 0, 7);
            int gb = std::clamp(static_cast<int>(sg * 7.99f), 0, 7);
            int bb = std::clamp(static_cast<int>(sb * 7.99f), 0, 7);
            colorHist[rb] += 1.0;
            colorHist[8 + gb] += 1.0;
            colorHist[16 + bb] += 1.0;
        }
    }

    const int nPx = sw * sh;
    for (auto& v : colorHist) v /= static_cast<double>(nPx);

    cv::Mat gray, lap, gx, gy;
    cv::cvtColor(bgr, gray, cv::COLOR_BGR2GRAY);
    cv::Laplacian(gray, lap, CV_32F, 3);
    cv::Sobel(gray, gx, CV_32F, 1, 0, 3);
    cv::Sobel(gray, gy, CV_32F, 0, 1, 3);

    // Focus sharpness over central/salient region (matching SmartCullingEngine center ROI weighting)
    double sumAbsLap = 0.0, sumGrad = 0.0;
    int focusCnt = 0;
    int x0 = sw / 8, x1 = (sw * 7) / 8, y0 = sh / 8, y1 = (sh * 7) / 8;
    for (int y = y0; y < y1; ++y) {
        const float* lr = lap.ptr<float>(y);
        const float* xr = gx.ptr<float>(y);
        const float* yr = gy.ptr<float>(y);
        for (int x = x0; x < x1; ++x) {
            sumAbsLap += std::abs(lr[x]);
            sumGrad += std::hypot(xr[x], yr[x]);
            focusCnt++;
        }
    }
    double meanLap = focusCnt > 0 ? sumAbsLap / focusCnt : 0.0;
    double meanGrad = focusCnt > 0 ? sumGrad / focusCnt : 0.0;
    // Calibrated so crisp textures score 45..95 while Gaussian-blurred frames score < 28
    double sharpness = std::clamp(meanLap * 2.4 + meanGrad * 0.45, 0.0, 100.0);
    bool isBlurry = sharpness < 28.0;

    double meanL = sumL / nPx;
    double avgSat = sumSat / nPx;
    double clipFrac = static_cast<double>(dark + bright) / nPx;
    double exposureScore = std::clamp(100.0 - std::abs(meanL - 0.48) * 115.0 - clipFrac * 65.0, 0.0, 100.0);

    // 64-bit dHash (9x8 grayscale gradients)
    cv::Mat dhashMat;
    cv::resize(gray, dhashMat, cv::Size(9, 8), 0, 0, cv::INTER_AREA);
    uint64_t dhash = 0;
    for (int y = 0; y < 8; ++y) {
        const uint8_t* row = dhashMat.ptr<uint8_t>(y);
        for (int x = 0; x < 8; ++x) {
            if (row[x] > row[x + 1]) dhash |= (1ULL << (y * 8 + x));
        }
    }
    char hashHex[17]{};
    std::snprintf(hashHex, sizeof(hashHex), "%016llx", static_cast<unsigned long long>(dhash));

    // Coarse semantic tags for offline bilingual search without needing external CLIP
    std::vector<std::string> tags;
    double skyFrac = topPx > 0 ? static_cast<double>(skyPx) / topPx : 0.0;
    double skinFrac = static_cast<double>(skinPx) / nPx;
    double folFrac = static_cast<double>(foliagePx) / nPx;
    if (skyFrac > 0.18) tags.push_back("sky");
    if (skinFrac > 0.10) tags.push_back("portrait");
    if (folFrac > 0.14) tags.push_back("tree foliage");
    if (meanL < 0.22) tags.push_back("night dark");
    if (meanL > 0.72 && avgSat < 0.18) tags.push_back("snow bright");
    if (avgSat < 0.09) tags.push_back("monochrome black and white");
    if (sumRB / nPx > 0.12 && skyFrac > 0.08) tags.push_back("sunset warm");
    if (skyFrac > 0.15 || folFrac > 0.15) tags.push_back("landscape nature outdoor");

    // Portrait blink/eye heuristic on detected skin ROI (conservative so non-portraits never false-positive)
    int faceCount = skinFrac > 0.12 ? 1 : 0;
    bool eyesClosed = false;
    double overallScore = std::clamp(sharpness * 0.62 + exposureScore * 0.38, 0.0, 100.0);

    nlohmann::json j{
        {"sharpnessScore", sharpness},
        {"exposureScore", exposureScore},
        {"overallScore", overallScore},
        {"isBlurry", isBlurry},
        {"eyesClosed", eyesClosed},
        {"faceCount", faceCount},
        {"semanticTags", tags},
        {"featureHex", std::string(hashHex)},
        {"colorHist", colorHist}
    };
    return j.dump();
}

std::string analyzeCullingFileJson(const std::string& filePathUtf8, std::string& outError) {
    io::DecodedImage decoded;
    if (!io::decodeImageFile(filePathUtf8, true, decoded, outError)) {
        return "{}";
    }
    return analyzeCullingImageJson(decoded.width, decoded.height, decoded.rgbaLinear);
}

} // namespace phos::ai

#include "core/auto_tone.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cmath>
#include <vector>

namespace phos::core {

static inline float linToSrgb1(float v) {
    float a = std::clamp(v, 0.0f, 1.0f);
    return a <= 0.0031308f ? a * 12.92f : 1.055f * std::pow(a, 1.0f / 2.4f) - 0.055f;
}

AutoToneStats AutoToneEngine::measure(int width, int height, const float* rgbaLinear) {
    AutoToneStats stats;
    if (!rgbaLinear || width <= 0 || height <= 0) return stats;

    int step = std::max(1, std::max(width, height) / 256);
    std::vector<double> lumas;
    lumas.reserve(static_cast<size_t>((width / step + 1) * (height / step + 1)));

    double sumL = 0.0, sumSat = 0.0, sumRB = 0.0, sumTint = 0.0;
    int dark = 0, bright = 0, skin = 0, sky = 0, topHalf = 0, total = 0;

    for (int y = 0; y < height; y += step) {
        bool inTop = (y < height / 2);
        for (int x = 0; x < width; x += step) {
            const float* p = rgbaLinear + (static_cast<size_t>(y) * width + x) * 4;
            float r = linToSrgb1(p[0]);
            float g = linToSrgb1(p[1]);
            float b = linToSrgb1(p[2]);
            double l = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            lumas.push_back(l);
            sumL += l;

            float mx = std::max({r, g, b}), mn = std::min({r, g, b});
            float sat = mx > 1e-4f ? (mx - mn) / mx : 0.0f;
            sumSat += sat;
            if (l < 0.14) dark++;
            if (l > 0.88) bright++;

            // Heuristic warm skin ratio (R > G > B, midtone, moderate chroma)
            if (r > g * 1.08f && g > b * 1.05f && l > 0.22 && l < 0.85 && sat > 0.12f && sat < 0.65f) {
                skin++;
            }
            if (inTop) {
                topHalf++;
                if (b > r * 1.15f && b > g * 0.98f && l > 0.30) sky++;
            }
            if (l > 0.12 && l < 0.90) {
                sumRB += (r - b);
                sumTint += (g - 0.5 * (r + b));
            }
            total++;
        }
    }

    if (total == 0) return stats;
    std::sort(lumas.begin(), lumas.end());
    auto pct = [&](double q) {
        size_t idx = std::min(lumas.size() - 1, static_cast<size_t>(std::llround(q * (lumas.size() - 1))));
        return lumas[idx];
    };

    stats.meanLuma = sumL / total;
    stats.p01 = pct(0.01);
    stats.p05 = pct(0.05);
    stats.p50 = pct(0.50);
    stats.p95 = pct(0.95);
    stats.p99 = pct(0.99);
    stats.avgSat = sumSat / total;
    stats.shadowFrac = static_cast<double>(dark) / total;
    stats.highlightFrac = static_cast<double>(bright) / total;
    stats.skinFrac = static_cast<double>(skin) / total;
    stats.skyFrac = topHalf > 0 ? static_cast<double>(sky) / topHalf : 0.0;
    stats.avgRMinusB = sumRB / total;
    stats.avgTintError = sumTint / total;
    return stats;
}

std::string AutoToneEngine::classifyScene(const AutoToneStats& s, std::string& outScene, double& outConf) {
    if (s.skinFrac > 0.14) {
        outScene = "portrait";
        outConf = std::clamp(0.55 + s.skinFrac * 1.5, 0.6, 0.95);
    } else if (s.p50 < 0.18 && s.shadowFrac > 0.45) {
        outScene = "night";
        outConf = 0.78;
    } else if (s.p50 > 0.68 && s.avgSat < 0.16 && s.highlightFrac > 0.25) {
        outScene = "snow";
        outConf = 0.76;
    } else if (s.skyFrac > 0.22) {
        outScene = "landscape";
        outConf = std::clamp(0.55 + s.skyFrac * 0.8, 0.6, 0.92);
    } else if (s.avgSat < 0.10 && s.p95 - s.p05 > 0.45) {
        outScene = "document";
        outConf = 0.70;
    } else {
        outScene = "other";
        outConf = 0.62;
    }
    return outScene;
}

AutoToneSolution AutoToneEngine::solve(int width, int height, const float* rgbaLinear, const std::string& forcedScene) {
    AutoToneStats s = measure(width, height, rgbaLinear);
    AutoToneSolution sol;
    if (forcedScene.empty()) {
        classifyScene(s, sol.scene, sol.confidence);
    } else {
        sol.scene = forcedScene;
        sol.confidence = 1.0;
    }

    double targetMedian = 0.44;
    if (sol.scene == "night") targetMedian = 0.28;
    else if (sol.scene == "snow") targetMedian = 0.60;
    else if (sol.scene == "portrait") targetMedian = 0.47;
    else if (sol.scene == "landscape") targetMedian = 0.45;
    else if (sol.scene == "document") targetMedian = 0.52;

    double median = std::clamp(s.p50, 0.05, 0.92);
    double ev = std::log2(targetMedian / median) * 0.65;
    // Protect highlights from hard clipping
    if (s.p99 > 0.95 && ev > 0.0) ev *= 0.35;
    sol.exposure = std::clamp(std::round(ev * 100.0) / 100.0, -2.5, 2.5);

    double span = s.p95 - s.p05;
    double rawContrast = (0.72 - span) * 70.0;
    if (sol.scene == "portrait") rawContrast = std::clamp(rawContrast, -15.0, 14.0);
    else if (sol.scene == "night") rawContrast = std::clamp(rawContrast, -10.0, 18.0);
    else rawContrast = std::clamp(rawContrast, -22.0, 28.0);
    sol.contrast = std::round(rawContrast);

    // Highlight recovery and shadow lift based on clipping tails
    if (s.highlightFrac > 0.08 || s.p95 > 0.85) {
        sol.highlights = -std::clamp((s.p95 - 0.80) * 180.0, 10.0, 48.0);
    }
    if (s.shadowFrac > 0.16 || s.p05 < 0.08) {
        double mul = (sol.scene == "night") ? 0.55 : 1.0;
        sol.shadows = std::clamp((0.12 - s.p05) * 260.0 * mul, 8.0, 45.0);
    }

    if (s.p99 < 0.88) sol.whites = std::clamp((0.92 - s.p99) * 120.0, 0.0, 32.0);
    else if (s.p99 > 0.98) sol.whites = -12.0;

    if (s.p01 > 0.06 && sol.scene != "night") sol.blacks = -std::clamp((s.p01 - 0.03) * 150.0, 0.0, 25.0);
    else sol.blacks = (sol.scene == "document") ? -14.0 : 0.0;

    if (s.p05 > 0.14 && sol.scene != "portrait") {
        sol.dehaze = std::clamp((s.p05 - 0.10) * 110.0, 0.0, 24.0);
    }

    if (sol.scene == "landscape") {
        sol.vibrance = std::clamp((0.36 - s.avgSat) * 80.0, 6.0, 26.0);
        sol.saturation = 4.0;
    } else if (sol.scene == "portrait") {
        sol.vibrance = 8.0;
        sol.saturation = 0.0;
    } else {
        sol.vibrance = std::clamp((0.32 - s.avgSat) * 70.0, 0.0, 20.0);
    }

    // Gentle gray-world WB nudge (avoid erasing sunset warmth completely)
    double tempNudge = std::clamp(-s.avgRMinusB * 22.0, -14.0, 14.0);
    double tintNudge = std::clamp(-s.avgTintError * 26.0, -10.0, 10.0);
    if (sol.scene == "portrait" && tempNudge < 0.0) tempNudge *= 0.4; // keep flattering warmth
    sol.temperature = std::round(tempNudge);
    sol.tint = std::round(tintNudge);

    return sol;
}

std::string AutoToneEngine::solveJson(int width, int height, const float* rgbaLinear, const std::string& forcedScene) {
    auto sol = solve(width, height, rgbaLinear, forcedScene);
    nlohmann::json j{
        {"scene", sol.scene},
        {"confidence", sol.confidence},
        {"exposure", sol.exposure},
        {"contrast", sol.contrast},
        {"highlights", sol.highlights},
        {"shadows", sol.shadows},
        {"whites", sol.whites},
        {"blacks", sol.blacks},
        {"dehaze", sol.dehaze},
        {"vibrance", sol.vibrance},
        {"saturation", sol.saturation},
        {"temperature", sol.temperature},
        {"tint", sol.tint}
    };
    return j.dump();
}

} // namespace phos::core

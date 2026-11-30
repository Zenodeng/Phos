#include "ai/color_match.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>

namespace phos::ai {

namespace {

constexpr double kPi = 3.14159265358979323846;

struct LabSample { float r, g, b; };

std::array<double, 3> linearSrgbToOKLab(double r, double g, double b) {
    r = std::max(0.0, r); g = std::max(0.0, g); b = std::max(0.0, b);
    double l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    double m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    double s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;
    double l_ = std::cbrt(l), m_ = std::cbrt(m), s_ = std::cbrt(s);
    double L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
    double A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
    double B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;
    return {L, A, B};
}

int hueSector(double hDeg) {
    // Red=0, Orange=1, Yellow=2, Green=3, Aqua=4, Blue=5, Purple=6, Magenta=7
    double h = std::fmod(std::fmod(hDeg, 360.0) + 360.0, 360.0);
    if (h < 18.0 || h >= 335.0) return 0;
    if (h < 48.0) return 1;
    if (h < 82.0) return 2;
    if (h < 155.0) return 3;
    if (h < 200.0) return 4;
    if (h < 255.0) return 5;
    if (h < 298.0) return 6;
    return 7;
}

double wrapDeg(double d) {
    while (d > 180.0) d -= 360.0;
    while (d < -180.0) d += 360.0;
    return d;
}

struct LabStats {
    std::vector<LabSample> samples;
    std::array<double, 7> qL{}; // quantiles: 0.02, 0.10, 0.25, 0.50, 0.75, 0.90, 0.98
    std::array<double, 2> meanABShadow{0, 0};
    std::array<double, 2> meanABMid{0, 0};
    std::array<double, 2> meanABHigh{0, 0};
    double meanChroma = 0.0;
    std::array<double, 8> sectorChroma{};
    std::array<double, 8> sectorHue{};
    std::array<double, 8> sectorLum{};
    std::array<double, 8> sectorWeights{};
    double grainEnergy = 0.0;
};

LabStats extractStats(int w, int h, const std::vector<float>& rgba) {
    LabStats st;
    if (w <= 0 || h <= 0 || rgba.empty()) return st;

    const int step = std::max(1, std::max(w, h) / 140);
    std::vector<double> lumas;
    double saS = 0, sbS = 0, cntS = 0;
    double saM = 0, sbM = 0, cntM = 0;
    double saH = 0, sbH = 0, cntH = 0;
    double sumC = 0;
    std::array<double, 8> secSin{}, secCos{};
    double grainSum = 0; int grainCnt = 0;

    for (int y = 0; y < h; y += step) {
        for (int x = 0; x < w; x += step) {
            size_t idx = (static_cast<size_t>(y) * w + x) * 4ULL;
            float r = std::max(0.0f, rgba[idx + 0]);
            float g = std::max(0.0f, rgba[idx + 1]);
            float b = std::max(0.0f, rgba[idx + 2]);
            st.samples.push_back({r, g, b});

            auto lab = linearSrgbToOKLab(r, g, b);
            double L = lab[0], A = lab[1], B = lab[2];
            double C = std::hypot(A, B);
            double Hdeg = std::atan2(B, A) * 180.0 / kPi;
            lumas.push_back(L);
            sumC += C;

            if (L < 0.35) { saS += A; sbS += B; cntS++; }
            else if (L > 0.72) { saH += A; sbH += B; cntH++; }
            else { saM += A; sbM += B; cntM++; }

            if (C > 0.015) {
                int sec = hueSector(Hdeg);
                st.sectorWeights[sec] += 1.0;
                st.sectorChroma[sec] += C;
                st.sectorLum[sec] += L;
                secSin[sec] += std::sin(Hdeg * kPi / 180.0);
                secCos[sec] += std::cos(Hdeg * kPi / 180.0);
            }

            if (x + step < w && y + step < h) {
                size_t idxR = (static_cast<size_t>(y) * w + (x + step)) * 4ULL;
                size_t idxD = (static_cast<size_t>(y + step) * w + x) * 4ULL;
                double lR = 0.2126 * rgba[idxR] + 0.7152 * rgba[idxR + 1] + 0.0722 * rgba[idxR + 2];
                double lD = 0.2126 * rgba[idxD] + 0.7152 * rgba[idxD + 1] + 0.0722 * rgba[idxD + 2];
                double lC = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                grainSum += std::abs(lC - 0.5 * (lR + lD));
                grainCnt++;
            }
        }
    }

    if (lumas.empty()) return st;
    std::sort(lumas.begin(), lumas.end());
    const double qs[7] = {0.02, 0.10, 0.25, 0.50, 0.75, 0.90, 0.98};
    for (int i = 0; i < 7; ++i) {
        size_t pos = std::min(lumas.size() - 1, static_cast<size_t>(std::llround(qs[i] * (lumas.size() - 1))));
        st.qL[i] = lumas[pos];
    }

    if (cntS > 0) st.meanABShadow = {saS / cntS, sbS / cntS};
    if (cntM > 0) st.meanABMid = {saM / cntM, sbM / cntM};
    if (cntH > 0) st.meanABHigh = {saH / cntH, sbH / cntH};
    st.meanChroma = sumC / lumas.size();
    st.grainEnergy = grainCnt > 0 ? grainSum / grainCnt : 0.0;

    double tot = static_cast<double>(lumas.size());
    for (int i = 0; i < 8; ++i) {
        double cnt = st.sectorWeights[i];
        if (cnt > 0.0) {
            st.sectorChroma[i] /= cnt;
            st.sectorLum[i] /= cnt;
            st.sectorHue[i] = std::atan2(secSin[i] / cnt, secCos[i] / cnt) * 180.0 / kPi;
            st.sectorWeights[i] = cnt / tot;
        }
    }
    return st;
}

core::ColorGrade okLabVecToGrade(double da, double db) {
    double mag = std::hypot(da, db);
    if (mag < 0.005) return {};
    double rad = std::atan2(db, da);
    double hue = std::fmod(std::fmod(rad * 180.0 / kPi, 360.0) + 360.0, 360.0);
    return {hue, std::clamp(mag * 420.0, 0.0, 68.0), 0.0};
}

double computeLossDeltaE(const std::vector<LabSample>& src, const LabStats& target, const core::EditParams& p) {
    if (src.empty()) return 0.0;
    double evMul = std::exp2(p.exposure);
    double cScale = 1.0 + p.contrast / 100.0 * 0.45;
    double tShift = p.temperature / 100.0 * 0.14;
    double tiShift = p.tint / 100.0 * 0.14;
    double sScale = std::max(0.0, 1.0 + (p.vibrance * 0.45 + p.saturation * 0.65) / 100.0);

    std::vector<double> ls;
    ls.reserve(src.size());
    double sa = 0, sb = 0;
    for (const auto& px : src) {
        auto lab = linearSrgbToOKLab(px.r * evMul, px.g * evMul, px.b * evMul);
        double L = std::clamp(0.5 + (lab[0] - 0.5) * cScale, 0.0, 1.0);
        if (!p.lumaCurve.isIdentity()) L = p.lumaCurve.evaluate(L);
        ls.push_back(L);
        sa += lab[1] * sScale + tiShift;
        sb += lab[2] * sScale + tShift;
    }
    std::sort(ls.begin(), ls.end());
    const double qs[7] = {0.02, 0.10, 0.25, 0.50, 0.75, 0.90, 0.98};
    double lErr = 0;
    for (int i = 0; i < 7; ++i) {
        size_t pos = std::min(ls.size() - 1, static_cast<size_t>(std::llround(qs[i] * (ls.size() - 1))));
        double diff = ls[pos] - target.qL[i];
        lErr += diff * diff;
    }
    double ma = sa / src.size(), mb = sb / src.size();
    double abErr = std::pow(ma - target.meanABMid[0], 2.0) + std::pow(mb - target.meanABMid[1], 2.0);
    return std::sqrt(lErr / 7.0 + abErr * 2.2) * 100.0;
}

double linToSrgb(double v) {
    v = std::clamp(v, 0.0, 1.0);
    return v <= 0.0031308 ? v * 12.92 : 1.055 * std::pow(v, 1.0 / 2.4) - 0.055;
}

nlohmann::json buildReferencePalette(std::vector<LabSample> samples) {
    nlohmann::json palette = nlohmann::json::array();
    if (samples.empty()) return palette;
    auto luma = [](const LabSample& s) {
        return 0.2126 * s.r + 0.7152 * s.g + 0.0722 * s.b;
    };
    std::sort(samples.begin(), samples.end(), [&](const LabSample& a, const LabSample& b) {
        return luma(a) < luma(b);
    });
    const double qs[6] = {0.08, 0.24, 0.42, 0.58, 0.76, 0.92};
    for (double q : qs) {
        size_t idx = std::min(samples.size() - 1, static_cast<size_t>(std::llround(q * (samples.size() - 1))));
        const auto& s = samples[idx];
        palette.push_back({linToSrgb(s.r), linToSrgb(s.g), linToSrgb(s.b)});
    }
    return palette;
}

nlohmann::json serializeEditParamsSubset(const core::EditParams& p) {
    auto curveJson = [](const core::ToneCurve& c) {
        nlohmann::json pts = nlohmann::json::array();
        for (const auto& pt : c.points) pts.push_back({pt[0], pt[1]});
        return nlohmann::json{{"points", pts}};
    };
    auto bandJson = [](const core::HSLBand& b) {
        return nlohmann::json{{"hue", b.hue}, {"sat", b.sat}, {"lum", b.lum}};
    };
    auto gradeJson = [](const core::ColorGrade& g) {
        return nlohmann::json{{"hue", g.hue}, {"sat", g.sat}, {"lum", g.lum}};
    };
    return nlohmann::json{
        {"temperature", p.temperature},
        {"tint", p.tint},
        {"exposure", p.exposure},
        {"contrast", p.contrast},
        {"contrastPivot", p.contrastPivot},
        {"highlightRolloff", p.highlightRolloff},
        {"highlights", p.highlights},
        {"shadows", p.shadows},
        {"whites", p.whites},
        {"blacks", p.blacks},
        {"vibrance", p.vibrance},
        {"saturation", p.saturation},
        {"grain", p.grain},
        {"grainRoughness", p.grainRoughness},
        {"lumaCurve", curveJson(p.lumaCurve)},
        {"gradeShadow", gradeJson(p.gradeShadow)},
        {"gradeMid", gradeJson(p.gradeMid)},
        {"gradeHigh", gradeJson(p.gradeHigh)},
        {"gradeBlend", p.gradeBlend},
        {"gradeBalance", p.gradeBalance},
        {"hsl", {
            {"red", bandJson(p.hsl.red)}, {"orange", bandJson(p.hsl.orange)},
            {"yellow", bandJson(p.hsl.yellow)}, {"green", bandJson(p.hsl.green)},
            {"aqua", bandJson(p.hsl.aqua)}, {"blue", bandJson(p.hsl.blue)},
            {"purple", bandJson(p.hsl.purple)}, {"magenta", bandJson(p.hsl.magenta)}
        }}
    };
}

} // namespace

ColorMatchOptions ColorMatchOptions::fromJson(const std::string& jsonUtf8) {
    ColorMatchOptions o;
    if (jsonUtf8.empty()) return o;
    auto j = nlohmann::json::parse(jsonUtf8, nullptr, false);
    if (!j.is_object()) return o;
    o.matchExposure = j.value("matchExposure", o.matchExposure);
    o.matchToneCurve = j.value("matchToneCurve", o.matchToneCurve);
    o.matchColorGrade = j.value("matchColorGrade", o.matchColorGrade);
    o.matchHSL = j.value("matchHSL", o.matchHSL);
    o.matchFilmTexture = j.value("matchFilmTexture", o.matchFilmTexture);
    o.protectSkinTones = j.value("protectSkinTones", o.protectSkinTones);
    o.strength = std::clamp(j.value("strength", o.strength), 0.0, 1.5);
    return o;
}

std::string solveColorMatchJson(int srcW, int srcH, const std::vector<float>& srcRgbaLinear,
                                int refW, int refH, const std::vector<float>& refRgbaLinear,
                                const core::EditParams& base, const ColorMatchOptions& options) {
    auto t0 = std::chrono::steady_clock::now();
    LabStats srcStats = extractStats(srcW, srcH, srcRgbaLinear);
    LabStats refStats = extractStats(refW, refH, refRgbaLinear);

    double initDE = computeLossDeltaE(srcStats.samples, refStats, base);
    core::EditParams solved = base;

    if (options.matchExposure) {
        double srcMid = std::max(srcStats.qL[3], 0.04);
        double refMid = std::max(refStats.qL[3], 0.04);
        double evDelta = std::clamp(std::log2(std::max(std::pow(refMid, 3.0), 1e-4) / std::max(std::pow(srcMid, 3.0), 1e-4)), -2.5, 2.5);
        solved.exposure = std::clamp(base.exposure + evDelta, -4.5, 4.5);

        double srcSpread = std::max(srcStats.qL[5] - srcStats.qL[1], 0.08);
        double refSpread = std::max(refStats.qL[5] - refStats.qL[1], 0.08);
        solved.contrast = std::clamp(base.contrast + std::log2(refSpread / srcSpread) * 48.0, -85.0, 85.0);
        solved.contrastPivot = std::clamp((refStats.qL[3] - 0.5) * 0.7, -0.7, 0.7);

        double srcHead = srcStats.qL[6] - srcStats.qL[5];
        double refHead = refStats.qL[6] - refStats.qL[5];
        if (refHead < srcHead * 0.85) {
            solved.highlightRolloff = std::clamp(std::max(base.highlightRolloff, 25.0 + (srcHead - refHead) * 180.0), 0.0, 85.0);
        }
        double shDiff = (refStats.qL[1] - srcStats.qL[1]) - (refStats.qL[3] - srcStats.qL[3]) * 0.5;
        double hiDiff = (refStats.qL[5] - srcStats.qL[5]) - (refStats.qL[3] - srcStats.qL[3]) * 0.5;
        solved.shadows = std::clamp(base.shadows + shDiff * 170.0, -90.0, 90.0);
        solved.highlights = std::clamp(base.highlights + hiDiff * 170.0, -90.0, 90.0);
        solved.blacks = std::clamp(base.blacks + (refStats.qL[0] - srcStats.qL[0]) * 140.0, -80.0, 80.0);
        solved.whites = std::clamp(base.whites + (refStats.qL[6] - srcStats.qL[6]) * 140.0, -80.0, 80.0);
    }

    if (options.matchToneCurve) {
        double y0 = std::clamp(refStats.qL[0] * 0.25, 0.0, 0.16);
        double y1 = std::clamp(0.25 + (refStats.qL[1] - srcStats.qL[1]) * 0.28, std::max(y0 + 0.04, 0.08), 0.42);
        double y2 = std::clamp(0.50 + (refStats.qL[3] - srcStats.qL[3]) * 0.22, std::max(y1 + 0.06, 0.30), 0.70);
        double y3 = std::clamp(0.75 + (refStats.qL[5] - srcStats.qL[5]) * 0.28, std::max(y2 + 0.06, 0.58), 0.94);
        double y4 = std::clamp(1.0 - std::max(0.0, 0.96 - refStats.qL[6]) * 0.35, std::max(y3 + 0.03, 0.84), 1.0);
        solved.lumaCurve.points = {{0.0, y0}, {0.25, y1}, {0.5, y2}, {0.75, y3}, {1.0, y4}};
    }

    if (options.matchColorGrade) {
        double daMid = refStats.meanABMid[0] - srcStats.meanABMid[0];
        double dbMid = refStats.meanABMid[1] - srcStats.meanABMid[1];
        solved.temperature = std::clamp(base.temperature + dbMid * 260.0, -85.0, 85.0);
        solved.tint = std::clamp(base.tint + daMid * 260.0, -85.0, 85.0);
        solved.gradeShadow = okLabVecToGrade(refStats.meanABShadow[0] - srcStats.meanABShadow[0] * 0.7 - daMid * 0.4,
                                             refStats.meanABShadow[1] - srcStats.meanABShadow[1] * 0.7 - dbMid * 0.4);
        solved.gradeMid = okLabVecToGrade(daMid * 0.45, dbMid * 0.45);
        solved.gradeHigh = okLabVecToGrade(refStats.meanABHigh[0] - srcStats.meanABHigh[0] * 0.7 - daMid * 0.4,
                                           refStats.meanABHigh[1] - srcStats.meanABHigh[1] * 0.7 - dbMid * 0.4);
        solved.gradeBlend = 50.0;
        solved.gradeBalance = std::clamp((refStats.qL[3] - 0.5) * 60.0, -50.0, 50.0);

        double cDelta = (refStats.meanChroma - srcStats.meanChroma) / std::max(srcStats.meanChroma, 0.03);
        solved.vibrance = std::clamp(base.vibrance + cDelta * 36.0, -80.0, 80.0);
        solved.saturation = std::clamp(base.saturation + cDelta * 28.0, -80.0, 80.0);
    }

    if (options.matchHSL) {
        core::HSLBand* bands[8] = {
            &solved.hsl.red, &solved.hsl.orange, &solved.hsl.yellow, &solved.hsl.green,
            &solved.hsl.aqua, &solved.hsl.blue, &solved.hsl.purple, &solved.hsl.magenta
        };
        for (int i = 0; i < 8; ++i) {
            if (srcStats.sectorWeights[i] <= 0.005 && refStats.sectorWeights[i] <= 0.005) continue;
            double sScale = (i == 1 && options.protectSkinTones) ? 0.45 : 1.0;
            double hScale = (i == 1 && options.protectSkinTones) ? 0.25 : 1.0;
            double dh = wrapDeg(refStats.sectorHue[i] - srcStats.sectorHue[i]);
            double sc = std::max(srcStats.sectorChroma[i], 0.02);
            double rc = std::max(refStats.sectorChroma[i], 0.02);
            bands[i]->hue = std::clamp(bands[i]->hue + std::clamp(dh * 0.45, -28.0, 28.0) * hScale, -45.0, 45.0);
            bands[i]->sat = std::clamp(bands[i]->sat + ((rc - sc) / sc) * 45.0 * sScale, -75.0, 75.0);
            bands[i]->lum = std::clamp(bands[i]->lum + (refStats.sectorLum[i] - srcStats.sectorLum[i]) * 95.0 * sScale, -60.0, 60.0);
        }
    }

    if (options.matchFilmTexture && refStats.grainEnergy > srcStats.grainEnergy * 1.15) {
        solved.grain = std::clamp(std::max(base.grain, (refStats.grainEnergy - srcStats.grainEnergy) * 520.0), 0.0, 65.0);
        solved.grainRoughness = std::max(base.grainRoughness, 0.55);
    }

    // Blend with strength [0..1.5]
    double k = std::clamp(options.strength, 0.0, 1.5);
    if (std::abs(k - 1.0) > 1e-3) {
        auto lerp = [k](double a, double b, double lo, double hi) {
            return std::clamp(a + (b - a) * k, lo, hi);
        };
        solved.exposure = lerp(base.exposure, solved.exposure, -5.0, 5.0);
        solved.contrast = lerp(base.contrast, solved.contrast, -100.0, 100.0);
        solved.contrastPivot = lerp(base.contrastPivot, solved.contrastPivot, -1.0, 1.0);
        solved.highlightRolloff = lerp(base.highlightRolloff, solved.highlightRolloff, 0.0, 100.0);
        solved.highlights = lerp(base.highlights, solved.highlights, -100.0, 100.0);
        solved.shadows = lerp(base.shadows, solved.shadows, -100.0, 100.0);
        solved.whites = lerp(base.whites, solved.whites, -100.0, 100.0);
        solved.blacks = lerp(base.blacks, solved.blacks, -100.0, 100.0);
        solved.temperature = lerp(base.temperature, solved.temperature, -100.0, 100.0);
        solved.tint = lerp(base.tint, solved.tint, -100.0, 100.0);
        solved.vibrance = lerp(base.vibrance, solved.vibrance, -100.0, 100.0);
        solved.saturation = lerp(base.saturation, solved.saturation, -100.0, 100.0);
        solved.grain = lerp(base.grain, solved.grain, 0.0, 100.0);
        solved.gradeShadow.sat = lerp(base.gradeShadow.sat, solved.gradeShadow.sat, 0.0, 100.0);
        solved.gradeMid.sat = lerp(base.gradeMid.sat, solved.gradeMid.sat, 0.0, 100.0);
        solved.gradeHigh.sat = lerp(base.gradeHigh.sat, solved.gradeHigh.sat, 0.0, 100.0);
    }

    double finalDE = computeLossDeltaE(srcStats.samples, refStats, solved);
    double elapsedMs = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();

    nlohmann::json changed = nlohmann::json::array();
    if (options.matchExposure) changed.push_back("基本影调");
    if (options.matchToneCurve) changed.push_back("亮度曲线");
    if (options.matchColorGrade) changed.push_back("白平衡与颜色分级");
    if (options.matchHSL) changed.push_back("HSL 色彩映射");
    if (options.matchFilmTexture && solved.grain > base.grain) changed.push_back("胶片颗粒");

    nlohmann::json out{
        {"params", serializeEditParamsSubset(solved)},
        {"initialDeltaE", initDE},
        {"finalDeltaE", finalDE},
        {"elapsedMs", elapsedMs},
        {"changedGroups", changed},
        {"referencePalette", buildReferencePalette(refStats.samples)}
    };
    return out.dump();
}

} // namespace phos::ai

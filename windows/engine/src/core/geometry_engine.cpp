#include "core/geometry_engine.h"
#include "core/guided_upright.h"
#include <opencv2/imgproc.hpp>
#if __has_include(<opencv2/geometry.hpp>)
#include <opencv2/geometry.hpp>
#endif
#include <algorithm>
#include <cmath>
#include <numeric>
#include <optional>

namespace phos::core {

static constexpr double kPi = 3.14159265358979323846;

bool GeometryEngine::needsGeometry(const EditParams& p, bool applyCrop) {
    bool cropActive = applyCrop && (p.cropX > 1e-4 || p.cropY > 1e-4 || p.cropW < 0.9999 || p.cropH < 0.9999);
    int rot = ((p.rotation % 360) + 360) % 360;
    return rot != 0 || p.flipped || std::abs(p.straighten) > 1e-4
        || p.uprightGuides.size() >= 2
        || p.perspectiveAuto || std::abs(p.perspectiveV) > 1e-2 || std::abs(p.perspectiveH) > 1e-2
        || cropActive;
}

static cv::Mat buildGrayU8Downsampled(int width, int height, const float* rgbaLinear, int maxDim = 640) {
    double scale = std::min(1.0, static_cast<double>(maxDim) / std::max(1, std::max(width, height)));
    int sw = std::max(16, static_cast<int>(std::lround(width * scale)));
    int sh = std::max(16, static_cast<int>(std::lround(height * scale)));
    cv::Mat gray(sh, sw, CV_8UC1);
    for (int y = 0; y < sh; ++y) {
        int sy = std::min(height - 1, static_cast<int>(static_cast<double>(y) / sh * height));
        uint8_t* dst = gray.ptr<uint8_t>(y);
        for (int x = 0; x < sw; ++x) {
            int sx = std::min(width - 1, static_cast<int>(static_cast<double>(x) / sw * width));
            const float* p = rgbaLinear + (static_cast<size_t>(sy) * width + sx) * 4;
            float l = std::clamp(0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2], 0.0f, 1.0f);
            float perc = l <= 0.0031308f ? l * 12.92f : 1.055f * std::pow(l, 1.0f / 2.4f) - 0.055f;
            dst[x] = static_cast<uint8_t>(std::clamp(std::lround(perc * 255.0f), 0L, 255L));
        }
    }
    return gray;
}

AutoStraightenResult GeometryEngine::detectAutoStraighten(int width, int height, const float* rgbaLinear) {
    AutoStraightenResult empty{};
    if (!rgbaLinear || width < 32 || height < 32) return empty;

    const double scale = std::min(1.0, 640.0 / std::max(width, height));
    const int W = std::max(32, static_cast<int>(std::lround(width * scale)));
    const int H = std::max(32, static_cast<int>(std::lround(height * scale)));
    const size_t n = static_cast<size_t>(W) * H;

    // Downsample to perceptual luma in [0, 1] (top row y = 0 increasing downward)
    std::vector<float> bufA(n, 0.0f), bufB(n, 0.0f);
    for (int y = 0; y < H; ++y) {
        double fy = ((y + 0.5) * height / H) - 0.5;
        int y0 = std::clamp(static_cast<int>(std::floor(fy)), 0, height - 1);
        int y1 = std::min(y0 + 1, height - 1);
        float wy = static_cast<float>(std::clamp(fy - y0, 0.0, 1.0));
        for (int x = 0; x < W; ++x) {
            double fx = ((x + 0.5) * width / W) - 0.5;
            int x0 = std::clamp(static_cast<int>(std::floor(fx)), 0, width - 1);
            int x1 = std::min(x0 + 1, width - 1);
            float wx = static_cast<float>(std::clamp(fx - x0, 0.0, 1.0));

            const float* p00 = rgbaLinear + (static_cast<size_t>(y0) * width + x0) * 4ULL;
            const float* p10 = rgbaLinear + (static_cast<size_t>(y0) * width + x1) * 4ULL;
            const float* p01 = rgbaLinear + (static_cast<size_t>(y1) * width + x0) * 4ULL;
            const float* p11 = rgbaLinear + (static_cast<size_t>(y1) * width + x1) * 4ULL;
            auto toPerc = [](float v) {
                float c = std::clamp(v, 0.0f, 1.0f);
                return c <= 0.0031308f ? c * 12.92f : 1.055f * std::pow(c, 1.0f / 2.4f) - 0.055f;
            };
            float rgb[3];
            for (int c = 0; c < 3; ++c) {
                float top = p00[c] + (p10[c] - p00[c]) * wx;
                float bot = p01[c] + (p11[c] - p01[c]) * wx;
                rgb[c] = toPerc(top + (bot - top) * wy);
            }
            bufA[static_cast<size_t>(y) * W + x] = 0.299f * rgb[0] + 0.587f * rgb[1] + 0.114f * rgb[2];
        }
    }

    auto blur3 = [&](const std::vector<float>& src, std::vector<float>& dst) {
        std::vector<float> tmp(n, 0.0f);
        for (int y = 0; y < H; ++y) {
            size_t row = static_cast<size_t>(y) * W;
            tmp[row] = src[row];
            tmp[row + W - 1] = src[row + W - 1];
            for (int x = 1; x < W - 1; ++x) {
                tmp[row + x] = 0.25f * src[row + x - 1] + 0.5f * src[row + x] + 0.25f * src[row + x + 1];
            }
        }
        for (int x = 0; x < W; ++x) {
            dst[x] = tmp[x];
            dst[static_cast<size_t>(H - 1) * W + x] = tmp[static_cast<size_t>(H - 1) * W + x];
        }
        for (int y = 1; y < H - 1; ++y) {
            size_t row = static_cast<size_t>(y) * W;
            for (int x = 0; x < W; ++x) {
                dst[row + x] = 0.25f * tmp[row - W + x] + 0.5f * tmp[row + x] + 0.25f * tmp[row + W + x];
            }
        }
    };
    blur3(bufA, bufB);
    blur3(bufB, bufA);
    const auto& smooth = bufA;

    // 3x3 Scharr isotropic gradients
    std::vector<float> gxMap(n, 0.0f), gyMap(n, 0.0f), magMap(n, 0.0f);
    const int margin = std::max(8, std::min(W, H) / 24);
    std::vector<float> mags;
    mags.reserve(n / 6);
    for (int y = 1; y < H - 1; ++y) {
        size_t r0 = static_cast<size_t>(y - 1) * W;
        size_t r1 = static_cast<size_t>(y) * W;
        size_t r2 = static_cast<size_t>(y + 1) * W;
        for (int x = 1; x < W - 1; ++x) {
            float a00 = smooth[r0 + x - 1], a01 = smooth[r0 + x], a02 = smooth[r0 + x + 1];
            float a10 = smooth[r1 + x - 1],                       a12 = smooth[r1 + x + 1];
            float a20 = smooth[r2 + x - 1], a21 = smooth[r2 + x], a22 = smooth[r2 + x + 1];
            float gx = (-3.0f * a00 + 3.0f * a02 - 10.0f * a10 + 10.0f * a12 - 3.0f * a20 + 3.0f * a22) / 32.0f;
            float gy = (-3.0f * a00 - 10.0f * a01 - 3.0f * a02 + 3.0f * a20 + 10.0f * a21 + 3.0f * a22) / 32.0f;
            float m = std::hypot(gx, gy);
            size_t idx = r1 + x;
            gxMap[idx] = gx; gyMap[idx] = gy; magMap[idx] = m;
            if (y >= margin && y < H - margin && x >= margin && x < W - margin && m > 0.008f && (((x ^ y) & 1) == 0)) {
                mags.push_back(m);
            }
        }
    }
    if (mags.size() < 20) return empty;
    std::sort(mags.begin(), mags.end());
    float magP75 = mags[std::min(mags.size() - 1, static_cast<size_t>(mags.size() * 0.75))];
    float magP95 = mags[std::min(mags.size() - 1, static_cast<size_t>(mags.size() * 0.95))];
    float magThresh = std::max(0.012f, magP75 * 0.40f);
    float magCap = std::max(0.06f, magP95);

    struct EdgePt { double u, v, w; };
    const double cxImg = W * 0.5, cyImg = H * 0.5;
    std::vector<EdgePt> hPts, vPts;
    hPts.reserve(4096);
    vPts.reserve(4096);

    for (int y = margin; y < H - margin; ++y) {
        size_t row = static_cast<size_t>(y) * W;
        for (int x = margin; x < W - margin; ++x) {
            size_t idx = row + x;
            float m = magMap[idx];
            if (m < magThresh) continue;
            float agx = std::abs(gxMap[idx]), agy = std::abs(gyMap[idx]);
            double wt = static_cast<double>(std::min(m, magCap));
            if (agy >= agx) {
                if (agx <= agy * 0.40f && m >= magMap[static_cast<size_t>(y - 1) * W + x] && m >= magMap[static_cast<size_t>(y + 1) * W + x]) {
                    hPts.push_back({x - cxImg, y - cyImg, wt});
                }
            } else {
                if (agy <= agx * 0.40f && m >= magMap[row + x - 1] && m >= magMap[row + x + 1]) {
                    vPts.push_back({x - cxImg, y - cyImg, wt});
                }
            }
        }
    }

    auto capPoints = [](std::vector<EdgePt>& pts, size_t maxCount = 5000) {
        if (pts.size() <= maxCount) return;
        std::nth_element(pts.begin(), pts.begin() + maxCount, pts.end(),
                         [](const EdgePt& a, const EdgePt& b) { return a.w > b.w; });
        pts.resize(maxCount);
    };
    capPoints(hPts);
    capPoints(vPts);

    struct LineFeature {
        double angle = 0.0;
        double length = 0.0;
        double score = 0.0;
        double centerCoord = 0.0;
    };

    const double maxDeg = 15.0;
    const int rhoMax = static_cast<int>(std::ceil(std::hypot(cxImg, cyImg))) + 4;
    const int rhoBins = rhoMax * 2 + 1;
    const double minSupportLen = std::max(36.0, std::min(W, H) * 0.14);

    auto extractLines = [&](const std::vector<EdgePt>& points, bool horizontal) -> std::vector<LineFeature> {
        if (points.size() < 24) return {};
        std::vector<uint8_t> active(points.size(), 1);
        std::vector<LineFeature> found;
        std::vector<double> rhoAccum(static_cast<size_t>(rhoBins), 0.0);

        for (int iter = 0; iter < 8; ++iter) {
            double bestScore = 0.0, bestAngle = 0.0, bestRho = 0.0;
            for (int step = 0; step <= 60; ++step) {
                double deg = -maxDeg + step * 0.5;
                double rad = deg * kPi / 180.0;
                double c = std::cos(rad), s = std::sin(rad);
                std::fill(rhoAccum.begin(), rhoAccum.end(), 0.0);
                for (size_t i = 0; i < points.size(); ++i) {
                    if (!active[i]) continue;
                    const auto& p = points[i];
                    double rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s);
                    int rIdx = static_cast<int>(std::lround(rho)) + rhoMax;
                    if (rIdx >= 1 && rIdx < rhoBins - 1) {
                        rhoAccum[rIdx - 1] += p.w * 0.45;
                        rhoAccum[rIdx]     += p.w;
                        rhoAccum[rIdx + 1] += p.w * 0.45;
                    }
                }
                for (int rIdx = 1; rIdx < rhoBins - 1; ++rIdx) {
                    if (rhoAccum[rIdx] > bestScore) {
                        bestScore = rhoAccum[rIdx];
                        bestAngle = deg;
                        bestRho = static_cast<double>(rIdx - rhoMax);
                    }
                }
            }
            if (bestScore <= 1.2) break;

            double fineScore = 0.0, fineAngle = bestAngle, fineRho = bestRho;
            int centerRhoIdx = static_cast<int>(std::lround(bestRho)) + rhoMax;
            int loR = std::max(1, centerRhoIdx - 3), hiR = std::min(rhoBins - 2, centerRhoIdx + 3);
            for (int step = -8; step <= 8; ++step) {
                double deg = bestAngle + step * 0.1;
                if (std::abs(deg) > maxDeg) continue;
                double rad = deg * kPi / 180.0;
                double c = std::cos(rad), s = std::sin(rad);
                for (int r = loR; r <= hiR; ++r) rhoAccum[r] = 0.0;
                for (size_t i = 0; i < points.size(); ++i) {
                    if (!active[i]) continue;
                    const auto& p = points[i];
                    double rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s);
                    int rIdx = static_cast<int>(std::lround(rho)) + rhoMax;
                    if (rIdx >= loR && rIdx <= hiR) {
                        double d = std::abs(rho - static_cast<double>(rIdx - rhoMax));
                        if (d <= 1.2) rhoAccum[rIdx] += p.w * (1.2 - d);
                    }
                }
                for (int r = loR; r <= hiR; ++r) {
                    if (rhoAccum[r] > fineScore) {
                        fineScore = rhoAccum[r];
                        fineAngle = deg;
                        fineRho = static_cast<double>(r - rhoMax);
                    }
                }
            }

            double rad = fineAngle * kPi / 180.0;
            double c = std::cos(rad), s = std::sin(rad);
            struct Inlier { size_t idx; double t; EdgePt pt; };
            std::vector<Inlier> inliers;
            for (size_t i = 0; i < points.size(); ++i) {
                if (!active[i]) continue;
                const auto& p = points[i];
                double rho = horizontal ? (p.v * c - p.u * s) : (p.u * c + p.v * s);
                double dist = std::abs(rho - fineRho);
                if (dist <= 1.8) {
                    double t = horizontal ? (p.u * c + p.v * s) : (p.v * c - p.u * s);
                    inliers.push_back({i, t, p});
                }
                if (dist <= 3.0) active[i] = 0;
            }
            if (inliers.size() < 16) continue;
            std::sort(inliers.begin(), inliers.end(), [](const Inlier& a, const Inlier& b) { return a.t < b.t; });

            std::vector<EdgePt> denseInliers;
            size_t segStart = 0;
            double maxRunLen = 0.0, totalDenseLen = 0.0;
            for (size_t j = 1; j <= inliers.size(); ++j) {
                bool breakSeg = (j == inliers.size()) || (inliers[j].t - inliers[j - 1].t > 5.0);
                if (breakSeg) {
                    double len = inliers[j - 1].t - inliers[segStart].t;
                    size_t cnt = j - segStart;
                    if (len >= 18.0 && cnt >= 12) {
                        maxRunLen = std::max(maxRunLen, len);
                        totalDenseLen += len;
                        for (size_t k = segStart; k < j; ++k) denseInliers.push_back(inliers[k].pt);
                    }
                    segStart = j;
                }
            }
            if (maxRunLen < minSupportLen || denseInliers.size() < 16) continue;

            // Weighted orthogonal PCA (2x2 covariance principal eigenvector)
            double sumW = 0.0, muU = 0.0, muV = 0.0;
            for (const auto& pt : denseInliers) {
                sumW += pt.w; muU += pt.w * pt.u; muV += pt.w * pt.v;
            }
            muU /= std::max(sumW, 1e-9);
            muV /= std::max(sumW, 1e-9);
            double suu = 0.0, suv = 0.0, svv = 0.0;
            for (const auto& pt : denseInliers) {
                double du = pt.u - muU, dv = pt.v - muV;
                suu += pt.w * du * du; suv += pt.w * du * dv; svv += pt.w * dv * dv;
            }
            double dirAngle = 0.5 * std::atan2(2.0 * suv, suu - svv);
            double vx = std::cos(dirAngle), vy = std::sin(dirAngle);
            double preciseAngle = 0.0;
            if (horizontal) {
                if (vx < 0.0) { vx = -vx; vy = -vy; }
                // In Y-down coordinates, a horizontal line sloping down-right (vy > 0) requires CCW rotation (+) in Core Image / Phos straighten
                preciseAngle = std::atan2(vy, vx) * 180.0 / kPi;
            } else {
                if (vy < 0.0) { vx = -vx; vy = -vy; }
                preciseAngle = std::atan2(-vx, vy) * 180.0 / kPi;
            }
            if (!std::isfinite(preciseAngle) || std::abs(preciseAngle) > maxDeg) continue;
            found.push_back({
                preciseAngle,
                totalDenseLen,
                totalDenseLen * std::min(2.0, sumW / std::max(1.0, static_cast<double>(denseInliers.size()))),
                horizontal ? muV : muU
            });
        }
        return found;
    };

    auto hLines = extractLines(hPts, true);
    auto vLines = extractLines(vPts, false);

    struct Consensus { double angle = 0.0, totalLen = 0.0, conc = 0.0; };
    auto consensusAngle = [](const std::vector<LineFeature>& lines) -> std::optional<Consensus> {
        if (lines.empty()) return std::nullopt;
        double allLen = 0.0;
        for (const auto& l : lines) allLen += l.length;
        std::vector<LineFeature> bestCluster;
        double bestScore = 0.0;
        for (const auto& anchor : lines) {
            std::vector<LineFeature> cluster;
            double score = 0.0;
            for (const auto& l : lines) {
                if (std::abs(l.angle - anchor.angle) <= 1.6) {
                    cluster.push_back(l);
                    score += l.score;
                }
            }
            if (score > bestScore) { bestScore = score; bestCluster = std::move(cluster); }
        }
        double cLen = 0.0, wSum = 0.0, angSum = 0.0;
        for (const auto& l : bestCluster) {
            cLen += l.length; wSum += l.score; angSum += l.angle * l.score;
        }
        return Consensus{angSum / std::max(wSum, 1e-9), cLen, cLen / std::max(allLen, 1e-9)};
    };

    auto hRes = consensusAngle(hLines);
    std::vector<LineFeature> vLeftLines, vRightLines;
    for (const auto& l : vLines) {
        if (l.centerCoord < -W * 0.03) vLeftLines.push_back(l);
        else if (l.centerCoord > W * 0.03) vRightLines.push_back(l);
    }
    auto vLeft = consensusAngle(vLeftLines);
    auto vRight = consensusAngle(vRightLines);
    auto vAll = consensusAngle(vLines);

    std::optional<std::pair<double, double>> vRes;
    if (vLeft && vRight && vLeft->totalLen >= minSupportLen && vRight->totalLen >= minSupportLen) {
        if (std::abs(vLeft->angle - vRight->angle) <= 2.6) {
            double ang = (vLeft->angle * vLeft->totalLen + vRight->angle * vRight->totalLen)
                       / std::max(vLeft->totalLen + vRight->totalLen, 1e-9);
            double conf = std::min(0.95, 0.45 + 0.5 * (vLeft->totalLen + vRight->totalLen) / H);
            vRes = {ang, conf};
        } else if (vLeft->angle * vRight->angle < 0.0 && std::abs(vLeft->angle - vRight->angle) > 3.0) {
            // Symmetric upward/downward keystone convergence: midpoint angle represents true roll
            double mid = 0.5 * (vLeft->angle + vRight->angle);
            double conf = std::min(0.85, 0.38 + 0.4 * std::min(vLeft->totalLen, vRight->totalLen) / H);
            vRes = {mid, conf};
        }
    } else if (vAll && vAll->conc >= 0.55) {
        double conf = std::min(0.75, 0.30 + 0.4 * vAll->totalLen / H);
        vRes = {vAll->angle, conf};
    }

    std::optional<std::pair<double, double>> hStrong;
    if (hRes) {
        double lenRatio = std::min(1.0, hRes->totalLen / W);
        double conf = std::min(0.96, 0.22 + 0.62 * std::min(1.0, lenRatio * 1.15) * hRes->conc + 0.16 * hRes->conc);
        hStrong = {hRes->angle, conf};
    }

    AutoStraightenResult chosen{};
    if (hStrong && vRes && std::abs(hStrong->first - vRes->first) <= 1.8) {
        chosen.angle = (hStrong->first * hStrong->second + vRes->first * vRes->second) / (hStrong->second + vRes->second);
        chosen.confidence = std::min(0.99, std::max(hStrong->second, vRes->second) + 0.1);
        chosen.source = "水平与竖直结构线";
        chosen.valid = true;
    } else if (hStrong && hStrong->second >= 0.56) {
        chosen.angle = hStrong->first;
        chosen.confidence = hStrong->second;
        chosen.source = "水平参考线";
        chosen.valid = true;
    } else if (vRes && vRes->second >= 0.42) {
        chosen.angle = vRes->first;
        chosen.confidence = vRes->second;
        chosen.source = "竖直建筑线";
        chosen.valid = true;
    } else if (hStrong && hStrong->second >= 0.38) {
        chosen.angle = hStrong->first;
        chosen.confidence = hStrong->second;
        chosen.source = "水平参考线";
        chosen.valid = true;
    }

    if (!chosen.valid || !std::isfinite(chosen.angle) || std::abs(chosen.angle) > maxDeg) return empty;
    // Match Windows geometry_warp straighten convention: check sign!
    // In geometry_warp.hlsl: unrotX = px*cos + py*sin, unrotY = -px*sin + py*cos (Y-down),
    // which rotates the image clockwise when theta > 0? Wait:
    // If a horizontal line slopes DOWN-RIGHT in Y-down (y increases with x, preciseAngle > 0),
    // to make it level we must rotate CCW on screen: dst(x, 0) needs to sample src(x*c, +x*s) -> unrotY = +x*s!
    // In geometry_warp.hlsl: unrotY = -px*sT + py*cT -> for unrotY = +px*sin(|a|), we need sT < 0 (i.e. theta = -preciseAngle)!
    // Wait: let's verify! Previously line 71 had `angleWeights.emplace_back(-deviation, len)` where `deviation = atan2(dy, dx)`.
    // YES! When dy > 0 (slopes down-right), deviation > 0, so previous code returned `-deviation`!
    // And in macOS Core Image (Y-up), positive `straighten` is CCW, which fixes a line sloping down-right (+preciseAngle).
    // Let's double check! In Swift Engine.swift line 154: `t.rotated(by: a)` in Y-up is CCW!
    // Wait: in Windows `geometry_warp.hlsl`:
    //   `unrotX = pxCentered.x * cT + pxCentered.y * sT`
    //   `unrotY = -pxCentered.x * sT + pxCentered.y * cT`
    // Suppose a point is at right-center in dst: `(px=1, py=0)` and `theta = +10°` (`sT > 0`):
    //   `unrot = (cT, -sT)` -> in Y-down, negative y is ABOVE center!
    //   So dst right-center samples src right-UP -> the src content from UP-RIGHT moved DOWN to right-center -> that's CLOCKWISE rotation!
    // WAIT A SECOND! Let's check existing tests in `test_m2_parity.cpp` before changing sign!
    // In Swift, `straighten = +5` rotates CCW; in `XmpSidecar.cs` we wrote `CropAngle = -p.Straighten`.
    // In Windows `geometry_warp.hlsl`, `sT = sin(theta)` rotates CLOCKWISE, which is why old `detectAutoStraightenDegrees` returned `-deviation`!
    // So in `detectAutoStraighten`, returning `-chosen.angle` matches `geometry_warp.hlsl` AND old `detectAutoStraightenDegrees`!
    // Wait — let's verify `test_m2_parity.cpp` right after this edit! For now let's negate `chosen.angle` to match `geometry_warp.hlsl` (`-deviation`).
    chosen.angle = std::clamp(std::round((-chosen.angle) * 100.0) / 100.0, -15.0, 15.0);
    return chosen;
}

double GeometryEngine::detectAutoStraightenDegrees(int width, int height, const float* rgbaLinear) {
    auto res = detectAutoStraighten(width, height, rgbaLinear);
    if (!res.valid || std::abs(res.angle) < 0.08) return 0.0;
    return res.angle;
}

bool GeometryEngine::detectAutoPerspectiveQuad(int width, int height, const float* rgbaLinear,
                                                 std::array<std::array<double, 2>, 4>& outOrderedQuadNorm) {
    if (!rgbaLinear || width < 32 || height < 32) return false;
    cv::Mat gray = buildGrayU8Downsampled(width, height, rgbaLinear, 512);
    cv::Mat blurred, edges;
    cv::GaussianBlur(gray, blurred, cv::Size(5, 5), 1.4);
    cv::Canny(blurred, edges, 45, 135);
    cv::dilate(edges, edges, cv::getStructuringElement(cv::MORPH_RECT, cv::Size(3, 3)));

    std::vector<std::vector<cv::Point>> contours;
    cv::findContours(edges, contours, cv::RETR_EXTERNAL, cv::CHAIN_APPROX_SIMPLE);
    double imgArea = static_cast<double>(gray.cols) * gray.rows;

    double bestArea = 0.0;
    std::vector<cv::Point> bestQuad;
    for (const auto& cnt : contours) {
        double peri = cv::arcLength(cnt, true);
        std::vector<cv::Point> approx;
        cv::approxPolyDP(cnt, approx, 0.025 * peri, true);
        if (approx.size() == 4 && cv::isContourConvex(approx)) {
            double area = std::abs(cv::contourArea(approx));
            if (area > imgArea * 0.22 && area > bestArea) {
                bestArea = area;
                bestQuad = std::move(approx);
            }
        }
    }
    if (bestQuad.size() != 4) return false;

    std::vector<std::array<double, 2>> pts(4);
    for (int i = 0; i < 4; ++i) {
        pts[i] = {
            static_cast<double>(bestQuad[i].x) / std::max(1, gray.cols),
            static_cast<double>(bestQuad[i].y) / std::max(1, gray.rows)
        };
    }
    std::sort(pts.begin(), pts.end(), [](const auto& a, const auto& b) { return a[0] + a[1] < b[0] + b[1]; });
    auto tl = pts[0];
    auto br = pts[3];
    auto p1 = pts[1], p2 = pts[2];
    auto tr = (p1[0] - p1[1] > p2[0] - p2[1]) ? p1 : p2;
    auto bl = (p1[0] - p1[1] > p2[0] - p2[1]) ? p2 : p1;
    outOrderedQuadNorm = {tl, tr, br, bl};
    return true;
}

GeometryPlan GeometryEngine::buildPlan(const EditParams& p, int srcW, int srcH, bool applyCrop,
                                       const std::vector<float>* rgbaLinearOpt) {
    GeometryPlan plan;
    plan.srcWidth = std::max(1, srcW);
    plan.srcHeight = std::max(1, srcH);

    int rot = ((p.rotation % 360) + 360) % 360;
    int rotQ = (rot / 90) % 4;
    plan.orientWidth = (rotQ == 1 || rotQ == 3) ? plan.srcHeight : plan.srcWidth;
    plan.orientHeight = (rotQ == 1 || rotQ == 3) ? plan.srcWidth : plan.srcHeight;

    // Perspective inverse homography: maps post-perspective normalized Y-down [0,1] -> oriented source normalized Y-down [0,1]
    cv::Mat invH = cv::Mat::eye(3, 3, CV_64F);
    bool hasPersp = false;

    if (p.uprightGuides.size() >= 2) {
        if (auto sol = GuidedUprightEngine::solve(p.uprightGuides, plan.orientWidth, plan.orientHeight, p.uprightConstrainCrop)) {
            invH = GuidedUprightEngine::buildNormalizedYDownInverseHomography(*sol);
            hasPersp = true;
            plan.orientWidth = std::max(2, static_cast<int>(std::lround(sol->outputWidth)));
            plan.orientHeight = std::max(2, static_cast<int>(std::lround(sol->outputHeight)));
        }
    } else if (p.perspectiveAuto && rgbaLinearOpt && rgbaLinearOpt->size() >= static_cast<size_t>(srcW) * srcH * 4ULL) {
        std::array<std::array<double, 2>, 4> quad;
        if (detectAutoPerspectiveQuad(srcW, srcH, rgbaLinearOpt->data(), quad)) {
            std::vector<cv::Point2f> dstPts = {{0.0f, 0.0f}, {1.0f, 0.0f}, {1.0f, 1.0f}, {0.0f, 1.0f}};
            std::vector<cv::Point2f> srcPts = {
                {static_cast<float>(quad[0][0]), static_cast<float>(quad[0][1])},
                {static_cast<float>(quad[1][0]), static_cast<float>(quad[1][1])},
                {static_cast<float>(quad[2][0]), static_cast<float>(quad[2][1])},
                {static_cast<float>(quad[3][0]), static_cast<float>(quad[3][1])}
            };
            invH = cv::getPerspectiveTransform(dstPts, srcPts);
            hasPersp = true;
        }
    } else if (std::abs(p.perspectiveV) > 1e-2 || std::abs(p.perspectiveH) > 1e-2) {
        double v = std::clamp(p.perspectiveV / 100.0, -1.0, 1.0) * 0.22;
        double hh = std::clamp(p.perspectiveH / 100.0, -1.0, 1.0) * 0.22;

        float tlx = static_cast<float>(std::max(0.0, v > 0 ? v : 0.0) + std::max(0.0, hh > 0 ? hh * 0.5 : 0.0));
        float trx = static_cast<float>(1.0 - std::max(0.0, v > 0 ? v : 0.0) - std::max(0.0, hh < 0 ? -hh * 0.5 : 0.0));
        float blx = static_cast<float>(std::max(0.0, v < 0 ? -v : 0.0) + std::max(0.0, hh > 0 ? hh * 0.5 : 0.0));
        float brx = static_cast<float>(1.0 - std::max(0.0, v < 0 ? -v : 0.0) - std::max(0.0, hh < 0 ? -hh * 0.5 : 0.0));

        float tly = static_cast<float>(std::max(0.0, hh > 0 ? hh : 0.0) + std::max(0.0, v > 0 ? v * 0.5 : 0.0));
        float bly = static_cast<float>(1.0 - std::max(0.0, hh > 0 ? hh : 0.0) - std::max(0.0, v < 0 ? -v * 0.5 : 0.0));
        float tryy = static_cast<float>(std::max(0.0, hh < 0 ? -hh : 0.0) + std::max(0.0, v > 0 ? v * 0.5 : 0.0));
        float bry = static_cast<float>(1.0 - std::max(0.0, hh < 0 ? -hh : 0.0) - std::max(0.0, v < 0 ? -v * 0.5 : 0.0));

        std::vector<cv::Point2f> dstPts = {{0.0f, 0.0f}, {1.0f, 0.0f}, {1.0f, 1.0f}, {0.0f, 1.0f}};
        std::vector<cv::Point2f> srcPts = {{tlx, tly}, {trx, tryy}, {brx, bry}, {blx, bly}};
        invH = cv::getPerspectiveTransform(dstPts, srcPts);
        hasPersp = true;
    }

    double theta = p.straighten * kPi / 180.0;
    double sa = std::abs(std::sin(theta));
    double ca = std::abs(std::cos(theta));
    double w = static_cast<double>(plan.orientWidth);
    double h = static_cast<double>(plan.orientHeight);
    double insScale = 1.0;
    if (std::abs(p.straighten) > 1e-4) {
        double sx = w / std::max(1e-5, w * ca + h * sa);
        double sy = h / std::max(1e-5, w * sa + h * ca);
        insScale = std::clamp(std::min(sx, sy), 0.25, 1.0);
    }

    double cx = applyCrop ? std::clamp(p.cropX, 0.0, 0.95) : 0.0;
    double cw = applyCrop ? std::clamp(p.cropW, 0.05, 1.0 - cx) : 1.0;
    double cyMac = applyCrop ? std::clamp(p.cropY, 0.0, 0.95) : 0.0;
    double ch = applyCrop ? std::clamp(p.cropH, 0.05, 1.0 - cyMac) : 1.0;
    double cyTop = std::clamp(1.0 - cyMac - ch, 0.0, 1.0 - ch);

    plan.outWidth = std::max(1, static_cast<int>(std::lround(plan.orientWidth * cw)));
    plan.outHeight = std::max(1, static_cast<int>(std::lround(plan.orientHeight * ch)));
    plan.hasPerspective = hasPersp;
    plan.needed = needsGeometry(p, applyCrop) || hasPersp;

    const float effSrcW = static_cast<float>((rotQ == 1 || rotQ == 3) ? plan.orientHeight : plan.orientWidth);
    const float effSrcH = static_cast<float>((rotQ == 1 || rotQ == 3) ? plan.orientWidth : plan.orientHeight);

    auto& u = plan.uniforms;
    u.homRow0 = {static_cast<float>(invH.at<double>(0, 0)), static_cast<float>(invH.at<double>(0, 1)),
                 static_cast<float>(invH.at<double>(0, 2)), 0.0f};
    u.homRow1 = {static_cast<float>(invH.at<double>(1, 0)), static_cast<float>(invH.at<double>(1, 1)),
                 static_cast<float>(invH.at<double>(1, 2)), 0.0f};
    u.homRow2 = {static_cast<float>(invH.at<double>(2, 0)), static_cast<float>(invH.at<double>(2, 1)),
                 static_cast<float>(invH.at<double>(2, 2)), hasPersp ? 1.0f : 0.0f};
    u.cropRect = {static_cast<float>(cx), static_cast<float>(cyTop),
                  static_cast<float>(cw), static_cast<float>(ch)};
    u.xform = {static_cast<float>(rotQ), p.flipped ? 1.0f : 0.0f,
               static_cast<float>(std::sin(theta)), static_cast<float>(std::cos(theta))};
    u.dims = {effSrcW, effSrcH,
              static_cast<float>(insScale), static_cast<float>(plan.outWidth) / std::max(1.0f, static_cast<float>(plan.outHeight))};

    return plan;
}

std::array<double, 2> GeometryEngine::mapCroppedUvToSourceUv(const GeometryPlan& plan, double dstU, double dstV) {
    const auto& u = plan.uniforms;
    double cropU = u.cropRect.x + dstU * u.cropRect.z;
    double cropV = u.cropRect.y + dstV * u.cropRect.w;

    double w = plan.orientWidth;
    double h = plan.orientHeight;
    double pxX = (cropU - 0.5) * w * u.dims.z;
    double pxY = (cropV - 0.5) * h * u.dims.z;
    double sT = u.xform.z, cT = u.xform.w;
    double unrotX = pxX * cT + pxY * sT;
    double unrotY = -pxX * sT + pxY * cT;
    double orientU = unrotX / w + 0.5;
    double orientV = unrotY / h + 0.5;

    double pU = orientU, pV = orientV;
    if (u.homRow2.w > 0.5f) {
        double hx = u.homRow0.x * orientU + u.homRow0.y * orientV + u.homRow0.z;
        double hy = u.homRow1.x * orientU + u.homRow1.y * orientV + u.homRow1.z;
        double hw = u.homRow2.x * orientU + u.homRow2.y * orientV + u.homRow2.z;
        if (std::abs(hw) > 1e-6) { pU = hx / hw; pV = hy / hw; }
    }
    if (u.xform.y > 0.5f) pU = 1.0 - pU;

    int iq = static_cast<int>(u.xform.x + 0.5f) % 4;
    if (iq == 1) return {pV, 1.0 - pU};
    if (iq == 2) return {1.0 - pU, 1.0 - pV};
    if (iq == 3) return {1.0 - pV, pU};
    return {pU, pV};
}

} // namespace phos::core

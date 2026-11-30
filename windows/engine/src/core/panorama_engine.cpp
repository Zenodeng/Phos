#include "core/panorama_engine.h"
#include "io/image_export.h"
#include "io/raw_decoder.h"
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <filesystem>
#include <limits>
#include <numeric>
#include <queue>
#include <unordered_map>

namespace fs = std::filesystem;

namespace phos::core {

namespace {

inline float linearToSrgb1(float v) {
    float c = std::clamp(v, 0.0f, 1.0f);
    return c <= 0.0031308f ? c * 12.92f : 1.055f * std::pow(c, 1.0f / 2.4f) - 0.055f;
}

inline float srgbToLinear1(float v) {
    float c = std::clamp(v, 0.0f, 1.0f);
    return c <= 0.04045f ? c / 12.92f : std::pow((c + 0.055f) / 1.055f, 2.4f);
}

struct GrayProxy {
    int w = 0, h = 0;
    std::vector<float> luma;
    std::vector<float> alpha;
};

struct PairMatch {
    int i = 0, j = 0;
    double dx = 0.0, dy = 0.0, ncc = -1.0;
};

struct BlendedFrame {
    int ox = 0, oy = 0, w = 0, h = 0;
    std::vector<float> data; // RGBA perceptual sRGB [0,1]
};

cv::Mat centerFitRgba(const cv::Mat& img, cv::Size target) {
    if (img.size() == target) return img.clone();
    double factor = static_cast<double>(target.width) / std::max(1, target.height);
    int w = std::clamp(static_cast<int>(std::lround(img.rows * factor)), 1, img.cols);
    int h = std::clamp(static_cast<int>(std::lround(img.cols / factor)), 1, img.rows);
    cv::Rect crop((img.cols - w) / 2, (img.rows - h) / 2, w, h);
    cv::Mat out;
    cv::resize(img(crop), out, target, 0, 0, w >= target.width ? cv::INTER_AREA : cv::INTER_LINEAR);
    return out;
}

cv::Mat warpProjection(const cv::Mat& src, double focalPx, bool spherical) {
    const int w = src.cols, h = src.rows;
    cv::Mat dst = cv::Mat::zeros(h, w, CV_32FC4);
    const double cx = w * 0.5, cy = h * 0.5;
    const double f = std::max(std::min(w, h) * 0.45, focalPx);

    cv::parallel_for_(cv::Range(0, h), [&](const cv::Range& range) {
        for (int y = range.start; y < range.end; ++y) {
            double yd = y - cy;
            double phi = spherical ? (yd / f) : 0.0;
            double cosPhi = spherical ? std::cos(phi) : 1.0;
            double sinPhi = spherical ? std::sin(phi) : 0.0;
            auto* dstRow = dst.ptr<float>(y);
            for (int x = 0; x < w; ++x) {
                double xd = x - cx;
                double theta = xd / f;
                double cosT = std::cos(theta);
                if (cosT <= 0.05) continue;
                double sx = 0.0, sy = 0.0;
                if (spherical) {
                    double z = cosPhi * cosT;
                    if (z <= 0.05) continue;
                    sx = f * (cosPhi * std::sin(theta) / z) + cx;
                    sy = f * (sinPhi / z) + cy;
                } else {
                    sx = f * std::tan(theta) + cx;
                    sy = (yd / cosT) + cy;
                }
                if (sx < 0.0 || sx >= w - 1 || sy < 0.0 || sy >= h - 1) continue;
                int x0 = static_cast<int>(sx);
                int y0 = static_cast<int>(sy);
                float fx = static_cast<float>(sx - x0);
                float fy = static_cast<float>(sy - y0);
                const float* r0 = src.ptr<float>(y0);
                const float* r1 = src.ptr<float>(y0 + 1);
                const float* p00 = r0 + x0 * 4;
                const float* p10 = p00 + 4;
                const float* p01 = r1 + x0 * 4;
                const float* p11 = p01 + 4;
                float w00 = (1.0f - fx) * (1.0f - fy);
                float w10 = fx * (1.0f - fy);
                float w01 = (1.0f - fx) * fy;
                float w11 = fx * fy;
                float* d = dstRow + x * 4;
                for (int c = 0; c < 4; ++c) {
                    d[c] = p00[c] * w00 + p10[c] * w10 + p01[c] * w01 + p11[c] * w11;
                }
            }
        }
    });
    return dst;
}

GrayProxy makeGrayProxy(const cv::Mat& img, double scale) {
    int w = std::max(8, static_cast<int>(std::lround(img.cols * scale)));
    int h = std::max(8, static_cast<int>(std::lround(img.rows * scale)));
    cv::Mat small;
    if (w != img.cols || h != img.rows) {
        cv::resize(img, small, cv::Size(w, h), 0, 0, cv::INTER_AREA);
    } else {
        small = img;
    }
    GrayProxy p;
    p.w = small.cols;
    p.h = small.rows;
    p.luma.resize(static_cast<size_t>(p.w) * p.h);
    p.alpha.resize(static_cast<size_t>(p.w) * p.h);
    for (int y = 0; y < p.h; ++y) {
        const float* row = small.ptr<float>(y);
        for (int x = 0; x < p.w; ++x) {
            size_t idx = static_cast<size_t>(y) * p.w + x;
            p.luma[idx] = 0.2126f * row[x * 4 + 0] + 0.7152f * row[x * 4 + 1] + 0.0722f * row[x * 4 + 2];
            p.alpha[idx] = row[x * 4 + 3];
        }
    }
    return p;
}

double evalNCC(const GrayProxy& a, const GrayProxy& b, int dx, int dy, int stride) {
    int x0 = std::max(0, dx), x1 = std::min(a.w, b.w + dx);
    int y0 = std::max(0, dy), y1 = std::min(a.h, b.h + dy);
    if (x1 - x0 <= 12 || y1 - y0 <= 12) return -1.0;

    double sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0;
    int count = 0;
    for (int y = y0; y < y1; y += stride) {
        size_t rowA = static_cast<size_t>(y) * a.w;
        size_t rowB = static_cast<size_t>(y - dy) * b.w;
        for (int x = x0; x < x1; x += stride) {
            size_t ia = rowA + x;
            size_t ib = rowB + (x - dx);
            if (a.alpha[ia] > 0.9f && b.alpha[ib] > 0.9f) {
                double va = a.luma[ia];
                double vb = b.luma[ib];
                sumA += va; sumB += vb;
                sumAA += va * va; sumBB += vb * vb;
                sumAB += va * vb;
                ++count;
            }
        }
    }
    if (count <= 80) return -1.0;
    double n = static_cast<double>(count);
    double num = n * sumAB - sumA * sumB;
    double denA = n * sumAA - sumA * sumA;
    double denB = n * sumBB - sumB * sumB;
    double denom = std::sqrt(std::max(denA, 0.0) * std::max(denB, 0.0));
    return denom > 1e-6 ? (num / denom) : -1.0;
}

double parabolicOffset(double left, double center, double right) {
    double denom = 2.0 * (left - 2.0 * center + right);
    if (std::abs(denom) <= 1e-6) return 0.0;
    return std::clamp((left - right) / denom, -0.5, 0.5);
}

bool matchPair(const GrayProxy& coarseA, const GrayProxy& coarseB,
               const GrayProxy& fineA, const GrayProxy& fineB,
               double coarseToFine, double& outDx, double& outDy, double& outNcc) {
    const int cw = coarseA.w, ch = coarseA.h;
    const int maxDX = static_cast<int>(cw * 0.80);
    const int maxDY = static_cast<int>(ch * 0.80);
    const int step = std::max(2, std::min(cw, ch) / 48);

    double bestScore = -1.0;
    int bestDX = 0, bestDY = 0;

    auto scan = [&](int dxLo, int dxHi, int dyLo, int dyHi, int st, int sampleSt) {
        for (int dy = dyLo; dy <= dyHi; dy += st) {
            for (int dx = dxLo; dx <= dxHi; dx += st) {
                int ovW = cw - std::abs(dx), ovH = ch - std::abs(dy);
                if (ovW < cw / 6 || ovH < ch / 6) continue;
                double s = evalNCC(coarseA, coarseB, dx, dy, sampleSt);
                if (s > bestScore) { bestScore = s; bestDX = dx; bestDY = dy; }
            }
        }
    };
    const int hBand = static_cast<int>(ch * 0.28);
    const int vBand = static_cast<int>(cw * 0.28);
    scan(-maxDX, maxDX, -hBand, hBand, step, 2);
    scan(-vBand, vBand, -maxDY, maxDY, step, 2);
    if (bestScore <= 0.30) return false;

    int cdx = bestDX, cdy = bestDY;
    for (int dy = bestDY - step; dy <= bestDY + step; ++dy) {
        for (int dx = bestDX - step; dx <= bestDX + step; ++dx) {
            double s = evalNCC(coarseA, coarseB, dx, dy, 1);
            if (s > bestScore) { bestScore = s; cdx = dx; cdy = dy; }
        }
    }

    int initFX = static_cast<int>(std::lround(cdx * coarseToFine));
    int initFY = static_cast<int>(std::lround(cdy * coarseToFine));
    int rad = std::max(4, static_cast<int>(std::ceil(coarseToFine * 1.8)));

    double fBest = -1.0;
    int fdx = initFX, fdy = initFY;
    for (int dy = initFY - rad; dy <= initFY + rad; dy += 2) {
        for (int dx = initFX - rad; dx <= initFX + rad; dx += 2) {
            double s = evalNCC(fineA, fineB, dx, dy, 3);
            if (s > fBest) { fBest = s; fdx = dx; fdy = dy; }
        }
    }
    int fcx = fdx, fcy = fdy;
    fBest = -1.0;
    for (int dy = fcy - 2; dy <= fcy + 2; ++dy) {
        for (int dx = fcx - 2; dx <= fcx + 2; ++dx) {
            double s = evalNCC(fineA, fineB, dx, dy, 2);
            if (s > fBest) { fBest = s; fdx = dx; fdy = dy; }
        }
    }
    if (fBest <= 0.40) return false;

    double sxL = evalNCC(fineA, fineB, fdx - 1, fdy, 2);
    double sxR = evalNCC(fineA, fineB, fdx + 1, fdy, 2);
    double syU = evalNCC(fineA, fineB, fdx, fdy - 1, 2);
    double syD = evalNCC(fineA, fineB, fdx, fdy + 1, 2);
    outDx = fdx + parabolicOffset(sxL, fBest, sxR);
    outDy = fdy + parabolicOffset(syU, fBest, syD);
    outNcc = fBest;
    return true;
}

std::vector<std::array<float, 3>> computeExposureGains(const std::vector<cv::Mat>& frames,
                                                       const std::vector<std::pair<int, int>>& offsets,
                                                       double proxyScale) {
    const size_t n = frames.size();
    std::vector<std::array<float, 3>> gains(n, {1.0f, 1.0f, 1.0f});
    if (n < 2) return gains;

    std::vector<cv::Mat> smalls;
    smalls.reserve(n);
    for (const auto& f : frames) {
        int w = std::max(8, static_cast<int>(std::lround(f.cols * proxyScale)));
        int h = std::max(8, static_cast<int>(std::lround(f.rows * proxyScale)));
        cv::Mat s;
        if (w != f.cols || h != f.rows) cv::resize(f, s, cv::Size(w, h), 0, 0, cv::INTER_AREA);
        else s = f;
        smalls.push_back(std::move(s));
    }

    struct PairRatio { size_t i, j; std::array<double, 3> lr; };
    std::vector<PairRatio> ratios;
    for (size_t i = 0; i < n; ++i) {
        for (size_t j = i + 1; j < n; ++j) {
            int dx = offsets[j].first - offsets[i].first;
            int dy = offsets[j].second - offsets[i].second;
            const auto& a = smalls[i];
            const auto& b = smalls[j];
            int x0 = std::max(0, dx), x1 = std::min(a.cols, b.cols + dx);
            int y0 = std::max(0, dy), y1 = std::min(a.rows, b.rows + dy);
            if (x1 - x0 <= 16 || y1 - y0 <= 16) continue;

            std::array<double, 3> sA{0, 0, 0}, sB{0, 0, 0};
            int cnt = 0;
            for (int y = y0; y < y1; y += 3) {
                const float* rowA = a.ptr<float>(y);
                const float* rowB = b.ptr<float>(y - dy);
                for (int x = x0; x < x1; x += 3) {
                    const float* pa = rowA + x * 4;
                    const float* pb = rowB + (x - dx) * 4;
                    if (pa[3] > 0.95f && pb[3] > 0.95f &&
                        pa[0] > 0.03f && pa[0] < 0.92f && pb[0] > 0.03f && pb[0] < 0.92f &&
                        pa[1] > 0.03f && pa[1] < 0.92f && pb[1] > 0.03f && pb[1] < 0.92f) {
                        for (int c = 0; c < 3; ++c) { sA[c] += pa[c]; sB[c] += pb[c]; }
                        ++cnt;
                    }
                }
            }
            if (cnt > 60) {
                ratios.push_back({i, j, {
                    std::log(std::max(sA[0], 1e-4) / std::max(sB[0], 1e-4)),
                    std::log(std::max(sA[1], 1e-4) / std::max(sB[1], 1e-4)),
                    std::log(std::max(sA[2], 1e-4) / std::max(sB[2], 1e-4))
                }});
            }
        }
    }
    if (ratios.empty()) return gains;

    std::vector<std::array<double, 3>> logG(n, {0.0, 0.0, 0.0});
    for (int iter = 0; iter < 14; ++iter) {
        std::vector<std::array<double, 3>> acc(n, {0.0, 0.0, 0.0});
        std::vector<double> deg(n, 0.15);
        for (const auto& pr : ratios) {
            for (int c = 0; c < 3; ++c) {
                acc[pr.i][c] += logG[pr.j][c] - pr.lr[c];
                acc[pr.j][c] += logG[pr.i][c] + pr.lr[c];
            }
            deg[pr.i] += 1.0;
            deg[pr.j] += 1.0;
        }
        std::array<double, 3> mean{0.0, 0.0, 0.0};
        for (size_t i = 0; i < n; ++i) {
            for (int c = 0; c < 3; ++c) {
                logG[i][c] = acc[i][c] / deg[i];
                mean[c] += logG[i][c];
            }
        }
        for (int c = 0; c < 3; ++c) mean[c] /= static_cast<double>(n);
        for (size_t i = 0; i < n; ++i)
            for (int c = 0; c < 3; ++c) logG[i][c] -= mean[c];
    }

    for (size_t i = 0; i < n; ++i) {
        for (int c = 0; c < 3; ++c) {
            gains[i][c] = static_cast<float>(std::clamp(std::exp(logG[i][c]), 0.72, 1.38));
        }
    }
    return gains;
}

void boxBlur1Channel(std::vector<float>& buf, int w, int h, int radius) {
    if (radius <= 0 || w <= 1 || h <= 1) return;
    std::vector<float> tmp(static_cast<size_t>(w) * h);
    const int kSize = 2 * radius + 1;
    const float inv = 1.0f / static_cast<float>(kSize);
    for (int y = 0; y < h; ++y) {
        const float* src = buf.data() + static_cast<size_t>(y) * w;
        float* dst = tmp.data() + static_cast<size_t>(y) * w;
        float sum = 0.0f;
        for (int k = -radius; k <= radius; ++k) sum += src[std::clamp(k, 0, w - 1)];
        for (int x = 0; x < w; ++x) {
            dst[x] = sum * inv;
            sum += src[std::min(x + radius + 1, w - 1)] - src[std::max(x - radius, 0)];
        }
    }
    for (int x = 0; x < w; ++x) {
        float sum = 0.0f;
        for (int k = -radius; k <= radius; ++k) sum += tmp[static_cast<size_t>(std::clamp(k, 0, h - 1)) * w + x];
        for (int y = 0; y < h; ++y) {
            buf[static_cast<size_t>(y) * w + x] = sum * inv;
            sum += tmp[static_cast<size_t>(std::min(y + radius + 1, h - 1)) * w + x]
                 - tmp[static_cast<size_t>(std::max(y - radius, 0)) * w + x];
        }
    }
}

std::vector<float> gaussianBlurGray(const std::vector<float>& src, int w, int h, int radius) {
    std::vector<float> out = src;
    boxBlur1Channel(out, w, h, radius);
    boxBlur1Channel(out, w, h, radius);
    return out;
}

std::vector<float> gaussianBlurRGB(const std::vector<float>& src, int w, int h, int radius) {
    const size_t px = static_cast<size_t>(w) * h;
    std::vector<float> r(px), g(px), b(px);
    for (size_t i = 0; i < px; ++i) {
        r[i] = src[i * 3 + 0];
        g[i] = src[i * 3 + 1];
        b[i] = src[i * 3 + 2];
    }
    boxBlur1Channel(r, w, h, radius); boxBlur1Channel(r, w, h, radius);
    boxBlur1Channel(g, w, h, radius); boxBlur1Channel(g, w, h, radius);
    boxBlur1Channel(b, w, h, radius); boxBlur1Channel(b, w, h, radius);
    std::vector<float> out(px * 3);
    for (size_t i = 0; i < px; ++i) {
        out[i * 3 + 0] = r[i];
        out[i * 3 + 1] = g[i];
        out[i * 3 + 2] = b[i];
    }
    return out;
}

void bleedEdges(std::vector<float>& rgb, const std::vector<float>& valid, int w, int h, int passes) {
    std::vector<float> mask = valid;
    std::vector<float> nextRGB = rgb;
    std::vector<float> nextMask = mask;
    for (int pass = 0; pass < passes; ++pass) {
        bool changed = false;
        for (int y = 0; y < h; ++y) {
            for (int x = 0; x < w; ++x) {
                size_t i = static_cast<size_t>(y) * w + x;
                if (mask[i] > 0.5f) continue;
                float sr = 0.0f, sg = 0.0f, sb = 0.0f, c = 0.0f;
                auto addIf = [&](size_t j) {
                    if (mask[j] > 0.5f) {
                        sr += rgb[j * 3 + 0];
                        sg += rgb[j * 3 + 1];
                        sb += rgb[j * 3 + 2];
                        c += 1.0f;
                    }
                };
                if (x > 0) addIf(i - 1);
                if (x + 1 < w) addIf(i + 1);
                if (y > 0) addIf(i - w);
                if (y + 1 < h) addIf(i + w);
                if (c > 0.0f) {
                    nextRGB[i * 3 + 0] = sr / c;
                    nextRGB[i * 3 + 1] = sg / c;
                    nextRGB[i * 3 + 2] = sb / c;
                    nextMask[i] = 1.0f;
                    changed = true;
                }
            }
        }
        rgb.swap(nextRGB);
        mask.swap(nextMask);
        nextRGB = rgb;
        nextMask = mask;
        if (!changed) break;
    }
}

std::vector<float> downsampleGray(const std::vector<float>& src, int w, int h, int nw, int nh) {
    std::vector<float> out(static_cast<size_t>(nw) * nh);
    for (int y = 0; y < nh; ++y) {
        int sy0 = std::min(y * 2, h - 1), sy1 = std::min(y * 2 + 1, h - 1);
        for (int x = 0; x < nw; ++x) {
            int sx0 = std::min(x * 2, w - 1), sx1 = std::min(x * 2 + 1, w - 1);
            out[static_cast<size_t>(y) * nw + x] = 0.25f * (
                src[static_cast<size_t>(sy0) * w + sx0] + src[static_cast<size_t>(sy0) * w + sx1] +
                src[static_cast<size_t>(sy1) * w + sx0] + src[static_cast<size_t>(sy1) * w + sx1]);
        }
    }
    return out;
}

std::vector<float> downsampleRGB(const std::vector<float>& src, int w, int h, int nw, int nh) {
    std::vector<float> out(static_cast<size_t>(nw) * nh * 3);
    for (int y = 0; y < nh; ++y) {
        int sy0 = std::min(y * 2, h - 1), sy1 = std::min(y * 2 + 1, h - 1);
        for (int x = 0; x < nw; ++x) {
            int sx0 = std::min(x * 2, w - 1), sx1 = std::min(x * 2 + 1, w - 1);
            size_t i00 = (static_cast<size_t>(sy0) * w + sx0) * 3;
            size_t i10 = (static_cast<size_t>(sy0) * w + sx1) * 3;
            size_t i01 = (static_cast<size_t>(sy1) * w + sx0) * 3;
            size_t i11 = (static_cast<size_t>(sy1) * w + sx1) * 3;
            size_t o = (static_cast<size_t>(y) * nw + x) * 3;
            for (int c = 0; c < 3; ++c) {
                out[o + c] = 0.25f * (src[i00 + c] + src[i10 + c] + src[i01 + c] + src[i11 + c]);
            }
        }
    }
    return out;
}

std::vector<float> upsampleRGB(const std::vector<float>& src, int w, int h, int nw, int nh) {
    std::vector<float> out(static_cast<size_t>(nw) * nh * 3);
    float sxScale = static_cast<float>(std::max(w - 1, 1)) / static_cast<float>(std::max(nw - 1, 1));
    float syScale = static_cast<float>(std::max(h - 1, 1)) / static_cast<float>(std::max(nh - 1, 1));
    for (int y = 0; y < nh; ++y) {
        float fy = y * syScale;
        int y0 = std::min(static_cast<int>(fy), h - 1), y1 = std::min(y0 + 1, h - 1);
        float wy = fy - y0;
        for (int x = 0; x < nw; ++x) {
            float fx = x * sxScale;
            int x0 = std::min(static_cast<int>(fx), w - 1), x1 = std::min(x0 + 1, w - 1);
            float wx = fx - x0;
            size_t i00 = (static_cast<size_t>(y0) * w + x0) * 3;
            size_t i10 = (static_cast<size_t>(y0) * w + x1) * 3;
            size_t i01 = (static_cast<size_t>(y1) * w + x0) * 3;
            size_t i11 = (static_cast<size_t>(y1) * w + x1) * 3;
            size_t o = (static_cast<size_t>(y) * nw + x) * 3;
            float w00 = (1.0f - wx) * (1.0f - wy), w10 = wx * (1.0f - wy);
            float w01 = (1.0f - wx) * wy, w11 = wx * wy;
            for (int c = 0; c < 3; ++c) {
                out[o + c] = src[i00 + c] * w00 + src[i10 + c] * w10 + src[i01 + c] * w01 + src[i11 + c] * w11;
            }
        }
    }
    return out;
}

std::vector<float> multiBandBlend(const std::vector<BlendedFrame>& frames, int outW, int outH) {
    const size_t pxCount = static_cast<size_t>(outW) * outH;
    const size_t n = frames.size();

    std::vector<int16_t> owner(pxCount, -1);
    std::vector<float> bestDist(pxCount, std::numeric_limits<float>::max());
    std::vector<float> coverage(pxCount, 0.0f);

    for (size_t k = 0; k < n; ++k) {
        const auto& f = frames[k];
        float fcx = f.ox + f.w * 0.5f;
        float fcy = f.oy + f.h * 0.5f;
        float invW2 = 1.0f / std::max(f.w * f.w * 0.25f, 1.0f);
        float invH2 = 1.0f / std::max(f.h * f.h * 0.25f, 1.0f);
        for (int y = 0; y < f.h; ++y) {
            int gy = f.oy + y;
            if (gy < 0 || gy >= outH) continue;
            float dy = gy - fcy;
            float dy2 = dy * dy * invH2;
            size_t gRow = static_cast<size_t>(gy) * outW;
            size_t fRow = static_cast<size_t>(y) * f.w;
            for (int x = 0; x < f.w; ++x) {
                int gx = f.ox + x;
                if (gx < 0 || gx >= outW) continue;
                if (f.data[(fRow + x) * 4 + 3] <= 0.5f) continue;
                size_t gi = gRow + gx;
                coverage[gi] = 1.0f;
                float dx = gx - fcx;
                float dist = dx * dx * invW2 + dy2;
                if (dist < bestDist[gi]) {
                    bestDist[gi] = dist;
                    owner[gi] = static_cast<int16_t>(k);
                }
            }
        }
    }

    constexpr int kLevels = 4;
    struct Level {
        int w = 1, h = 1;
        std::vector<float> rgb;
        std::vector<float> wt;
    };
    std::vector<Level> acc(kLevels);
    for (int lv = 0; lv < kLevels; ++lv) {
        acc[lv].w = std::max(1, outW >> lv);
        acc[lv].h = std::max(1, outH >> lv);
        acc[lv].rgb.assign(static_cast<size_t>(acc[lv].w) * acc[lv].h * 3, 0.0f);
        acc[lv].wt.assign(static_cast<size_t>(acc[lv].w) * acc[lv].h, 0.0f);
    }

    for (size_t k = 0; k < n; ++k) {
        const auto& f = frames[k];
        constexpr int pad = 32;
        int rx0 = std::max(0, f.ox - pad);
        int ry0 = std::max(0, f.oy - pad);
        int rx1 = std::min(outW, f.ox + f.w + pad);
        int ry1 = std::min(outH, f.oy + f.h + pad);
        int rw = rx1 - rx0, rh = ry1 - ry0;
        if (rw <= 2 || rh <= 2) continue;

        std::vector<float> imgBuf(static_cast<size_t>(rw) * rh * 3, 0.0f);
        std::vector<float> maskBuf(static_cast<size_t>(rw) * rh, 0.0f);
        std::vector<float> validBuf(static_cast<size_t>(rw) * rh, 0.0f);

        for (int y = 0; y < rh; ++y) {
            int gy = ry0 + y;
            int fy = gy - f.oy;
            for (int x = 0; x < rw; ++x) {
                int gx = rx0 + x;
                int fx = gx - f.ox;
                size_t li = static_cast<size_t>(y) * rw + x;
                if (fx >= 0 && fx < f.w && fy >= 0 && fy < f.h) {
                    size_t fi = (static_cast<size_t>(fy) * f.w + fx) * 4;
                    if (f.data[fi + 3] > 0.5f) {
                        imgBuf[li * 3 + 0] = f.data[fi + 0];
                        imgBuf[li * 3 + 1] = f.data[fi + 1];
                        imgBuf[li * 3 + 2] = f.data[fi + 2];
                        validBuf[li] = 1.0f;
                        maskBuf[li] = (owner[static_cast<size_t>(gy) * outW + gx] == static_cast<int16_t>(k)) ? 1.0f : 0.0f;
                    }
                }
            }
        }
        bleedEdges(imgBuf, validBuf, rw, rh, 16);

        std::vector<float> curImg = std::move(imgBuf);
        std::vector<float> curMask = std::move(maskBuf);
        std::vector<float> curValid = std::move(validBuf);
        int cw = rw, ch = rh;

        for (int lv = 0; lv < kLevels; ++lv) {
            auto blurredImg = gaussianBlurRGB(curImg, cw, ch, lv == 0 ? 3 : 5);
            auto blurredMask = gaussianBlurGray(curMask, cw, ch, lv == 0 ? 3 : 7);

            std::vector<float> band(curImg.size());
            if (lv == kLevels - 1) {
                band = curImg;
            } else {
                for (size_t i = 0; i < curImg.size(); ++i) band[i] = curImg[i] - blurredImg[i];
            }

            int gScale = 1 << lv;
            int gox = rx0 / gScale, goy = ry0 / gScale;
            int lw = acc[lv].w, lh = acc[lv].h;
            for (int y = 0; y < ch; ++y) {
                int gy = goy + y;
                if (gy < 0 || gy >= lh) continue;
                for (int x = 0; x < cw; ++x) {
                    int gx = gox + x;
                    if (gx < 0 || gx >= lw) continue;
                    size_t li = static_cast<size_t>(y) * cw + x;
                    float wVal = blurredMask[li] * curValid[li];
                    if (wVal <= 1e-5f) continue;
                    size_t gi = static_cast<size_t>(gy) * lw + gx;
                    acc[lv].rgb[gi * 3 + 0] += band[li * 3 + 0] * wVal;
                    acc[lv].rgb[gi * 3 + 1] += band[li * 3 + 1] * wVal;
                    acc[lv].rgb[gi * 3 + 2] += band[li * 3 + 2] * wVal;
                    acc[lv].wt[gi] += wVal;
                }
            }

            if (lv < kLevels - 1) {
                int nw = std::max(1, cw / 2), nh = std::max(1, ch / 2);
                curImg = downsampleRGB(blurredImg, cw, ch, nw, nh);
                curMask = downsampleGray(blurredMask, cw, ch, nw, nh);
                curValid = downsampleGray(curValid, cw, ch, nw, nh);
                cw = nw; ch = nh;
            }
        }
    }

    std::vector<float> recon;
    for (int lv = kLevels - 1; lv >= 0; --lv) {
        int lw = acc[lv].w, lh = acc[lv].h;
        std::vector<float> band(static_cast<size_t>(lw) * lh * 3, 0.0f);
        for (size_t i = 0; i < static_cast<size_t>(lw) * lh; ++i) {
            float wt = acc[lv].wt[i];
            if (wt > 1e-5f) {
                band[i * 3 + 0] = acc[lv].rgb[i * 3 + 0] / wt;
                band[i * 3 + 1] = acc[lv].rgb[i * 3 + 1] / wt;
                band[i * 3 + 2] = acc[lv].rgb[i * 3 + 2] / wt;
            }
        }
        if (recon.empty()) {
            recon = std::move(band);
        } else {
            auto up = upsampleRGB(recon, acc[lv + 1].w, acc[lv + 1].h, lw, lh);
            for (size_t i = 0; i < band.size(); ++i) band[i] += up[i];
            recon = std::move(band);
        }
    }

    std::vector<float> rgba(pxCount * 4, 0.0f);
    for (size_t i = 0; i < pxCount; ++i) {
        if (coverage[i] > 0.5f) {
            rgba[i * 4 + 0] = std::clamp(recon[i * 3 + 0], 0.0f, 1.0f);
            rgba[i * 4 + 1] = std::clamp(recon[i * 3 + 1], 0.0f, 1.0f);
            rgba[i * 4 + 2] = std::clamp(recon[i * 3 + 2], 0.0f, 1.0f);
            rgba[i * 4 + 3] = 1.0f;
        }
    }
    return rgba;
}

bool largestValidRect(const std::vector<float>& rgba, int w, int h, int& rx, int& ry, int& rw, int& rh) {
    int step = std::max(1, std::max(w, h) / 512);
    int sw = std::max(2, w / step), sh = std::max(2, h / step);
    std::vector<int> heights(sw, 0);
    int bestArea = 0;
    int bx = 0, by = 0, bw = sw, bh = sh;

    for (int y = 0; y < sh; ++y) {
        int gy0 = y * step, gy1 = std::min(h, gy0 + step);
        for (int x = 0; x < sw; ++x) {
            int gx0 = x * step, gx1 = std::min(w, gx0 + step);
            bool ok = true;
            for (int py = gy0; py < gy1 && ok; ++py) {
                for (int px = gx0; px < gx1; ++px) {
                    if (rgba[(static_cast<size_t>(py) * w + px) * 4 + 3] < 0.99f) { ok = false; break; }
                }
            }
            heights[x] = ok ? (heights[x] + 1) : 0;
        }
        std::vector<int> st;
        for (int i = 0; i <= sw; ++i) {
            int curH = (i < sw) ? heights[i] : 0;
            while (!st.empty() && heights[st.back()] > curH) {
                int top = st.back();
                st.pop_back();
                int rectH = heights[top];
                int left = st.empty() ? 0 : (st.back() + 1);
                int rectW = i - left;
                int area = rectW * rectH;
                if (area > bestArea) {
                    bestArea = area;
                    bx = left; by = y - rectH + 1; bw = rectW; bh = rectH;
                }
            }
            st.push_back(i);
        }
    }
    if (bestArea <= 16) return false;
    rx = std::clamp(bx * step + 1, 0, std::max(0, w - 2));
    ry = std::clamp(by * step + 1, 0, std::max(0, h - 2));
    rw = std::clamp(bw * step - 2, 2, w - rx);
    rh = std::clamp(bh * step - 2, 2, h - ry);
    return true;
}

} // namespace

bool PanoramaEngine::stitchFrames(const std::vector<std::vector<float>>& framesRgbaLinear,
                                  const std::vector<std::pair<int, int>>& frameSizes,
                                  const std::vector<double>& focal35Samples,
                                  PanoramaProjection projection,
                                  bool autoCrop,
                                  PanoramaStitchResult& outResult,
                                  std::string& outError) {
    if (framesRgbaLinear.size() < 2 || framesRgbaLinear.size() != frameSizes.size()) {
        outError = "Panorama stitching requires at least two valid frames";
        return false;
    }

    const int frameW = frameSizes[0].first;
    const int frameH = frameSizes[0].second;
    if (frameW <= 32 || frameH <= 32) {
        outError = "Frame dimensions too small for panorama stitching";
        return false;
    }

    // Convert linear RGBA inputs to perceptual sRGB [0,1] matching upstream Core Image sRGB working buffers
    std::vector<cv::Mat> frames0;
    frames0.reserve(framesRgbaLinear.size());
    for (size_t i = 0; i < framesRgbaLinear.size(); ++i) {
        int fw = frameSizes[i].first, fh = frameSizes[i].second;
        if (fw <= 32 || fh <= 32 || framesRgbaLinear[i].size() < static_cast<size_t>(fw) * fh * 4ULL) continue;
        cv::Mat perc(fh, fw, CV_32FC4);
        const float* src = framesRgbaLinear[i].data();
        for (int y = 0; y < fh; ++y) {
            float* dst = perc.ptr<float>(y);
            const float* s = src + static_cast<size_t>(y) * fw * 4;
            for (int x = 0; x < fw; ++x) {
                dst[x * 4 + 0] = linearToSrgb1(s[x * 4 + 0]);
                dst[x * 4 + 1] = linearToSrgb1(s[x * 4 + 1]);
                dst[x * 4 + 2] = linearToSrgb1(s[x * 4 + 2]);
                dst[x * 4 + 3] = std::clamp(s[x * 4 + 3], 0.0f, 1.0f);
            }
        }
        frames0.push_back(centerFitRgba(perc, cv::Size(frameW, frameH)));
    }
    if (frames0.size() < 2) {
        outError = "Fewer than two usable frames";
        return false;
    }

    double focal35 = 35.0;
    if (!focal35Samples.empty()) {
        auto sortedF = focal35Samples;
        std::sort(sortedF.begin(), sortedF.end());
        focal35 = sortedF[sortedF.size() / 2];
    }
    const double focalPx = static_cast<double>(std::max(frameW, frameH)) * std::clamp(focal35, 12.0, 300.0) / 36.0;

    // Step 1: Projection warp
    std::vector<cv::Mat> projected;
    projected.reserve(frames0.size());
    for (const auto& f : frames0) {
        if (projection == PanoramaProjection::Planar) {
            projected.push_back(f);
        } else {
            projected.push_back(warpProjection(f, focalPx, projection == PanoramaProjection::Spherical));
        }
    }

    // Step 2: Coarse-to-fine all-pairs NCC
    const double coarseScale = std::min(1.0, 240.0 / std::max(frameW, frameH));
    const double fineScale = std::min(1.0, 768.0 / std::max(frameW, frameH));
    const size_t n = projected.size();
    std::vector<GrayProxy> coarseP, fineP;
    coarseP.reserve(n); fineP.reserve(n);
    for (const auto& f : projected) {
        coarseP.push_back(makeGrayProxy(f, coarseScale));
        fineP.push_back(makeGrayProxy(f, fineScale));
    }

    std::vector<PairMatch> edges;
    for (size_t i = 0; i < n; ++i) {
        for (size_t j = i + 1; j < n; ++j) {
            double dx = 0.0, dy = 0.0, ncc = -1.0;
            if (matchPair(coarseP[i], coarseP[j], fineP[i], fineP[j], fineScale / coarseScale, dx, dy, ncc) &&
                ncc >= 0.42) {
                edges.push_back({static_cast<int>(i), static_cast<int>(j), dx, dy, ncc});
            }
        }
    }
    if (edges.empty()) {
        outError = "No overlapping panorama frame pairs could be matched";
        return false;
    }

    // Step 3: Kruskal MST + largest connected component + BFS global chain
    std::sort(edges.begin(), edges.end(), [](const PairMatch& a, const PairMatch& b) { return a.ncc > b.ncc; });
    std::vector<int> parent(n);
    std::iota(parent.begin(), parent.end(), 0);
    auto findRoot = [&](int x) {
        int r = x;
        while (parent[r] != r) r = parent[r];
        while (parent[x] != r) { int nx = parent[x]; parent[x] = r; x = nx; }
        return r;
    };

    struct Adj { int to; double dx, dy; };
    std::vector<std::vector<Adj>> adj(n);
    for (const auto& e : edges) {
        int ri = findRoot(e.i), rj = findRoot(e.j);
        if (ri != rj) {
            parent[ri] = rj;
            adj[e.i].push_back({e.j, e.dx, e.dy});
            adj[e.j].push_back({e.i, -e.dx, -e.dy});
        }
    }

    std::unordered_map<int, std::vector<int>> comps;
    for (size_t i = 0; i < n; ++i) comps[findRoot(static_cast<int>(i))].push_back(static_cast<int>(i));
    std::vector<int> bestComp;
    for (auto& [k, grp] : comps) {
        if (grp.size() > bestComp.size()) bestComp = grp;
    }
    if (bestComp.size() < 2) {
        outError = "Fewer than two connected frames for panorama stitching";
        return false;
    }
    std::sort(bestComp.begin(), bestComp.end());
    int root = bestComp[bestComp.size() / 2];

    std::unordered_map<int, std::pair<double, double>> globalPos;
    globalPos[root] = {0.0, 0.0};
    std::queue<int> q;
    q.push(root);
    while (!q.empty()) {
        int u = q.front();
        q.pop();
        auto pu = globalPos[u];
        for (const auto& nb : adj[u]) {
            if (!globalPos.count(nb.to)) {
                globalPos[nb.to] = {pu.first + nb.dx, pu.second + nb.dy};
                q.push(nb.to);
            }
        }
    }

    std::vector<int> usedIndices = bestComp;
    std::sort(usedIndices.begin(), usedIndices.end(), [&](int a, int b) {
        return globalPos[a].first < globalPos[b].first;
    });
    const int droppedFrames = static_cast<int>(n - usedIndices.size());

    const double invScale = 1.0 / fineScale;
    struct OffsetItem { int idx, ox, oy; };
    std::vector<OffsetItem> offsets;
    offsets.reserve(usedIndices.size());
    int minOX = std::numeric_limits<int>::max(), minOY = std::numeric_limits<int>::max();
    for (int idx : usedIndices) {
        int ox = static_cast<int>(std::lround(globalPos[idx].first * invScale));
        int oy = static_cast<int>(std::lround(globalPos[idx].second * invScale));
        minOX = std::min(minOX, ox);
        minOY = std::min(minOY, oy);
        offsets.push_back({idx, ox, oy});
    }
    int canvasW = frameW, canvasH = frameH;
    for (auto& it : offsets) {
        it.ox -= minOX;
        it.oy -= minOY;
        canvasW = std::max(canvasW, it.ox + frameW);
        canvasH = std::max(canvasH, it.oy + frameH);
    }

    constexpr double kMaxPanoramaEdge = 16384.0;
    const double outScale = std::min(1.0, kMaxPanoramaEdge / std::max(canvasW, canvasH));
    const int outW = std::max(2, static_cast<int>(std::lround(canvasW * outScale)));
    const int outH = std::max(2, static_cast<int>(std::lround(canvasH * outScale)));
    const int scaledFW = std::max(2, static_cast<int>(std::lround(frameW * outScale)));
    const int scaledFH = std::max(2, static_cast<int>(std::lround(frameH * outScale)));

    // Step 4: Exposure gain equalization
    std::vector<cv::Mat> usedMats;
    std::vector<std::pair<int, int>> proxyOffsets;
    usedMats.reserve(offsets.size());
    proxyOffsets.reserve(offsets.size());
    for (const auto& it : offsets) {
        usedMats.push_back(projected[it.idx]);
        proxyOffsets.emplace_back(static_cast<int>(std::lround(it.ox * fineScale)),
                                  static_cast<int>(std::lround(it.oy * fineScale)));
    }
    auto gains = computeExposureGains(usedMats, proxyOffsets, fineScale);

    // Step 5: Multi-band 4-level Laplacian pyramid blending
    std::vector<BlendedFrame> blendFrames;
    blendFrames.reserve(offsets.size());
    for (size_t k = 0; k < offsets.size(); ++k) {
        cv::Mat m = projected[offsets[k].idx];
        if (m.cols != scaledFW || m.rows != scaledFH) {
            cv::resize(m, m, cv::Size(scaledFW, scaledFH), 0, 0, cv::INTER_AREA);
        } else {
            m = m.clone();
        }
        const auto& g = gains[k];
        std::vector<float> buf(static_cast<size_t>(scaledFW) * scaledFH * 4);
        for (int y = 0; y < scaledFH; ++y) {
            const float* row = m.ptr<float>(y);
            float* dst = buf.data() + static_cast<size_t>(y) * scaledFW * 4;
            for (int x = 0; x < scaledFW; ++x) {
                float a = row[x * 4 + 3];
                if (a > 0.01f) {
                    dst[x * 4 + 0] = row[x * 4 + 0] * g[0];
                    dst[x * 4 + 1] = row[x * 4 + 1] * g[1];
                    dst[x * 4 + 2] = row[x * 4 + 2] * g[2];
                    dst[x * 4 + 3] = a;
                } else {
                    dst[x * 4 + 0] = dst[x * 4 + 1] = dst[x * 4 + 2] = dst[x * 4 + 3] = 0.0f;
                }
            }
        }
        blendFrames.push_back({
            static_cast<int>(std::lround(offsets[k].ox * outScale)),
            static_cast<int>(std::lround(offsets[k].oy * outScale)),
            scaledFW, scaledFH, std::move(buf)
        });
    }

    auto stitchedPerc = multiBandBlend(blendFrames, outW, outH);

    // Step 6: Auto largest valid inscribed rect crop
    int cropX = 0, cropY = 0, cropW = outW, cropH = outH;
    if (autoCrop) {
        int rx = 0, ry = 0, rw = 0, rh = 0;
        if (largestValidRect(stitchedPerc, outW, outH, rx, ry, rw, rh)) {
            cropX = rx; cropY = ry; cropW = rw; cropH = rh;
        }
    }

    outResult.width = cropW;
    outResult.height = cropH;
    outResult.usedFrames = static_cast<int>(usedIndices.size());
    outResult.droppedFrames = droppedFrames;
    outResult.rgbaLinear.resize(static_cast<size_t>(cropW) * cropH * 4ULL);
    for (int y = 0; y < cropH; ++y) {
        int sy = cropY + y;
        for (int x = 0; x < cropW; ++x) {
            int sx = cropX + x;
            size_t sOff = (static_cast<size_t>(sy) * outW + sx) * 4ULL;
            size_t dOff = (static_cast<size_t>(y) * cropW + x) * 4ULL;
            outResult.rgbaLinear[dOff + 0] = srgbToLinear1(stitchedPerc[sOff + 0]);
            outResult.rgbaLinear[dOff + 1] = srgbToLinear1(stitchedPerc[sOff + 1]);
            outResult.rgbaLinear[dOff + 2] = srgbToLinear1(stitchedPerc[sOff + 2]);
            outResult.rgbaLinear[dOff + 3] = 1.0f;
        }
    }
    return true;
}

bool PanoramaEngine::stitchFiles(const std::vector<std::string>& sourcePaths,
                                 const std::string& destinationPath,
                                 PanoramaProjection projection,
                                 bool autoCrop,
                                 int& outUsedFrames,
                                 int& outDroppedFrames,
                                 std::string& outError) {
    outUsedFrames = 0;
    outDroppedFrames = 0;
    if (sourcePaths.size() < 2) {
        outError = "Choose at least two source photos for panorama stitching";
        return false;
    }

    const fs::path dstPath(std::u8string_view(reinterpret_cast<const char8_t*>(destinationPath.data()), destinationPath.size()));
    std::vector<std::vector<float>> frames;
    std::vector<std::pair<int, int>> sizes;
    std::vector<double> focals;
    frames.reserve(sourcePaths.size());
    sizes.reserve(sourcePaths.size());

    for (const auto& p : sourcePaths) {
        fs::path srcPath(std::u8string_view(reinterpret_cast<const char8_t*>(p.data()), p.size()));
        std::error_code ec;
        if (fs::equivalent(srcPath, dstPath, ec)) {
            outError = "Choose a different destination path from the source photos";
            return false;
        }
        io::DecodedImage decoded;
        std::string decErr;
        if (!io::decodeImageFile(p, true, 5, decoded, decErr) || decoded.width <= 32 || decoded.height <= 32) {
            continue;
        }
        frames.push_back(std::move(decoded.rgbaLinear));
        sizes.emplace_back(decoded.width, decoded.height);
        if (decoded.focalLengthMm > 5.0f) focals.push_back(static_cast<double>(decoded.focalLengthMm));
    }

    PanoramaStitchResult res;
    if (!stitchFrames(frames, sizes, focals, projection, autoCrop, res, outError)) {
        return false;
    }
    outUsedFrames = res.usedFrames;
    outDroppedFrames = res.droppedFrames;

    io::ImageExportOptions expOpt;
    expOpt.depth = 16;
    expOpt.keepAlpha = false;
    return io::encodeImageFile(destinationPath, "", res.width, res.height, res.rgbaLinear, expOpt, outError);
}

} // namespace phos::core

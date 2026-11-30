#include "core/guided_upright.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cmath>
#include <limits>

namespace phos::core {

namespace {

struct Vec2 {
    double x = 0.0, y = 0.0;
    Vec2 operator+(const Vec2& o) const { return {x + o.x, y + o.y}; }
    Vec2 operator-(const Vec2& o) const { return {x - o.x, y - o.y}; }
    Vec2 operator*(double s) const { return {x * s, y * s}; }
    Vec2 operator/(double s) const { return {x / s, y / s}; }
    Vec2 operator-() const { return {-x, -y}; }
    double length() const { return std::hypot(x, y); }
};

struct Vec3 {
    double x = 0.0, y = 0.0, z = 0.0;
};

Vec3 cross3(const Vec3& a, const Vec3& b) {
    return {
        a.y * b.z - a.z * b.y,
        a.z * b.x - a.x * b.z,
        a.x * b.y - a.y * b.x
    };
}

struct Mat3 {
    std::array<double, 9> m{1, 0, 0, 0, 1, 0, 0, 0, 1};

    double operator()(int r, int c) const { return m[static_cast<size_t>(r) * 3 + c]; }
    double& operator()(int r, int c) { return m[static_cast<size_t>(r) * 3 + c]; }

    Mat3 operator*(const Mat3& b) const {
        Mat3 out{};
        for (int r = 0; r < 3; ++r) {
            for (int c = 0; c < 3; ++c) {
                out(r, c) = (*this)(r, 0) * b(0, c) + (*this)(r, 1) * b(1, c) + (*this)(r, 2) * b(2, c);
            }
        }
        return out;
    }

    Vec3 operator*(const Vec3& v) const {
        return {
            m[0] * v.x + m[1] * v.y + m[2] * v.z,
            m[3] * v.x + m[4] * v.y + m[5] * v.z,
            m[6] * v.x + m[7] * v.y + m[8] * v.z
        };
    }

    double determinant() const {
        return m[0] * (m[4] * m[8] - m[5] * m[7])
             - m[1] * (m[3] * m[8] - m[5] * m[6])
             + m[2] * (m[3] * m[7] - m[4] * m[6]);
    }

    std::optional<Mat3> inverse() const {
        double det = determinant();
        if (!std::isfinite(det) || std::abs(det) <= 1e-12) return std::nullopt;
        double inv = 1.0 / det;
        Mat3 r{};
        r.m[0] = (m[4] * m[8] - m[5] * m[7]) * inv;
        r.m[1] = (m[2] * m[7] - m[1] * m[8]) * inv;
        r.m[2] = (m[1] * m[5] - m[2] * m[4]) * inv;
        r.m[3] = (m[5] * m[6] - m[3] * m[8]) * inv;
        r.m[4] = (m[0] * m[8] - m[2] * m[6]) * inv;
        r.m[5] = (m[2] * m[3] - m[0] * m[5]) * inv;
        r.m[6] = (m[3] * m[7] - m[4] * m[6]) * inv;
        r.m[7] = (m[1] * m[6] - m[0] * m[7]) * inv;
        r.m[8] = (m[0] * m[4] - m[1] * m[3]) * inv;
        return r;
    }
};

Vec2 applyH(const Mat3& M, const Vec2& p) {
    Vec3 q = M * Vec3{p.x, p.y, 1.0};
    return {q.x / q.z, q.y / q.z};
}

struct Seg {
    Vec2 a;
    Vec2 b;
    Vec2 mid() const { return (a + b) * 0.5; }
    Vec2 dir() const { return b - a; }
    double len() const { return (b - a).length(); }
    bool isHorizontal() const { auto d = dir(); return std::abs(d.x) >= std::abs(d.y); }
    Vec3 line() const { return cross3({a.x, a.y, 1.0}, {b.x, b.y, 1.0}); }
};

std::optional<Vec3> vanishingPoint(const Seg& s1, const Seg& s2) {
    Vec3 vp = cross3(s1.line(), s2.line());
    double n = std::hypot(vp.x, vp.y);
    if (n <= 1e-9) return std::nullopt;
    if (std::abs(vp.z) / n < 1e-6) return std::nullopt;
    return vp;
}

std::pair<double, double> singleVPProjection(const Vec3& vp) {
    double denom = vp.x * vp.x + vp.y * vp.y;
    if (denom <= 1e-12) return {0.0, 0.0};
    return {-vp.z * vp.x / denom, -vp.z * vp.y / denom};
}

double quadArea(const std::array<Vec2, 4>& pts) {
    double sum = 0.0;
    for (int i = 0; i < 4; ++i) {
        const auto& p = pts[i];
        const auto& q = pts[(i + 1) % 4];
        sum += p.x * q.y - q.x * p.y;
    }
    return sum * 0.5;
}

bool isValidConvexQuad(const std::array<Vec2, 4>& pts) {
    double sign = 0.0;
    for (int i = 0; i < 4; ++i) {
        const auto& a = pts[i];
        const auto& b = pts[(i + 1) % 4];
        const auto& c = pts[(i + 2) % 4];
        double cr = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x);
        if (std::abs(cr) < 1e-6) return false;
        if (sign == 0.0) sign = cr;
        else if (sign * cr < 0.0) return false;
    }
    return true;
}

struct RectD {
    double x = 0.0, y = 0.0, w = 0.0, h = 0.0;
};

std::optional<RectD> largestInscribedRect(const std::array<Vec2, 4>& quad) {
    double yMin = std::min({quad[0].y, quad[1].y, quad[2].y, quad[3].y});
    double yMax = std::max({quad[0].y, quad[1].y, quad[2].y, quad[3].y});
    if (yMax - yMin <= 4.0) return std::nullopt;

    auto xSpan = [&](double y) -> std::optional<std::pair<double, double>> {
        std::vector<double> xs;
        xs.reserve(8);
        for (int i = 0; i < 4; ++i) {
            const auto& p = quad[i];
            const auto& q = quad[(i + 1) % 4];
            if ((p.y <= y && q.y >= y) || (q.y <= y && p.y >= y)) {
                double dy = q.y - p.y;
                if (std::abs(dy) < 1e-9) {
                    xs.push_back(p.x);
                    xs.push_back(q.x);
                } else {
                    double t = (y - p.y) / dy;
                    if (t >= -1e-6 && t <= 1.0 + 1e-6) {
                        xs.push_back(p.x + t * (q.x - p.x));
                    }
                }
            }
        }
        if (xs.empty()) return std::nullopt;
        auto [mnIt, mxIt] = std::minmax_element(xs.begin(), xs.end());
        if (*mxIt <= *mnIt + 1.0) return std::nullopt;
        return std::make_pair(*mnIt, *mxIt);
    };

    const int steps = 80;
    std::vector<double> ys;
    std::vector<std::pair<double, double>> spans;
    ys.reserve(steps);
    spans.reserve(steps);
    for (int i = 1; i < steps; ++i) {
        double y = yMin + (yMax - yMin) * static_cast<double>(i) / static_cast<double>(steps);
        if (auto sp = xSpan(y)) {
            ys.push_back(y);
            spans.push_back(*sp);
        }
    }
    if (ys.size() < 2) return std::nullopt;

    double bestArea = 0.0;
    std::optional<RectD> bestRect;
    for (size_t i = 0; i + 1 < ys.size(); ++i) {
        double curL = spans[i].first;
        double curR = spans[i].second;
        for (size_t j = i + 1; j < ys.size(); ++j) {
            curL = std::max(curL, spans[j].first);
            curR = std::min(curR, spans[j].second);
            double w = curR - curL;
            if (w <= 1.0) break;
            double h = ys[j] - ys[i];
            double area = w * h;
            if (area > bestArea) {
                bestArea = area;
                double pad = std::min(1.0, std::min(w, h) * 0.02);
                bestRect = RectD{curL + pad, ys[i] + pad, std::max(1.0, w - pad * 2.0), std::max(1.0, h - pad * 2.0)};
            }
        }
    }
    return bestRect;
}

} // namespace

std::array<double, 2> UprightSolution::mapSourceNormalizedToOutput(double nx, double ny) const {
    double sx = nx * sourceWidth;
    double sy = ny * sourceHeight;
    double qx = homography[0] * sx + homography[1] * sy + homography[2];
    double qy = homography[3] * sx + homography[4] * sy + homography[5];
    double qz = homography[6] * sx + homography[7] * sy + homography[8];
    if (std::abs(qz) <= 1e-8) return {nx, ny};
    return {(qx / qz) / std::max(outputWidth, 1.0), (qy / qz) / std::max(outputHeight, 1.0)};
}

std::array<double, 2> UprightSolution::mapOutputNormalizedToSource(double nx, double ny) const {
    double ox = nx * outputWidth;
    double oy = ny * outputHeight;
    double qx = inverseHomography[0] * ox + inverseHomography[1] * oy + inverseHomography[2];
    double qy = inverseHomography[3] * ox + inverseHomography[4] * oy + inverseHomography[5];
    double qz = inverseHomography[6] * ox + inverseHomography[7] * oy + inverseHomography[8];
    if (std::abs(qz) <= 1e-8) return {nx, ny};
    return {
        std::clamp((qx / qz) / std::max(sourceWidth, 1.0), 0.0, 1.0),
        std::clamp((qy / qz) / std::max(sourceHeight, 1.0), 0.0, 1.0)
    };
}

std::optional<UprightSolution> GuidedUprightEngine::solve(const std::vector<UprightGuide>& guides,
                                                          double width, double height,
                                                          bool constrainCrop) {
    if (width <= 8.0 || height <= 8.0 || guides.size() < 2) return std::nullopt;
    const double cx = width * 0.5;
    const double cy = height * 0.5;
    const double minLen = std::max(8.0, std::min(width, height) * 0.025);

    std::vector<Seg> verticals;
    std::vector<Seg> horizontals;
    const size_t limit = std::min<size_t>(guides.size(), 4);
    for (size_t i = 0; i < limit; ++i) {
        const auto& g = guides[i];
        Seg seg{{g.x0 * width - cx, g.y0 * height - cy}, {g.x1 * width - cx, g.y1 * height - cy}};
        if (seg.len() < minLen) continue;
        if (seg.isHorizontal()) {
            horizontals.push_back(seg.a.x <= seg.b.x ? seg : Seg{seg.b, seg.a});
        } else {
            verticals.push_back(seg.a.y <= seg.b.y ? seg : Seg{seg.b, seg.a});
        }
    }

    if (verticals.size() > 2) {
        std::sort(verticals.begin(), verticals.end(), [](const Seg& a, const Seg& b) { return a.mid().x < b.mid().x; });
        verticals = {verticals.front(), verticals.back()};
    }
    if (horizontals.size() > 2) {
        std::sort(horizontals.begin(), horizontals.end(), [](const Seg& a, const Seg& b) { return a.mid().y < b.mid().y; });
        horizontals = {horizontals.front(), horizontals.back()};
    }
    if (verticals.size() + horizontals.size() < 2) return std::nullopt;

    // Step 1: Line at infinity l = (l1, l2, 1)^T
    double l1 = 0.0, l2 = 0.0;
    auto vVP = (verticals.size() == 2) ? vanishingPoint(verticals[0], verticals[1]) : std::nullopt;
    auto hVP = (horizontals.size() == 2) ? vanishingPoint(horizontals[0], horizontals[1]) : std::nullopt;

    if (vVP && hVP) {
        double det = vVP->x * hVP->y - vVP->y * hVP->x;
        if (std::abs(det) > 1e-10) {
            l1 = (-vVP->z * hVP->y + vVP->y * hVP->z) / det;
            l2 = (-vVP->x * hVP->z + vVP->z * hVP->x) / det;
        } else {
            std::tie(l1, l2) = singleVPProjection(*vVP);
        }
    } else if (vVP) {
        std::tie(l1, l2) = singleVPProjection(*vVP);
    } else if (hVP) {
        std::tie(l1, l2) = singleVPProjection(*hVP);
    }

    // Safety damping: minDenom >= 0.30 across all 4 corners
    const std::array<Vec2, 4> cornersCentered = {
        Vec2{-cx,  cy}, // TL
        Vec2{ cx,  cy}, // TR
        Vec2{ cx, -cy}, // BR
        Vec2{-cx, -cy}  // BL
    };
    double minDenom = 1.0;
    for (const auto& c : cornersCentered) {
        minDenom = std::min(minDenom, l1 * c.x + l2 * c.y + 1.0);
    }
    if (minDenom < 0.30) {
        double maxNeg = 1.0 - minDenom;
        if (maxNeg > 1e-9) {
            double damp = 0.70 / maxNeg;
            l1 *= damp;
            l2 *= damp;
        }
    }

    Mat3 Hproj{{1.0, 0.0, 0.0,
                0.0, 1.0, 0.0,
                l1,  l2,  1.0}};

    // Step 2: Affine alignment (verticals -> (0, 1), horizontals -> (1, 0))
    Vec2 avgV{0.0, 0.0};
    for (const auto& s : verticals) {
        Vec2 d = applyH(Hproj, s.b) - applyH(Hproj, s.a);
        double norm = d.length();
        if (norm > 1e-6) {
            Vec2 u = d / norm;
            avgV = avgV + (u.y >= 0.0 ? u : -u);
        }
    }
    Vec2 avgH{0.0, 0.0};
    for (const auto& s : horizontals) {
        Vec2 d = applyH(Hproj, s.b) - applyH(Hproj, s.a);
        double norm = d.length();
        if (norm > 1e-6) {
            Vec2 u = d / norm;
            avgH = avgH + (u.x >= 0.0 ? u : -u);
        }
    }

    double a00 = 1.0, a01 = 0.0, a10 = 0.0, a11 = 1.0;
    const bool hasV = avgV.length() > 1e-6;
    const bool hasH = avgH.length() > 1e-6;
    if (hasV && hasH) {
        Vec2 ev = avgV / avgV.length();
        Vec2 eh = avgH / avgH.length();
        double det = eh.x * ev.y - ev.x * eh.y;
        if (std::abs(det) > 0.25) {
            double sign = det > 0.0 ? 1.0 : -1.0;
            double sDet = std::sqrt(std::abs(det)) * sign / det;
            a00 =  ev.y * sDet;
            a01 = -ev.x * sDet;
            a10 = -eh.y * sDet;
            a11 =  eh.x * sDet;
            if (a00 * a11 - a01 * a10 < 0.0) {
                a00 = -a00;
                a01 = -a01;
            }
        }
    } else if (hasV) {
        Vec2 ev = avgV / avgV.length();
        double theta = std::atan2(ev.x, ev.y);
        double c = std::cos(theta), s = std::sin(theta);
        a00 = c; a01 = -s; a10 = s; a11 = c;
    } else if (hasH) {
        Vec2 eh = avgH / avgH.length();
        double theta = -std::atan2(eh.y, eh.x);
        double c = std::cos(theta), s = std::sin(theta);
        a00 = c; a01 = -s; a10 = s; a11 = c;
    }

    Mat3 Haff{{a00, a01, 0.0,
               a10, a11, 0.0,
               0.0, 0.0, 1.0}};
    Mat3 Hcenter = Haff * Hproj;

    // Step 3: Preserve reasonable scale & validate convexity
    std::array<Vec2, 4> rawCorners;
    for (int i = 0; i < 4; ++i) {
        rawCorners[i] = applyH(Hcenter, cornersCentered[i]);
        if (!std::isfinite(rawCorners[i].x) || !std::isfinite(rawCorners[i].y)) return std::nullopt;
    }
    if (!isValidConvexQuad(rawCorners)) return std::nullopt;

    double areaAfter = std::abs(quadArea(rawCorners));
    double areaBefore = width * height;
    if (areaAfter <= 1e-3) return std::nullopt;
    double scale = std::clamp(std::sqrt(areaBefore / areaAfter), 0.35, 2.5);

    Mat3 Hscale{{scale, 0.0, 0.0,
                 0.0, scale, 0.0,
                 0.0, 0.0,   1.0}};
    Mat3 TtoCenter{{1.0, 0.0, -cx,
                    0.0, 1.0, -cy,
                    0.0, 0.0, 1.0}};
    Mat3 Hraw = Hscale * Hcenter * TtoCenter;

    const std::array<Vec2, 4> srcPts = {
        Vec2{0.0,   height}, // TL (Y-up)
        Vec2{width, height}, // TR
        Vec2{width, 0.0},    // BR
        Vec2{0.0,   0.0}     // BL
    };
    std::array<Vec2, 4> warpedUnshifted;
    double minX = std::numeric_limits<double>::infinity();
    double minY = std::numeric_limits<double>::infinity();
    double maxX = -std::numeric_limits<double>::infinity();
    double maxY = -std::numeric_limits<double>::infinity();
    for (int i = 0; i < 4; ++i) {
        warpedUnshifted[i] = applyH(Hraw, srcPts[i]);
        minX = std::min(minX, warpedUnshifted[i].x);
        minY = std::min(minY, warpedUnshifted[i].y);
        maxX = std::max(maxX, warpedUnshifted[i].x);
        maxY = std::max(maxY, warpedUnshifted[i].y);
    }
    double bboxW = maxX - minX;
    double bboxH = maxY - minY;
    double capScale = std::min(1.0, (std::max(width, height) * 2.4) / std::max({bboxW, bboxH, 1.0}));

    Mat3 Tshift{{capScale, 0.0, -minX * capScale,
                 0.0, capScale, -minY * capScale,
                 0.0, 0.0, 1.0}};
    Mat3 Hwarped = Tshift * Hraw;

    std::array<Vec2, 4> qPts;
    for (int i = 0; i < 4; ++i) qPts[i] = applyH(Hwarped, srcPts[i]);

    RectD fullBounds{0.0, 0.0, std::max(2.0, bboxW * capScale), std::max(2.0, bboxH * capScale)};
    RectD cropRect = fullBounds;
    if (constrainCrop) {
        if (auto ins = largestInscribedRect(qPts); ins && ins->w >= 16.0 && ins->h >= 16.0) {
            cropRect = *ins;
        }
    }

    Mat3 Tcrop{{1.0, 0.0, -cropRect.x,
                0.0, 1.0, -cropRect.y,
                0.0, 0.0, 1.0}};
    Mat3 Hfinal = Tcrop * Hwarped;
    auto Hinv = Hfinal.inverse();
    if (!Hinv) return std::nullopt;

    UprightSolution sol;
    sol.homography = Hfinal.m;
    sol.inverseHomography = Hinv->m;
    sol.cropX = cropRect.x;
    sol.cropY = cropRect.y;
    sol.cropW = cropRect.w;
    sol.cropH = cropRect.h;
    sol.outputWidth = cropRect.w;
    sol.outputHeight = cropRect.h;
    sol.sourceWidth = width;
    sol.sourceHeight = height;
    return sol;
}

cv::Mat GuidedUprightEngine::buildNormalizedYDownInverseHomography(const UprightSolution& sol) {
    // M_out_nd_to_up_px: (u, v_down, 1) -> (u * outW, (1 - v_down) * outH, 1)
    Mat3 M_out{{sol.outputWidth, 0.0, 0.0,
                0.0, -sol.outputHeight, sol.outputHeight,
                0.0, 0.0, 1.0}};
    // M_src_up_px_to_nd: (sx, sy_up, 1) -> (sx / srcW, 1 - sy_up / srcH, 1)
    Mat3 M_src{{1.0 / std::max(sol.sourceWidth, 1.0), 0.0, 0.0,
                0.0, -1.0 / std::max(sol.sourceHeight, 1.0), 1.0,
                0.0, 0.0, 1.0}};
    Mat3 Hinv{sol.inverseHomography};
    Mat3 normInv = M_src * Hinv * M_out;

    cv::Mat out(3, 3, CV_64F);
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            out.at<double>(r, c) = normInv(r, c);
        }
    }
    return out;
}

std::string GuidedUprightEngine::solveToJson(const std::vector<UprightGuide>& guides,
                                             double width, double height,
                                             bool constrainCrop) {
    nlohmann::json j;
    auto sol = solve(guides, width, height, constrainCrop);
    if (!sol) {
        j["valid"] = false;
        return j.dump();
    }
    j["valid"] = true;
    j["outputWidth"] = sol->outputWidth;
    j["outputHeight"] = sol->outputHeight;
    j["sourceWidth"] = sol->sourceWidth;
    j["sourceHeight"] = sol->sourceHeight;
    j["homography"] = sol->homography;
    j["inverseHomography"] = sol->inverseHomography;
    return j.dump();
}

} // namespace phos::core

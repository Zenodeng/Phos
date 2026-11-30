#include "core/brush_mask.h"

#include <algorithm>
#include <cmath>

namespace phos::core {

std::vector<float> rasterizeBrushMask(const std::vector<BrushStroke>& strokes, int side,
                                      const float* guideSrgb) {
    const size_t size = static_cast<size_t>(side) * side;
    std::vector<float> paint(size * 4);
    std::vector<float> weight(size);
    for (const auto& stroke : strokes) {
        if (stroke.points.empty()) continue;
        const float radius = std::max(1.0f, std::clamp(stroke.radius, 0.001f, 0.5f) * side);
        const float feather = std::clamp(stroke.feather, 0.01f, 1.0f);
        const bool useAutoMask = !stroke.erasing && stroke.autoMask && stroke.hasSampleRGB && guideSrgb != nullptr;
        const float tol = std::max(stroke.autoMaskTolerance, 0.02f);
        const float sr = stroke.sampleRGB[0], sg = stroke.sampleRGB[1], sb = stroke.sampleRGB[2];
        int left = side, top = side, right = 0, bottom = 0;
        auto stamp = [&](float x, float y, float p) {
            const float r = radius * (0.4f + 0.6f * p);
            const float opacity = 0.35f + 0.65f * p;
            const int x0 = std::clamp(static_cast<int>(std::floor(x - r)), 0, side);
            const int y0 = std::clamp(static_cast<int>(std::floor(y - r)), 0, side);
            const int x1 = std::clamp(static_cast<int>(std::ceil(x + r)), 0, side);
            const int y1 = std::clamp(static_cast<int>(std::ceil(y + r)), 0, side);
            left = std::min(left, x0);
            top = std::min(top, y0);
            right = std::max(right, x1);
            bottom = std::max(bottom, y1);
            for (int iy = y0; iy < y1; ++iy) {
                for (int ix = x0; ix < x1; ++ix) {
                    const float dx = ix + 0.5f - x, dy = iy + 0.5f - y;
                    const float t = (1.0f - std::sqrt(dx * dx + dy * dy) / r) / feather;
                    float w = std::clamp(t, 0.0f, 1.0f) * opacity;
                    if (w > 0.0f && useAutoMask) {
                        const float* px = guideSrgb + (static_cast<size_t>(iy) * side + ix) * 3ULL;
                        const float dr = px[0] - sr, dg = px[1] - sg, db = px[2] - sb;
                        const float dist = std::sqrt(dr * dr + dg * dg + db * db);
                        w *= std::clamp(1.35f - dist / tol, 0.0f, 1.0f);
                    }
                    float& value = weight[static_cast<size_t>(iy) * side + ix];
                    value = std::max(value, w);
                }
            }
        };

        float px = 0.0f, py = 0.0f, pressure = 1.0f;
        for (size_t i = 0; i < stroke.points.size(); ++i) {
            const auto& point = stroke.points[i];
            const float x = std::clamp(point[0], 0.0f, 1.0f) * side;
            const float y = (1.0f - std::clamp(point[1], 0.0f, 1.0f)) * side;
            const float p = i < stroke.pressures.size() ? std::clamp(stroke.pressures[i], 0.15f, 1.0f) : 1.0f;
            if (i == 0) {
                stamp(x, y, p);
            } else {
                const float length = std::hypot(x - px, y - py);
                const int steps = std::max(1, static_cast<int>(std::ceil(length / std::max(1.0f, radius * 0.25f))));
                for (int step = 1; step <= steps; ++step) {
                    const float t = static_cast<float>(step) / steps;
                    stamp(std::lerp(px, x, t), std::lerp(py, y, t), std::lerp(pressure, p, t));
                }
            }
            px = x; py = y; pressure = p;
        }

        for (int y = top; y < bottom; ++y) {
            for (int x = left; x < right; ++x) {
                const size_t i = static_cast<size_t>(y) * side + x;
                const float alpha = weight[i];
                weight[i] = 0;
                float* dst = paint.data() + i * 4;
                const float color = stroke.erasing ? 0.0f : alpha;
                dst[0] = dst[0] * (1.0f - alpha) + color;
                dst[3] = dst[3] * (1.0f - alpha) + alpha;
            }
        }
    }
    return paint;
}

} // namespace phos::core

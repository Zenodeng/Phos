#pragma once

#include "core/edit_params.h"

namespace phos::core {

// R holds premultiplied paint value and A holds coverage. Coordinates follow the sidecar's y-up convention.
// Optional guideSrgb (side*side*3 floats in perceptual sRGB [0,1]) enables Auto-Mask edge-aware color weighting.
std::vector<float> rasterizeBrushMask(const std::vector<BrushStroke>& strokes, int side,
                                      const float* guideSrgb = nullptr);

} // namespace phos::core

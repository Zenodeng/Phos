#pragma once
#include "core/edit_params.h"
#include <string>
#include <vector>

namespace phos::ai {

struct ColorMatchOptions {
    bool matchExposure = true;
    bool matchToneCurve = true;
    bool matchColorGrade = true;
    bool matchHSL = true;
    bool matchFilmTexture = false;
    bool protectSkinTones = true;
    double strength = 1.0;

    static ColorMatchOptions fromJson(const std::string& jsonUtf8);
};

// Solves EditParams deltas transferring OKLab luminance/tonal/grading/HSL statistics from refRgba onto srcRgba.
// Returns JSON: { "params": {...}, "initialDeltaE": ..., "finalDeltaE": ..., "elapsedMs": ..., "changedGroups": [...] }
std::string solveColorMatchJson(int srcW, int srcH, const std::vector<float>& srcRgbaLinear,
                                int refW, int refH, const std::vector<float>& refRgbaLinear,
                                const core::EditParams& base, const ColorMatchOptions& options);

} // namespace phos::ai

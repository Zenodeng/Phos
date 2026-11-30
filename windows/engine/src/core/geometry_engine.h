#pragma once
#include "core/edit_params.h"
#include "gpu/shader_uniforms.h"
#include <array>
#include <string>
#include <vector>

namespace phos::core {

struct AutoStraightenResult {
    double angle = 0.0;
    double confidence = 0.0;
    std::string source;
    bool valid = false;
};

struct GeometryPlan {
    int srcWidth = 1;
    int srcHeight = 1;
    int orientWidth = 1;
    int orientHeight = 1;
    int outWidth = 1;
    int outHeight = 1;
    bool needed = false;
    bool hasPerspective = false;
    gpu::GeometryUniforms uniforms;
};

class GeometryEngine {
public:
    static bool needsGeometry(const EditParams& p, bool applyCrop);

    // Optional float RGBA linear buffer (only needed if perspectiveAuto is enabled and no cached quad exists).
    static GeometryPlan buildPlan(const EditParams& p, int srcW, int srcH, bool applyCrop,
                                  const std::vector<float>* rgbaLinearOpt = nullptr);

    // Multi-cue horizon & architectural tilt detector (Scharr + directional NMS + Radon + weighted orthogonal PCA + keystone symmetry).
    static AutoStraightenResult detectAutoStraighten(int width, int height, const float* rgbaLinear);

    // Convenience returning angle in [-15, +15] degrees (0.0 when no reliable cue is found).
    static double detectAutoStraightenDegrees(int width, int height, const float* rgbaLinear);

    // Detects dominant architectural quad and builds manual/auto perspective inverse homography.
    static bool detectAutoPerspectiveQuad(int width, int height, const float* rgbaLinear,
                                          std::array<std::array<double, 2>, 4>& outOrderedQuadNorm);

    // Converts normalized point in current cropped & oriented space -> pre-geometry source normalized UV (Y-down).
    static std::array<double, 2> mapCroppedUvToSourceUv(const GeometryPlan& plan, double dstU, double dstV);
};

} // namespace phos::core

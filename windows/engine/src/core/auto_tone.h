#pragma once
#include <string>

namespace phos::core {

struct AutoToneStats {
    double meanLuma = 0.0;
    double p01 = 0.0;
    double p05 = 0.0;
    double p50 = 0.0;
    double p95 = 0.0;
    double p99 = 0.0;
    double avgSat = 0.0;
    double shadowFrac = 0.0;
    double highlightFrac = 0.0;
    double skinFrac = 0.0;
    double skyFrac = 0.0;
    double avgRMinusB = 0.0;
    double avgTintError = 0.0;
};

struct AutoToneSolution {
    std::string scene = "other";
    double confidence = 0.5;
    double exposure = 0.0;
    double contrast = 0.0;
    double highlights = 0.0;
    double shadows = 0.0;
    double whites = 0.0;
    double blacks = 0.0;
    double dehaze = 0.0;
    double vibrance = 0.0;
    double saturation = 0.0;
    double temperature = 0.0;
    double tint = 0.0;
};

class AutoToneEngine {
public:
    static AutoToneStats measure(int width, int height, const float* rgbaLinear);
    static std::string classifyScene(const AutoToneStats& s, std::string& outScene, double& outConf);
    static AutoToneSolution solve(int width, int height, const float* rgbaLinear, const std::string& forcedScene = "");
    static std::string solveJson(int width, int height, const float* rgbaLinear, const std::string& forcedScene = "");
};

} // namespace phos::core

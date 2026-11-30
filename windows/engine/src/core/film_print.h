#pragma once
#include "gpu/shader_uniforms.h"
#include <array>
#include <string>

namespace phos::core {

struct FilmPrintProfile {
    std::string name = "Neutral";
    double exposureEV = 0.0;
    double highlightHeadroomStops = 4.5;
    double shadowFloorStops = -6.0;
    double latitudeKnee = 1.0;

    double insetAmount = 0.0;
    double outsetRetention = 0.75;

    std::array<double, 3> filmGamma = {1.0, 1.0, 1.0};
    std::array<double, 3> filmToe = {0.0, 0.0, 0.0};
    std::array<double, 3> filmShoulder = {0.0, 0.0, 0.0};

    double dirAmount = 0.0;
    double dirEdgeAmount = 0.0;
    double dirSpatialMix = 0.55;
    double dirSigmaPx = 2.0;
    std::array<double, 2> dirRedFromGB = {0.24, 0.08};
    std::array<double, 2> dirGreenFromRB = {0.18, 0.16};
    std::array<double, 2> dirBlueFromRG = {0.08, 0.24};

    double printContrast = 1.0;
    double printExposure = 0.0;
    std::array<double, 3> printerOffsetEV = {0.0, 0.0, 0.0};
    std::array<double, 3> preFlashLinear = {0.0, 0.0, 0.0};
    std::array<double, 3> paperToe = {0.0, 0.0, 0.0};
    std::array<double, 3> paperShoulder = {0.0, 0.0, 0.0};

    double subtractiveSat = 0.0;
    double gamutCompress = 0.0;
    double outputLumaKnee = 0.90;

    static bool resolve(const std::string& presetId, double latitude, double dir, double preFlash, double warmth,
                        FilmPrintProfile& outProfile);

    void buildUniforms(double strength, double refScale,
                       gpu::FilmPrintExposeUniforms& outExpose,
                       gpu::FilmPrintDevelopUniforms& outDevelop,
                       float& outDirSigma, int& outDirRadius) const;
};

} // namespace phos::core

#include "core/film_print.h"
#include <algorithm>
#include <cmath>

namespace phos::core {

namespace {

FilmPrintProfile makeNaturalNegative() {
    FilmPrintProfile p;
    p.name = "日常人像负片";
    p.exposureEV = 0.04;
    p.highlightHeadroomStops = 3.90;
    p.shadowFloorStops = -5.8;
    p.latitudeKnee = 1.50;
    p.insetAmount = 0.30;
    p.outsetRetention = 0.78;
    p.filmGamma = {1.04, 1.03, 1.01};
    p.filmToe = {0.04, 0.04, 0.05};
    p.filmShoulder = {0.07, 0.08, 0.09};
    p.dirAmount = 0.32;
    p.dirEdgeAmount = 0.12;
    p.dirSpatialMix = 0.50;
    p.dirSigmaPx = 2.2;
    p.printContrast = 1.12;
    p.printExposure = 0.12;
    p.printerOffsetEV = {0.012, 0.002, -0.012};
    p.preFlashLinear = {0.0003, 0.0004, 0.0006};
    p.paperToe = {0.03, 0.03, 0.04};
    p.paperShoulder = {0.04, 0.04, 0.05};
    p.subtractiveSat = 0.16;
    p.gamutCompress = 0.90;
    p.outputLumaKnee = 0.89;
    return p;
}

FilmPrintProfile makeCinePrint() {
    FilmPrintProfile p;
    p.name = "电影印片";
    p.exposureEV = 0.00;
    p.highlightHeadroomStops = 3.70;
    p.shadowFloorStops = -5.6;
    p.latitudeKnee = 1.35;
    p.insetAmount = 0.38;
    p.outsetRetention = 0.72;
    p.filmGamma = {1.08, 1.06, 1.03};
    p.filmToe = {0.01, 0.01, 0.02};
    p.filmShoulder = {0.08, 0.09, 0.11};
    p.dirAmount = 0.46;
    p.dirEdgeAmount = 0.16;
    p.dirSpatialMix = 0.55;
    p.dirSigmaPx = 2.4;
    p.dirRedFromGB = {0.28, 0.10};
    p.dirGreenFromRB = {0.20, 0.20};
    p.dirBlueFromRG = {0.10, 0.28};
    p.printContrast = 1.22;
    p.printExposure = 0.10;
    p.printerOffsetEV = {0.020, 0.000, -0.022};
    p.preFlashLinear = {0.0002, 0.0009, 0.0014};
    p.paperToe = {0.01, 0.01, 0.02};
    p.paperShoulder = {0.04, 0.05, 0.06};
    p.subtractiveSat = 0.26;
    p.gamutCompress = 0.95;
    p.outputLumaKnee = 0.87;
    return p;
}

FilmPrintProfile makeSlideVivid() {
    FilmPrintProfile p;
    p.name = "反转正片";
    p.exposureEV = -0.02;
    p.highlightHeadroomStops = 3.60;
    p.shadowFloorStops = -5.2;
    p.latitudeKnee = 1.55;
    p.insetAmount = 0.26;
    p.outsetRetention = 0.88;
    p.filmGamma = {1.14, 1.14, 1.12};
    p.filmToe = {0.0, 0.0, 0.0};
    p.filmShoulder = {0.06, 0.06, 0.07};
    p.dirAmount = 0.38;
    p.dirEdgeAmount = 0.14;
    p.dirSpatialMix = 0.45;
    p.dirSigmaPx = 1.8;
    p.printContrast = 1.20;
    p.printExposure = 0.16;
    p.printerOffsetEV = {0.005, 0.000, 0.006};
    p.preFlashLinear = {0.0, 0.0, 0.0};
    p.paperToe = {0.0, 0.0, 0.0};
    p.paperShoulder = {0.03, 0.03, 0.04};
    p.subtractiveSat = 0.30;
    p.gamutCompress = 0.95;
    p.outputLumaKnee = 0.90;
    return p;
}

FilmPrintProfile makePastelAiry() {
    FilmPrintProfile p;
    p.name = "柔调日系";
    p.exposureEV = 0.14;
    p.highlightHeadroomStops = 4.10;
    p.shadowFloorStops = -6.2;
    p.latitudeKnee = 1.45;
    p.insetAmount = 0.36;
    p.outsetRetention = 0.70;
    p.filmGamma = {1.00, 1.00, 0.99};
    p.filmToe = {0.05, 0.05, 0.06};
    p.filmShoulder = {0.08, 0.08, 0.08};
    p.dirAmount = 0.24;
    p.dirEdgeAmount = 0.10;
    p.dirSpatialMix = 0.60;
    p.dirSigmaPx = 2.2;
    p.printContrast = 1.05;
    p.printExposure = 0.14;
    p.printerOffsetEV = {-0.006, 0.008, 0.010};
    p.preFlashLinear = {0.0004, 0.0008, 0.0010};
    p.paperToe = {0.04, 0.04, 0.04};
    p.paperShoulder = {0.04, 0.04, 0.04};
    p.subtractiveSat = 0.08;
    p.gamutCompress = 0.85;
    p.outputLumaKnee = 0.89;
    return p;
}

void buildInsetRows(double alpha, gpu::Float4& r0, gpu::Float4& r1, gpu::Float4& r2) {
    double a = std::clamp(alpha, 0.0, 1.0);
    float w = static_cast<float>(0.22 * a);
    float d = 1.0f - 2.0f * w;
    r0 = {d, w, w, 0.0f};
    r1 = {w, d, w, 0.0f};
    r2 = {w, w, d, 0.0f};
}

// Analytical inverse of symmetric circulant 3x3 matrix [[d,w,w],[w,d,w],[w,w,d]]
void buildInverseInsetRows(double alpha, gpu::Float4& r0, gpu::Float4& r1, gpu::Float4& r2) {
    double a = std::clamp(alpha, 0.0, 1.0);
    double w = 0.22 * a;
    double d = 1.0 - 2.0 * w;
    // Eigenvalues: (d + 2w) = 1.0, and (d - w) = 1 - 3w
    double denom = std::max(1e-5, (d - w) * (d + 2.0 * w));
    float invD = static_cast<float>((d + w) / denom);
    float invW = static_cast<float>(-w / denom);
    r0 = {invD, invW, invW, 0.0f};
    r1 = {invW, invD, invW, 0.0f};
    r2 = {invW, invW, invD, 0.0f};
}

} // namespace

bool FilmPrintProfile::resolve(const std::string& presetId, double latitude, double dir, double preFlash, double warmth,
                               FilmPrintProfile& outProfile) {
    if (presetId.empty() || presetId == "none") return false;
    if (presetId == "naturalNegative") outProfile = makeNaturalNegative();
    else if (presetId == "cinePrint") outProfile = makeCinePrint();
    else if (presetId == "slideVivid") outProfile = makeSlideVivid();
    else if (presetId == "pastelAiry") outProfile = makePastelAiry();
    else return false;

    double lat = std::clamp(latitude / 100.0, -1.0, 1.0);
    if (std::abs(lat) > 1e-4) {
        outProfile.latitudeKnee = std::clamp(outProfile.latitudeKnee - lat * 0.45, 0.85, 2.2);
        outProfile.highlightHeadroomStops = std::clamp(outProfile.highlightHeadroomStops + lat * 0.90, 3.0, 5.5);
        outProfile.outputLumaKnee = std::clamp(outProfile.outputLumaKnee - lat * 0.05, 0.80, 0.95);
    }

    double dirMul = std::clamp(1.0 + dir / 100.0, 0.0, 2.0);
    outProfile.dirAmount *= dirMul;
    outProfile.dirEdgeAmount *= dirMul;

    double pf = std::clamp(preFlash / 100.0, -1.0, 1.0);
    if (pf < -1e-4) {
        for (double& c : outProfile.preFlashLinear) c *= (1.0 + pf);
    } else if (pf > 1e-4) {
        double maxC = std::max({outProfile.preFlashLinear[0], outProfile.preFlashLinear[1], outProfile.preFlashLinear[2]});
        std::array<double, 3> dirVec = maxC > 1e-6
            ? std::array<double, 3>{outProfile.preFlashLinear[0] / maxC, outProfile.preFlashLinear[1] / maxC, outProfile.preFlashLinear[2] / maxC}
            : std::array<double, 3>{0.65, 0.85, 1.0};
        for (int i = 0; i < 3; ++i) outProfile.preFlashLinear[i] += dirVec[i] * (pf * 0.0045);
    }

    double w = std::clamp(warmth / 100.0, -1.0, 1.0) * 0.06;
    if (std::abs(w) > 1e-5) {
        outProfile.printerOffsetEV[0] += w;
        outProfile.printerOffsetEV[1] += w * 0.15;
        outProfile.printerOffsetEV[2] -= w * 1.10;
    }
    return true;
}

void FilmPrintProfile::buildUniforms(double strength, double refScale,
                                     gpu::FilmPrintExposeUniforms& outExpose,
                                     gpu::FilmPrintDevelopUniforms& outDevelop,
                                     float& outDirSigma, int& outDirRadius) const {
    double s = std::clamp(strength, 0.0, 1.0);
    outExpose = {};
    outDevelop = {};

    buildInsetRows(insetAmount, outExpose.insetRow0, outExpose.insetRow1, outExpose.insetRow2);
    buildInverseInsetRows(insetAmount * outsetRetention, outDevelop.outsetRow0, outDevelop.outsetRow1, outDevelop.outsetRow2);

    gpu::Float4 gamma4{static_cast<float>(filmGamma[0]), static_cast<float>(filmGamma[1]), static_cast<float>(filmGamma[2]), 0.0f};
    gpu::Float4 toe4{static_cast<float>(filmToe[0]), static_cast<float>(filmToe[1]), static_cast<float>(filmToe[2]), 0.0f};
    gpu::Float4 sh4{static_cast<float>(filmShoulder[0]), static_cast<float>(filmShoulder[1]), static_cast<float>(filmShoulder[2]), 0.0f};

    outExpose.exposureAndLatitude = {
        static_cast<float>(exposureEV),
        static_cast<float>(highlightHeadroomStops),
        static_cast<float>(shadowFloorStops),
        static_cast<float>(latitudeKnee)
    };
    outExpose.filmGamma = gamma4;
    outExpose.filmToe = toe4;
    outExpose.filmShoulder = sh4;

    float rRG = static_cast<float>(std::max(dirRedFromGB[0], 0.0));
    float rRB = static_cast<float>(std::max(dirRedFromGB[1], 0.0));
    float gGR = static_cast<float>(std::max(dirGreenFromRB[0], 0.0));
    float gGB = static_cast<float>(std::max(dirGreenFromRB[1], 0.0));
    float bBR = static_cast<float>(std::max(dirBlueFromRG[0], 0.0));
    float bBG = static_cast<float>(std::max(dirBlueFromRG[1], 0.0));

    outDevelop.filmGamma = gamma4;
    outDevelop.filmToe = toe4;
    outDevelop.filmShoulder = sh4;
    outDevelop.dirParams = {
        static_cast<float>(dirAmount),
        static_cast<float>(dirEdgeAmount),
        static_cast<float>(std::clamp(dirSpatialMix, 0.0, 1.0)),
        0.0f
    };
    outDevelop.dirRow0 = {0.0f, rRG, rRB, rRG + rRB};
    outDevelop.dirRow1 = {gGR, 0.0f, gGB, gGR + gGB};
    outDevelop.dirRow2 = {bBR, bBG, 0.0f, bBR + bBG};
    outDevelop.printTone = {
        static_cast<float>(printContrast),
        static_cast<float>(printExposure),
        static_cast<float>(subtractiveSat),
        static_cast<float>(std::clamp(gamutCompress, 0.0, 1.0))
    };
    outDevelop.printerOffset = {
        static_cast<float>(printerOffsetEV[0]),
        static_cast<float>(printerOffsetEV[1]),
        static_cast<float>(printerOffsetEV[2]),
        static_cast<float>(s)
    };
    outDevelop.preFlash = {
        static_cast<float>(std::max(preFlashLinear[0], 0.0)),
        static_cast<float>(std::max(preFlashLinear[1], 0.0)),
        static_cast<float>(std::max(preFlashLinear[2], 0.0)),
        static_cast<float>(std::clamp(outputLumaKnee, 0.5, 0.999))
    };
    outDevelop.paperToe = {static_cast<float>(paperToe[0]), static_cast<float>(paperToe[1]), static_cast<float>(paperToe[2]), 0.0f};
    outDevelop.paperShoulder = {static_cast<float>(paperShoulder[0]), static_cast<float>(paperShoulder[1]), static_cast<float>(paperShoulder[2]), 0.0f};

    bool dirActive = std::abs(dirAmount) > 1e-4 || std::abs(dirEdgeAmount) > 1e-4;
    outDirSigma = dirActive ? static_cast<float>(std::max(0.8, dirSigmaPx * std::max(refScale, 0.5))) : 0.0f;
    outDirRadius = dirActive ? std::clamp(static_cast<int>(std::ceil(outDirSigma * 2.5f)), 2, 14) : 0;
}

} // namespace phos::core

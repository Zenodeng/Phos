#pragma once
#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace phos::core {

struct ToneCurve {
    std::vector<std::array<double, 2>> points = {{0.0, 0.0}, {1.0, 1.0}};

    bool isIdentity() const;
    double evaluate(double x) const;
};

struct HSLBand {
    double hue = 0.0;
    double sat = 0.0;
    double lum = 0.0;
    bool isNeutral() const { return hue == 0.0 && sat == 0.0 && lum == 0.0; }
};

struct HSLMix {
    HSLBand red, orange, yellow, green, aqua, blue, purple, magenta;
    bool isNeutral() const {
        return red.isNeutral() && orange.isNeutral() && yellow.isNeutral() && green.isNeutral()
            && aqua.isNeutral() && blue.isNeutral() && purple.isNeutral() && magenta.isNeutral();
    }
};

struct ColorGrade {
    double hue = 0.0;
    double sat = 0.0;
    double lum = 0.0;
    bool isNeutral() const { return sat == 0.0 && lum == 0.0; }
};

struct PrimaryAdj {
    double hue = 0.0;
    double sat = 0.0;
    bool isNeutral() const { return hue == 0.0 && sat == 0.0; }
};

struct PointColorSwatch {
    std::string id;
    std::string name;
    std::array<double, 3> sampleRGB = {0.5, 0.5, 0.5};
    double hueShift = 0.0;
    double chromaShift = 0.0;
    double lumaShift = 0.0;
    double range = 0.4;
    double hueRange = 0.45;
    double chromaRange = 0.6;
    double lumaRange = 0.7;
    bool enabled = true;

    bool isNeutral() const {
        return !enabled || (hueShift == 0.0 && chromaShift == 0.0 && lumaShift == 0.0);
    }
};

struct DistortionModel {
    std::string model = "poly3";
    double focal = 0.0;
    double k1 = 0.0, k2 = 0.0;
    double a = 0.0, b = 0.0, c = 0.0, d = 1.0;
    double crop = 1.0;
};

struct TCAModel {
    std::string model = "linear";
    double focal = 0.0;
    double kr = 1.0, kb = 1.0;
    double vr = 1.0, vb = 1.0;
    double cr = 0.0, cb = 0.0;
    double br = 0.0, bb = 0.0;
    double crop = 1.0;
};

struct VignettingModel {
    std::string model = "pa";
    double focal = 0.0, aperture = 0.0, distance = 10.0;
    double k1 = 0.0, k2 = 0.0, k3 = 0.0;
    double crop = 1.0;
};

struct LensCorrection {
    std::string name;
    std::string profileID;
    double cameraCrop = 1.0;
    bool enabled = false;
    bool correctDistortion = true;
    bool correctTCA = true;
    bool correctVignetting = true;
    bool autoCrop = true;
    bool hasDistortion = false;
    bool hasTCA = false;
    bool hasVignetting = false;
    DistortionModel distortion;
    TCAModel tca;
    VignettingModel vignetting;

    bool valid() const {
        return enabled && ((correctDistortion && hasDistortion) || (correctTCA && hasTCA) || (correctVignetting && hasVignetting));
    }
};

enum class MaskKind : int32_t {
    Unsupported, Linear, Radial, ColorRange, LuminanceRange, Brush, Person, Depth, Sky, Subject, Foreground, Background,
    FaceSkin, BodySkin, Eyes, Eyebrows, Lips, Teeth, Hair, Clothes
};

struct BrushStroke {
    std::vector<std::array<float, 2>> points;
    std::vector<float> pressures;
    float radius = 0.05f, feather = 0.5f;
    bool erasing = false;
    bool autoMask = false;
    float autoMaskTolerance = 0.16f;
    bool hasSampleRGB = false;
    std::array<float, 3> sampleRGB{0.5f, 0.5f, 0.5f};
    bool operator==(const BrushStroke&) const = default;
};

struct MaskShape {
    MaskKind kind = MaskKind::Unsupported;
    bool enabled = true;
    bool inverted = false;
    bool legacyRadial = false;
    int32_t operation = 0;
    float x0 = 0.3f, y0 = 0.2f, x1 = 0.7f, y1 = 0.8f;
    float radiusX = 0.3f, radiusY = 0.3f, feather = 0.6f, angle = 0.0f;
    float low = 0.2f, high = 0.8f, soft = 0.15f, tolerance = 0.25f;
    std::array<float, 3> sample{0.5f, 0.5f, 0.5f};
    std::vector<BrushStroke> strokes;
};

enum class RetouchKind { Heal, Clone, Remove };

struct RetouchRegion {
    RetouchKind mode = RetouchKind::Heal;
    BrushStroke shape;
    bool enabled = true;
    float opacity = 1.0f;
    bool hasSource = false;
    float sourceX = 0.0f, sourceY = 0.0f;
    bool operator==(const RetouchRegion&) const = default;
};

struct UprightGuide {
    double x0 = 0.0, y0 = 0.0, x1 = 0.0, y1 = 0.0;
    bool isHorizontal() const { return std::abs(x1 - x0) >= std::abs(y1 - y0); }
    bool operator==(const UprightGuide&) const = default;
};

struct LocalMask;

struct EditParams {
    double temperature = 0.0;
    double tint = 0.0;
    std::array<double, 3> whiteBalanceGains = {1.0, 1.0, 1.0};
    double exposure = 0.0;
    double contrast = 0.0;
    double contrastPivot = 0.0;
    double highlightRolloff = 0.0;
    double highlights = 0.0;
    double shadows = 0.0;
    double whites = 0.0;
    double blacks = 0.0;
    double clarity = 0.0;
    double texture = 0.0;
    double dehaze = 0.0;
    bool hdrMode = false;
    double hdrLimit = 50.0;
    double vibrance = 0.0;
    double saturation = 0.0;

    ToneCurve curve;
    ToneCurve lumaCurve;
    ToneCurve curveR;
    ToneCurve curveG;
    ToneCurve curveB;
    double refineSat = 0.0;
    HSLMix hsl;
    std::vector<PointColorSwatch> pointColors;

    ColorGrade gradeShadow;
    ColorGrade gradeMid;
    ColorGrade gradeHigh;
    double gradeBlend = 50.0;
    double gradeBalance = 0.0;

    bool mono = false;
    double monoRed = 0.4;
    double monoGreen = 0.4;
    double monoBlue = 0.2;

    double sharpen = 0.35;
    double sharpenRadius = 1.0;
    double sharpenDetail = 0.5;
    double sharpenMask = 0.0;
    double denoise = 0.0;
    double denoiseColor = 0.0;
    double aiDenoise = 0.0;
    double aiDenoiseDetail = 50.0;
    bool superResolution = false;
    double grain = 0.0;
    double grainSize = 0.6;
    double grainRoughness = 0.5;

    double vignette = 0.0;
    double vignetteStart = 0.6;
    double halation = 0.0;
    double halationThreshold = 60.0;
    double halationRadius = 0.33;

    double bokehAmount = 0.0;
    double bokehFocusDepth = 0.12;
    double bokehFocusRange = 0.20;
    int bokehBlades = 0;
    double bokehHighlightBoost = 35.0;
    double bokehCatEye = 20.0;
    bool bokehAutoDepth = true;

    bool rawEmbeddedLensCorrection = true;
    LensCorrection lensCorrection;
    double caAmount = 0.0;
    double purpleFringe = 0.0;

    bool perspectiveAuto = false;
    double perspectiveV = 0.0;
    double perspectiveH = 0.0;
    std::vector<UprightGuide> uprightGuides;
    bool uprightConstrainCrop = true;

    std::string rawDecoderMode = "auto";
    int libRawHighlightMode = 5;
    std::string cameraProfileName;
    double cameraProfileAmount = 1.0;

    PrimaryAdj primRed;
    PrimaryAdj primGreen;
    PrimaryAdj primBlue;
    double calibShadowTint = 0.0;

    std::string clutName;
    double clutStrength = 1.0;
    bool clutHighlightProtect = true;
    std::string filmPrintPreset;
    double filmPrintStrength = 1.0;
    double filmPrintLatitude = 0.0;
    double filmPrintDIR = 0.0;
    double filmPrintPreFlash = 0.0;
    double filmPrintWarmth = 0.0;

    int rotation = 0;
    bool flipped = false;
    double straighten = 0.0;
    double cropX = 0.0, cropY = 0.0, cropW = 1.0, cropH = 1.0;

    std::vector<LocalMask> masks;
    std::vector<RetouchRegion> retouch;
    double localHueShift = 0.0;

    bool curvesOrGradingNeeded() const;
    static EditParams fromJson(const std::string& jsonUtf8);
};

struct LocalMask {
    std::string id;
    bool refineEdges = true;
    MaskShape base;
    std::vector<MaskShape> components;
    std::vector<BrushStroke> refinements;
    EditParams adjustment;
};

} // namespace phos::core

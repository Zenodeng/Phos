#pragma once
#include <cstdint>

namespace phos::gpu {

struct alignas(16) ContrastAgXUniforms {
    float contrast = 0.0f;
    float pivotOffset = 0.0f;
    float rolloff = 0.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[3] = {0, 0, 0};
};
static_assert(sizeof(ContrastAgXUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) GuidedFilterPackUniforms {
    float scaleX = 1.0f;
    float scaleY = 1.0f;
    int32_t inOriginX = 0;
    int32_t inOriginY = 0;
    int32_t selfGuided = 1;
    int32_t _pad[3] = {0, 0, 0};
};
static_assert(sizeof(GuidedFilterPackUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) BoxPassUniforms {
    int32_t radius = 1;
    int32_t _pad[3] = {0, 0, 0};
};
static_assert(sizeof(BoxPassUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) GuidedCoeffUniforms {
    float eps = 0.002f;
    float _pad[3] = {0, 0, 0};
};
static_assert(sizeof(GuidedCoeffUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) OffsetUniforms {
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(OffsetUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) LocalToneUniforms {
    float highlights = 0.0f;
    float shadows = 0.0f;
    float whites = 0.0f;
    float blacks = 0.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(LocalToneUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) DehazeUniforms {
    float amount = 0.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad = 0;
};
static_assert(sizeof(DehazeUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) EdgeDetailUniforms {
    float clarity = 0.0f;
    float texture = 0.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
};
static_assert(sizeof(EdgeDetailUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) Float4 {
    float x = 0.0f, y = 0.0f, z = 0.0f, w = 0.0f;
};

struct alignas(16) CurvesGradingUniforms {
    int32_t toneActive = 0;
    int32_t lumaActive = 0;
    int32_t rgbCurveActive = 0;
    float refineSat = 0.0f;
    Float4 shadowRGB{0.5f, 0.5f, 0.5f, 0.0f};
    Float4 midRGB{0.5f, 0.5f, 0.5f, 0.0f};
    Float4 highRGB{0.5f, 0.5f, 0.5f, 0.0f};
    float shadowLum = 0.0f;
    float midLum = 0.0f;
    float highLum = 0.0f;
    float blendK = 1.0f;
    float balance = 0.0f;
    float shadowTint = 0.0f;
    int32_t gradingActive = 0;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[3] = {0, 0, 0};
};
static_assert(sizeof(CurvesGradingUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) PointColorUniform {
    Float4 targetLCH{0, 0, 0, 0};
    Float4 shiftLCH{0, 0, 0, 0};
    Float4 rangeLCH{0.7f, 0.6f, 0.45f, 0.4f};
};
static_assert(sizeof(PointColorUniform) % 16 == 0, "16-byte struct alignment required");

struct alignas(16) OKLCHColorUniforms {
    Float4 bandHue{};
    Float4 bandHue2{};
    Float4 bandSat{};
    Float4 bandSat2{};
    Float4 bandLum{};
    Float4 bandLum2{};
    int32_t hslActive = 0;
    int32_t pointCount = 0;
    float localHueShift = 0.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[3] = {0, 0, 0};
};
static_assert(sizeof(OKLCHColorUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) FilmGrainUniforms {
    float amount = 0.0f;
    float size = 0.6f;
    float roughness = 0.5f;
    float aspect = 1.5f;
    float fullWidth = 100.0f;
    float fullHeight = 100.0f;
    int32_t outOriginX = 0;
    int32_t outOriginY = 0;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(FilmGrainUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) MaskShapeUniforms {
    Float4 endpoints{};
    Float4 radial{};
    Float4 range{};
    int32_t kind = 0;
    int32_t inverted = 0;
    int32_t legacyRadial = 0;
    int32_t pad = 0;
};

struct alignas(16) BoolMaskUniforms {
    int32_t mode = 0;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t subOffsetX = 0;
    int32_t subOffsetY = 0;
    int32_t _pad[3] = {0, 0, 0};
};
static_assert(sizeof(BoolMaskUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) OpticalBokehUniforms {
    float maxRadiusPx = 18.0f;
    float focusDepth = 0.12f;
    float focusRange = 0.20f;
    int32_t blades = 0;
    float highlightBoost = 0.35f;
    float catEye = 0.20f;
    float fullWidth = 100.0f;
    float fullHeight = 100.0f;
    float outOriginX = 0.0f;
    float outOriginY = 0.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t depthOffsetX = 0;
    int32_t depthOffsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(OpticalBokehUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) DepthVisUniforms {
    float focusDepth = 0.12f;
    float focusRange = 0.20f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t depthOffsetX = 0;
    int32_t depthOffsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(DepthVisUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) RawDenoiseUniforms {
    float amount = 0.0f;
    float detail = 0.5f;
    float lumaSigma = 0.08f;
    float chromaSigma = 0.12f;
    int32_t chromaOnly = 0;
    float stepPx = 1.0f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
};
static_assert(sizeof(RawDenoiseUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) SuperResUniforms {
    float sharpen = 0.55f;
    float edgePreserve = 0.85f;
    int32_t offsetX = 0;
    int32_t offsetY = 0;
};
static_assert(sizeof(SuperResUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) BasicColorUniforms {
    Float4 wbGains{1, 1, 1, 0};
    Float4 tempTint{1, 1, 1, 0};
    Float4 calibRow0{1, 0, 0, 0};
    Float4 calibRow1{0, 1, 0, 0};
    Float4 calibRow2{0, 0, 1, 0};
    Float4 toneBasic{0, 0, 0, 0};      // exposureEV, vibrance, saturation, caAmountNorm
    Float4 monoWeights{0.4f, 0.4f, 0.2f, 0};
    Float4 effects{0, 0.6f, 0, 0.5f};  // vignette, vignetteStart, purpleFringe, hdrAmt
    Float4 hdrFlags{0, 0, 0, 0};
};
static_assert(sizeof(BasicColorUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) BlurUniforms {
    float sigma = 1.0f;
    int32_t radius = 3;
    int32_t horizontal = 1;
    float maskPower = 0.45f;
    Float4 params{0, 0, 0, 0};
};
static_assert(sizeof(BlurUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) PresentUniforms {
    Float4 imageRectNorm{0, 0, 1, 1};
    Float4 flags{1, 1, 0, 1};
};
static_assert(sizeof(PresentUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) LensUniforms {
    Float4 dist{0, 0, 0, 0};      // modelType(0..3), p0(k1/a), p1(k2/b), p2(c)
    Float4 tca{0, 1, 1, 0};       // modelType(0..2), vr_or_kr, vb_or_kb, 0
    Float4 tcaPoly{0, 0, 0, 0};   // cr, br, cb, bb
    Float4 vig{0, 0, 0, 0};       // enabled, k1, k2, k3
    Float4 scale{1, 1, 1, 0};     // lensScale = cropRatio / autoScale, aspect, halfMinPx, 0
    Float4 cropFlags{0, 0, 0, 0}; // applyDist, applyTCA, applyVig, 0
};
static_assert(sizeof(LensUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) GeometryUniforms {
    Float4 homRow0{1, 0, 0, 0};
    Float4 homRow1{0, 1, 0, 0};
    Float4 homRow2{0, 0, 1, 0};   // (h20, h21, h22, hasHomography)
    Float4 cropRect{0, 0, 1, 1};  // (cropX, cropY_topDown, cropW, cropH)
    Float4 xform{0, 0, 0, 1};     // (rotQuarters 0..3, flipped, sinTheta, cosTheta)
    Float4 dims{1, 1, 1, 1};      // (srcW, srcH, inscribedScale, aspect)
};
static_assert(sizeof(GeometryUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) FilmPrintExposeUniforms {
    Float4 insetRow0{1, 0, 0, 0};
    Float4 insetRow1{0, 1, 0, 0};
    Float4 insetRow2{0, 0, 1, 0};
    Float4 exposureAndLatitude{0, 4.5f, -6.0f, 1.0f};
    Float4 filmGamma{1, 1, 1, 0};
    Float4 filmToe{0, 0, 0, 0};
    Float4 filmShoulder{0, 0, 0, 0};
};
static_assert(sizeof(FilmPrintExposeUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) FilmPrintBlurUniforms {
    float sigma = 2.0f;
    int32_t radius = 5;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(FilmPrintBlurUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) FilmPrintDevelopUniforms {
    Float4 filmGamma{1, 1, 1, 0};
    Float4 filmToe{0, 0, 0, 0};
    Float4 filmShoulder{0, 0, 0, 0};
    Float4 dirParams{0, 0, 0.55f, 0};
    Float4 dirRow0{0, 0, 0, 0};
    Float4 dirRow1{0, 0, 0, 0};
    Float4 dirRow2{0, 0, 0, 0};
    Float4 printTone{1, 0, 0, 0};
    Float4 printerOffset{0, 0, 0, 1};
    Float4 preFlash{0, 0, 0, 0.90f};
    Float4 paperToe{0, 0, 0, 0};
    Float4 paperShoulder{0, 0, 0, 0};
    Float4 outsetRow0{1, 0, 0, 0};
    Float4 outsetRow1{0, 1, 0, 0};
    Float4 outsetRow2{0, 0, 1, 0};
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(FilmPrintDevelopUniforms) % 16 == 0, "16-byte cbuffer alignment required");

struct alignas(16) PreLUTShaperUniforms {
    int32_t offsetX = 0;
    int32_t offsetY = 0;
    int32_t _pad[2] = {0, 0};
};
static_assert(sizeof(PreLUTShaperUniforms) % 16 == 0, "16-byte cbuffer alignment required");

} // namespace phos::gpu

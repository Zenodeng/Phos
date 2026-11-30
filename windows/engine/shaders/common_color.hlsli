#ifndef PHOS_COMMON_COLOR_HLSLI
#define PHOS_COMMON_COLOR_HLSLI

static const float PHOS_PI = 3.14159265358979323846f;
static const float3 LUMA_W = float3(0.2126f, 0.7152f, 0.0722f);

inline float safePow1(float x, float e) {
    return x > 1e-7f ? pow(abs(x), e) : 0.0f;
}

inline float3 safePow3(float3 v, float e) {
    return float3(safePow1(v.x, e), safePow1(v.y, e), safePow1(v.z, e));
}

inline float safeCbrt(float x) {
    return x > 1e-12f ? pow(abs(x), 1.0f / 3.0f) : 0.0f;
}

inline float safeAtan2(float y, float x) {
    return (abs(x) < 1e-8f && abs(y) < 1e-8f) ? 0.0f : atan2(y, x);
}

inline float toPerceptual1(float v) {
    float a = max(v, 0.0f);
    return a <= 0.0031308f ? a * 12.92f : 1.055f * safePow1(a, 1.0f / 2.4f) - 0.055f;
}

inline float3 toPerceptual(float3 v) {
    float3 a = max(v, 0.0f);
    float3 low = a * 12.92f;
    float3 high = 1.055f * safePow3(a, 1.0f / 2.4f) - 0.055f;
    return float3(
        a.x <= 0.0031308f ? low.x : high.x,
        a.y <= 0.0031308f ? low.y : high.y,
        a.z <= 0.0031308f ? low.z : high.z
    );
}

inline float toLinear1(float v) {
    float a = max(v, 0.0f);
    return a <= 0.04045f ? a / 12.92f : safePow1((a + 0.055f) / 1.055f, 2.4f);
}

inline float3 toLinear(float3 v) {
    float3 a = max(v, 0.0f);
    float3 low = a / 12.92f;
    float3 high = safePow3((a + 0.055f) / 1.055f, 2.4f);
    return float3(
        a.x <= 0.04045f ? low.x : high.x,
        a.y <= 0.04045f ? low.y : high.y,
        a.z <= 0.04045f ? low.z : high.z
    );
}

inline float4 readClamped(Texture2D<float4> tex, int2 coord) {
    uint w, h;
    tex.GetDimensions(w, h);
    int2 maxC = int2(max(int(w) - 1, 0), max(int(h) - 1, 0));
    int2 c = clamp(coord, int2(0, 0), maxC);
    return tex[uint2(c)];
}

inline float3 linearSRGBToOKLab(float3 c) {
    float l = 0.4122214708f * c.r + 0.5363325363f * c.g + 0.0514459929f * c.b;
    float m = 0.2119034982f * c.r + 0.6806995451f * c.g + 0.1073969566f * c.b;
    float s = 0.0883024619f * c.r + 0.2817188376f * c.g + 0.6299787005f * c.b;
    float l_ = safeCbrt(l);
    float m_ = safeCbrt(m);
    float s_ = safeCbrt(s);
    return float3(
        0.2104542553f * l_ + 0.7936177850f * m_ - 0.0040720468f * s_,
        1.9779984951f * l_ - 2.4285922050f * m_ + 0.4505937099f * s_,
        0.0259040371f * l_ + 0.7827717662f * m_ - 0.8086757660f * s_
    );
}

inline float3 okLabToLinearSRGB(float3 lab) {
    float l_ = lab.x + 0.3963377774f * lab.y + 0.2158037573f * lab.z;
    float m_ = lab.x - 0.1055613458f * lab.y - 0.0638541728f * lab.z;
    float s_ = lab.x - 0.0894841775f * lab.y - 1.2914855480f * lab.z;
    float l = l_ * l_ * l_;
    float m = m_ * m_ * m_;
    float s = s_ * s_ * s_;
    return float3(
        +4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s,
        -1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s,
        -0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s
    );
}

#endif

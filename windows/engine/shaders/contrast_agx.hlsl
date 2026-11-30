#include "common_color.hlsli"

cbuffer ContrastAgXUniforms : register(b0) {
    float u_contrast;
    float u_pivotOffset;
    float u_rolloff;
    int u_offsetX;
    int u_offsetY;
    int3 _pad;
};

Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

inline float curveLogVal(float v, float pivot, float slope, float shoulder) {
    float x = log2(max(v, 1e-5f) / pivot);
    float s = x * slope / (1.0f + abs(x) * shoulder);
    return pivot * exp2(clamp(s, -12.0f, 12.0f));
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = px.rgb;

    if (abs(u_contrast) > 1e-4f) {
        float pivot = 0.18f * exp2(u_pivotOffset);
        float slope = u_contrast >= 0.0f ? (1.0f + u_contrast * 0.85f) : (1.0f / (1.0f - u_contrast * 0.72f));
        float shoulder = u_contrast >= 0.0f ? (u_contrast * 0.28f) : 0.0f;

        float y0 = max(dot(rgb, LUMA_W), 1e-5f);
        float y1 = curveLogVal(y0, pivot, slope, shoulder);
        float lumaScale = y1 / y0;
        float3 byLuma = rgb * lumaScale;
        float3 byChannel = float3(
            rgb.r < 0.0f ? rgb.r * lumaScale : curveLogVal(rgb.r, pivot, slope, shoulder),
            rgb.g < 0.0f ? rgb.g * lumaScale : curveLogVal(rgb.g, pivot, slope, shoulder),
            rgb.b < 0.0f ? rgb.b * lumaScale : curveLogVal(rgb.b, pivot, slope, shoulder)
        );
        float chanMix = u_contrast >= 0.0f ? 0.28f : 0.45f;
        rgb = lerp(byLuma, byChannel, chanMix);
    }

    if (u_rolloff > 1e-4f) {
        float r = u_rolloff;
        float mx = max(rgb.r, max(rgb.g, rgb.b));
        float knee = 0.65f - r * 0.25f;
        if (mx > knee) {
            float excess = mx - knee;
            float headroom = max(1.0f - knee, 0.12f) * (1.0f + 0.35f * (1.0f - r));
            float compressed = knee + excess * headroom / max(headroom + excess * (0.75f + r * 0.45f), 1e-5f);
            float scale = compressed / max(mx, 1e-5f);
            float desat = clamp(excess / (excess + 0.85f) * r * 0.45f, 0.0f, 0.55f);
            float avg = (rgb.r + rgb.g + rgb.b) / 3.0f;
            rgb = lerp(rgb, float3(avg, avg, avg), desat) * scale;
        }
    }

    dstTex[gid.xy] = float4(rgb, px.a);
}

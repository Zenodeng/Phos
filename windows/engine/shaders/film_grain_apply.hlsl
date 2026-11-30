#include "common_color.hlsli"

cbuffer FilmGrainUniforms : register(b0) {
    float u_amount;
    float u_size;
    float u_roughness;
    float u_aspect;
    float u_fullWidth;
    float u_fullHeight;
    int u_outOriginX;
    int u_outOriginY;
    int u_offsetX;
    int u_offsetY;
    int2 _pad;
};

Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

inline float hash21(float2 p) {
    float3 p3 = frac(float3(p.xyx) * 0.1031f);
    p3 += dot(p3, p3.yzx + 33.33f);
    return frac((p3.x + p3.y) * p3.z);
}

inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = frac(p);
    float2 u = f * f * (3.0f - 2.0f * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0f, 0.0f));
    float c = hash21(i + float2(0.0f, 1.0f));
    float d = hash21(i + float2(1.0f, 1.0f));
    return lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y);
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = max(px.rgb, float3(0.0f, 0.0f, 0.0f));
    float3 perc = toPerceptual(min(rgb, float3(1.0f, 1.0f, 1.0f)));

    float2 uv = float2(float(int(gid.x) + u_outOriginX) / max(u_fullWidth, 1.0f),
                       float(int(gid.y) + u_outOriginY) / max(u_fullHeight, 1.0f));
    uv.x *= u_aspect;
    float freq = lerp(1150.0f, 260.0f, clamp(u_size, 0.0f, 1.0f));
    float n1 = valueNoise(uv * freq) - 0.5f;
    float n2 = valueNoise(uv * freq * 2.07f + 17.3f) - 0.5f;
    float n3 = valueNoise(uv * freq * 0.51f + 41.7f) - 0.5f;
    float rough = clamp(u_roughness, 0.0f, 1.0f);
    float g = n1 * (0.65f - 0.2f * rough) + n2 * (0.35f - 0.1f * rough) + n3 * (0.35f * rough);

    float y = clamp(dot(perc, LUMA_W), 0.0f, 1.0f);
    float envelope = sin(clamp(y, 0.0f, 1.0f) * PHOS_PI);
    envelope = lerp(0.25f, 1.0f, envelope);
    float delta = g * u_amount * 0.28f * envelope;
    float3 outPerc = clamp(perc + float3(delta, delta, delta), 0.0f, 1.0f);
    float3 outLin = toLinear(outPerc);
    rgb = float3(rgb.r <= 1.0f ? outLin.r : rgb.r,
                 rgb.g <= 1.0f ? outLin.g : rgb.g,
                 rgb.b <= 1.0f ? outLin.b : rgb.b);
    dstTex[gid.xy] = float4(max(rgb, float3(0.0f, 0.0f, 0.0f)), px.a);
}

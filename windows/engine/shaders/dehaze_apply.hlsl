#include "common_color.hlsli"

cbuffer DehazeUniforms : register(b0) {
    float u_amount;
    int u_offsetX;
    int u_offsetY;
    int _pad;
};

SamplerState linearClamp : register(s0);
Texture2D<float4> srcTex : register(t0);
Texture2D<float4> meanCoeffTex : register(t1);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh, sw, sh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;
    srcTex.GetDimensions(sw, sh);

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = max(px.rgb, float3(0.0f, 0.0f, 0.0f));
    float2 uv = (float2(int2(gid.xy) + int2(u_offsetX, u_offsetY)) + 0.5f) / float2(sw, sh);
    float4 ab = meanCoeffTex.SampleLevel(linearClamp, uv, 0);
    float3 perc = toPerceptual(min(rgb, float3(1.0f, 1.0f, 1.0f)));
    float I = dot(perc, LUMA_W);
    float dark = clamp(ab.x * I + ab.y, 0.0f, 0.95f);

    if (u_amount > 0.0f) {
        float omega = min(u_amount * 0.65f, 0.72f);
        float t = clamp(1.0f - omega * dark, 0.25f, 1.0f);
        float3 A = float3(0.95f, 0.95f, 0.95f);
        float3 rec = (perc - A) / t + A;
        rec = max(rec, perc * 0.12f);
        float3 linLow = toLinear(clamp(rec, 0.0f, 1.0f));
        rgb = float3(rgb.r <= 1.0f ? linLow.r : rgb.r,
                     rgb.g <= 1.0f ? linLow.g : rgb.g,
                     rgb.b <= 1.0f ? linLow.b : rgb.b);
    } else {
        float fog = clamp((-u_amount) * 0.42f * (0.4f + 0.6f * (1.0f - dark)), 0.0f, 0.65f);
        float3 hazed = lerp(perc, float3(0.86f, 0.86f, 0.86f), fog);
        float3 linLow = toLinear(clamp(hazed, 0.0f, 1.0f));
        rgb = float3(rgb.r <= 1.0f ? linLow.r : rgb.r,
                     rgb.g <= 1.0f ? linLow.g : rgb.g,
                     rgb.b <= 1.0f ? linLow.b : rgb.b);
    }
    dstTex[gid.xy] = float4(max(rgb, float3(0.0f, 0.0f, 0.0f)), px.a);
}

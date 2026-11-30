#include "common_color.hlsli"

cbuffer SuperResUniforms : register(b0) {
    float u_sharpen;
    float u_edgePreserve;
    int u_offsetX;
    int u_offsetY;
};

Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    int2 c = int2(gid.xy) + int2(u_offsetX, u_offsetY);
    float4 pC = readClamped(srcTex, c);
    float3 c00 = readClamped(srcTex, c + int2(-1, -1)).rgb;
    float3 c10 = readClamped(srcTex, c + int2( 0, -1)).rgb;
    float3 c20 = readClamped(srcTex, c + int2( 1, -1)).rgb;
    float3 c01 = readClamped(srcTex, c + int2(-1,  0)).rgb;
    float3 c21 = readClamped(srcTex, c + int2( 1,  0)).rgb;
    float3 c02 = readClamped(srcTex, c + int2(-1,  1)).rgb;
    float3 c12 = readClamped(srcTex, c + int2( 0,  1)).rgb;
    float3 c22 = readClamped(srcTex, c + int2( 1,  1)).rgb;

    float y00 = dot(c00, LUMA_W), y10 = dot(c10, LUMA_W), y20 = dot(c20, LUMA_W);
    float y01 = dot(c01, LUMA_W), y21 = dot(c21, LUMA_W);
    float y02 = dot(c02, LUMA_W), y12 = dot(c12, LUMA_W), y22 = dot(c22, LUMA_W);

    float gx = (y20 + 2.0f * y21 + y22) - (y00 + 2.0f * y01 + y02);
    float gy = (y02 + 2.0f * y12 + y22) - (y00 + 2.0f * y10 + y20);
    float gradMag = sqrt(gx * gx + gy * gy);
    float coh = smoothstep(0.015f, 0.14f, gradMag);

    float3 lo3 = min(min(min(c10, c12), min(c01, c21)), pC.rgb);
    float3 hi3 = max(max(max(c10, c12), max(c01, c21)), pC.rgb);
    float3 lap = pC.rgb - (c10 + c12 + c01 + c21) * 0.25f;
    float gain = u_sharpen * lerp(0.25f, 1.0f, coh * u_edgePreserve);
    float3 outRGB = clamp(pC.rgb + lap * gain, lo3 * 0.96f, hi3 * 1.04f + float3(0.005f, 0.005f, 0.005f));
    dstTex[gid.xy] = float4(max(outRGB, float3(0.0f, 0.0f, 0.0f)), pC.a);
}

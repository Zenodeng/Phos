#include "common_color.hlsli"

cbuffer DepthVisUniforms : register(b0) {
    float u_focusDepth;
    float u_focusRange;
    int u_offsetX;
    int u_offsetY;
    int u_depthOffsetX;
    int u_depthOffsetY;
    int2 _pad;
};

Texture2D<float4> srcTex : register(t0);
Texture2D<float4> depthTex : register(t1);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float d = clamp(readClamped(depthTex, int2(gid.xy) + int2(u_depthOffsetX, u_depthOffsetY)).r, 0.0f, 1.0f);
    float diff = d - u_focusDepth;
    float dead = max(0.02f, u_focusRange * 0.75f);
    float focusBand = 1.0f - smoothstep(dead * 0.7f, dead * 1.25f, abs(diff));
    float3 nearCol = float3(0.95f, 0.34f, 0.10f);
    float3 farCol  = float3(0.08f, 0.38f, 0.96f);
    float3 focCol  = float3(0.92f, 0.78f, 0.16f);
    float3 heat = diff < 0.0f ? lerp(float3(0.55f, 0.25f, 0.15f), nearCol, clamp(-diff * 2.0f, 0.0f, 1.0f))
                              : lerp(float3(0.12f, 0.32f, 0.55f), farCol,  clamp(diff * 2.0f, 0.0f, 1.0f));
    heat = lerp(heat, focCol, focusBand);
    dstTex[gid.xy] = float4(lerp(px.rgb, heat, 0.45f), px.a);
}

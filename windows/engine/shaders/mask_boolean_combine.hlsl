#include "common_color.hlsli"

cbuffer BoolMaskUniforms : register(b0) {
    int u_mode; // 0=add, 1=subtract, 2=intersect
    int u_offsetX;
    int u_offsetY;
    int u_subOffsetX;
    int u_subOffsetY;
    int3 _pad;
};

Texture2D<float4> baseTex : register(t0);
Texture2D<float4> subTex : register(t1);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    float b = readClamped(baseTex, int2(gid.xy) + int2(u_offsetX, u_offsetY)).r;
    float s = readClamped(subTex, int2(gid.xy) + int2(u_subOffsetX, u_subOffsetY)).r;
    float outV = b;
    if (u_mode == 0) outV = clamp(b + s, 0.0f, 1.0f);
    else if (u_mode == 1) outV = clamp(b - s, 0.0f, 1.0f);
    else outV = clamp(b * s, 0.0f, 1.0f);
    dstTex[gid.xy] = float4(outV, outV, outV, 1.0f);
}

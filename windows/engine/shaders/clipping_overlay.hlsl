#include "common_color.hlsli"

cbuffer OffsetUniforms : register(b0) {
    int2 u_offset;
    int2 _pad;
};

Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + u_offset);
    float mx = max(px.r, max(px.g, px.b));
    float mn = min(px.r, min(px.g, px.b));
    bool stripe = ((gid.x + gid.y) % 8) < 4;
    if (mx >= 0.996f) {
        px.rgb = stripe ? float3(1.0f, 0.14f, 0.12f) : px.rgb * 0.72f + float3(0.28f, 0.04f, 0.04f);
    } else if (mx <= 0.004f && mn <= 0.002f) {
        px.rgb = stripe ? float3(0.14f, 0.45f, 1.0f) : px.rgb + float3(0.05f, 0.15f, 0.42f);
    }
    dstTex[gid.xy] = px;
}

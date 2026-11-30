#include "common_color.hlsli"

cbuffer PreLUTShaperUniforms : register(b0) {
    int u_offsetX;
    int u_offsetY;
    int u_pad0;
    int u_pad1;
};

Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void pre_lut_shaper(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = px.rgb;
    float mx = max(rgb.r, max(rgb.g, rgb.b));
    const float knee = 0.78f;
    const float span = 0.22f;
    if (mx > knee) {
        float excess = mx - knee;
        float compressed = knee + span * (excess / (excess + span));
        float scale = compressed / max(mx, 1e-5f);
        float desat = clamp(excess / (excess + 1.8f) * 0.28f, 0.0f, 0.28f);
        float avg = (rgb.r + rgb.g + rgb.b) / 3.0f;
        rgb = lerp(rgb, float3(avg, avg, avg), desat) * scale;
    }
    dstTex[gid.xy] = float4(rgb, px.a);
}

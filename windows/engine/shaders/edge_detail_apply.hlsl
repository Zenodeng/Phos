#include "common_color.hlsli"

cbuffer EdgeDetailUniforms : register(b0) {
    float u_clarity;
    float u_texture;
    int u_offsetX;
    int u_offsetY;
};

SamplerState linearClamp : register(s0);
Texture2D<float4> srcTex : register(t0);
Texture2D<float4> clarityCoeffTex : register(t1);
Texture2D<float4> textureCoeffTex : register(t2);
RWTexture2D<float4> dstTex : register(u0);

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh, sw, sh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;
    srcTex.GetDimensions(sw, sh);

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = px.rgb;
    float y = dot(rgb, LUMA_W);
    if (y > 1e-5f) {
        float2 uv = (float2(int2(gid.xy) + int2(u_offsetX, u_offsetY)) + 0.5f) / float2(sw, sh);
        float pY = toPerceptual1(y);
        float detail = 0.0f;
        if (abs(u_clarity) > 1e-4f) {
            float4 ab = clarityCoeffTex.SampleLevel(linearClamp, uv, 0);
            float baseC = ab.x * min(pY, 1.5f) + ab.y;
            float dC = pY - baseC;
            detail += tanh(dC * 3.0f) / 3.0f * u_clarity * 0.95f;
        }
        if (abs(u_texture) > 1e-4f) {
            float4 ab = textureCoeffTex.SampleLevel(linearClamp, uv, 0);
            float baseT = ab.x * min(pY, 1.5f) + ab.y;
            float dT = pY - baseT;
            detail += tanh(dT * 4.0f) / 4.0f * u_texture * 0.85f;
        }
        float pOut = max(pY + detail, 0.0f);
        float yOut = toLinear1(pOut);
        rgb *= clamp(yOut / y, 0.25f, 4.0f);
    }
    dstTex[gid.xy] = float4(rgb, px.a);
}

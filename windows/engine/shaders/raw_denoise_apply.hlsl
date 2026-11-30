#include "common_color.hlsli"

cbuffer RawDenoiseUniforms : register(b0) {
    float u_amount;
    float u_detail;
    float u_lumaSigma;
    float u_chromaSigma;
    int u_chromaOnly;
    float u_stepPx;
    int u_offsetX;
    int u_offsetY;
};

Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

inline float3 rgbToYCoCg(float3 c) {
    float y  = (c.r + 2.0f * c.g + c.b) * 0.25f;
    float co = c.r - c.b;
    float cg = c.g - 0.5f * (c.r + c.b);
    return float3(y, co, cg);
}

inline float3 yCoCgToRGB(float3 ycc) {
    float tmp = ycc.x - 0.5f * ycc.z;
    float r = tmp + 0.5f * ycc.y;
    float g = ycc.x + 0.5f * ycc.z;
    float b = tmp - 0.5f * ycc.y;
    return float3(r, g, b);
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    int2 c = int2(gid.xy) + int2(u_offsetX, u_offsetY);
    float4 center = readClamped(srcTex, c);
    float3 ycc0 = rgbToYCoCg(center.rgb);

    float lSigma = max(u_lumaSigma, 0.005f);
    float cSigma = max(u_chromaSigma, 0.008f);
    float invL2 = 1.0f / (2.0f * lSigma * lSigma);
    float invC2 = 1.0f / (2.0f * cSigma * cSigma);
    float stepS = max(u_stepPx, 1.0f);

    float sumY = 0.0f, wY = 0.0f;
    float2 sumCC = float2(0.0f, 0.0f);
    float wCC = 0.0f;

    [unroll]
    for (int dy = -2; dy <= 2; ++dy) {
        [unroll]
        for (int dx = -2; dx <= 2; ++dx) {
            float d2 = float(dx * dx + dy * dy);
            float gW = exp(-d2 * 0.22f);
            int2 p = c + int2(int(round(float(dx) * stepS)), int(round(float(dy) * stepS)));
            float3 ycc = rgbToYCoCg(readClamped(srcTex, p).rgb);
            float dL = toPerceptual1(max(ycc.x, 0.0f)) - toPerceptual1(max(ycc0.x, 0.0f));
            float2 dCC = ycc.yz - ycc0.yz;

            float wy = gW * exp(-(dL * dL) * invL2);
            float wcc = gW * exp(-(dL * dL) * (invL2 * 0.35f) - dot(dCC, dCC) * invC2);

            sumY += ycc.x * wy;
            wY += wy;
            sumCC += ycc.yz * wcc;
            wCC += wcc;
        }
    }

    float cleanY = sumY / max(wY, 1e-5f);
    float2 cleanCC = sumCC / max(wCC, 1e-5f);
    float3 denoisedYCC = float3(
        u_chromaOnly != 0 ? ycc0.x : lerp(cleanY, ycc0.x, clamp(u_detail * 0.55f, 0.0f, 0.65f)),
        lerp(ycc0.yz, cleanCC, clamp(u_amount * 1.15f, 0.0f, 1.0f))
    );
    float3 outRGB = yCoCgToRGB(denoisedYCC);
    if (min(center.r, min(center.g, center.b)) >= 0.0f) {
        outRGB = max(outRGB, float3(0.0f, 0.0f, 0.0f));
    }
    dstTex[gid.xy] = float4(lerp(center.rgb, outRGB, clamp(u_amount, 0.0f, 1.0f)), center.a);
}

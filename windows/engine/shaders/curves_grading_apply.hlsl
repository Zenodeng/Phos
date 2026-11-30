#include "common_color.hlsli"

cbuffer CurvesGradingUniforms : register(b0) {
    int u_toneActive;
    int u_lumaActive;
    int u_rgbCurveActive;
    float u_refineSat;
    float4 u_shadowRGB;
    float4 u_midRGB;
    float4 u_highRGB;
    float u_shadowLum;
    float u_midLum;
    float u_highLum;
    float u_blendK;
    float u_balance;
    float u_shadowTint;
    int u_gradingActive;
    int u_offsetX;
    int u_offsetY;
    int3 _pad;
};

Texture2D<float4> srcTex : register(t0);
StructuredBuffer<float> gLuts : register(t1); // 5 * 256: [T, L, R, G, B]
RWTexture2D<float4> dstTex : register(u0);

inline float sampleCurveLUT(int baseIdx, float x) {
    if (x <= 0.0f) return gLuts[baseIdx];
    if (x >= 1.0f) {
        float slope = clamp((gLuts[baseIdx + 255] - gLuts[baseIdx + 247]) / (8.0f / 255.0f), 0.1f, 2.0f);
        return gLuts[baseIdx + 255] + (x - 1.0f) * slope;
    }
    float idx = x * 255.0f;
    int i0 = clamp(int(idx), 0, 254);
    float f = idx - float(i0);
    return lerp(gLuts[baseIdx + i0], gLuts[baseIdx + i0 + 1], f);
}

inline float3 gradeDeltaVec(float4 col, float w, float blendK) {
    if (col.w <= 0.0f) return float3(0.0f, 0.0f, 0.0f);
    float k = w * col.w * 0.42f * blendK;
    float3 d = (col.rgb - 0.5f) * k;
    float ly = dot(d, LUMA_W);
    return d - float3(ly, ly, ly);
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = max(px.rgb, float3(0.0f, 0.0f, 0.0f));
    float3 p0 = toPerceptual(rgb);
    float3 p = p0;

    if (u_toneActive != 0) {
        p = float3(sampleCurveLUT(0, p.r), sampleCurveLUT(0, p.g), sampleCurveLUT(0, p.b));
    }
    if (u_rgbCurveActive != 0) {
        p = float3(sampleCurveLUT(512, p.r), sampleCurveLUT(768, p.g), sampleCurveLUT(1024, p.b));
    }

    float3 lin = toLinear(max(p, float3(0.0f, 0.0f, 0.0f)));
    if (u_lumaActive != 0) {
        float y = dot(lin, LUMA_W);
        float py = toPerceptual1(y);
        float targetY = toLinear1(max(sampleCurveLUT(256, py), 0.0f));
        if (y > 0.0005f) {
            lin *= targetY / y;
        } else {
            lin = float3(targetY, targetY, targetY);
        }
        p = toPerceptual(lin);
    }

    if (u_refineSat > 0.001f) {
        float y0 = dot(p0, LUMA_W);
        float y1 = dot(p, LUMA_W);
        float k = (y1 + 0.05f) / (max(y0, 0.001f) + 0.05f);
        float3 keep = float3(y1, y1, y1) + (p0 - float3(y0, y0, y0)) * k;
        p = max(lerp(p, keep, clamp(u_refineSat, 0.0f, 1.0f)), float3(0.0f, 0.0f, 0.0f));
    }

    if (u_gradingActive != 0) {
        float y = clamp(dot(p, LUMA_W), 0.0f, 1.0f);
        float b1 = 0.33f + u_balance, b2 = 0.67f + u_balance;
        float wS = 1.0f - clamp((y - (b1 - 0.16f)) / 0.32f, 0.0f, 1.0f);
        float wH = clamp((y - (b2 - 0.16f)) / 0.32f, 0.0f, 1.0f);
        float wM = 1.0f - min(abs(y - 0.5f) / 0.34f, 1.0f);

        float3 d = gradeDeltaVec(u_shadowRGB, wS, u_blendK)
            + gradeDeltaVec(u_midRGB, wM, u_blendK)
            + gradeDeltaVec(u_highRGB, wH, u_blendK);
        float dl = (u_shadowLum * wS + u_midLum * wM + u_highLum * wH) * 0.28f;
        d += float3(dl, dl, dl);

        if (abs(u_shadowTint) > 1e-4f) {
            float t = u_shadowTint * 0.35f * wS;
            if (t > 0.0f) d.g += t;
            else { d.r += -t * 0.7f; d.b += -t * 0.7f; }
        }
        p = max(p + d, float3(0.0f, 0.0f, 0.0f));
    }

    float3 outLin = toLinear(p);
    dstTex[gid.xy] = float4(max(outLin, float3(0.0f, 0.0f, 0.0f)), px.a);
}

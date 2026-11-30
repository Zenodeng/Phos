#include "common_color.hlsli"

struct PointColorUniform {
    float4 targetLCH; // (L, C, h_rad, active)
    float4 shiftLCH;  // (dl, dc, dh_rad, 0)
    float4 rangeLCH;  // (rL, rC, rH, overall)
};

cbuffer OKLCHColorUniforms : register(b0) {
    float4 u_bandHue;
    float4 u_bandHue2;
    float4 u_bandSat;
    float4 u_bandSat2;
    float4 u_bandLum;
    float4 u_bandLum2;
    int u_hslActive;
    int u_pointCount;
    float u_localHueShift;
    int u_offsetX;
    int u_offsetY;
    int3 _pad;
};

Texture2D<float4> srcTex : register(t0);
StructuredBuffer<PointColorUniform> gPoints : register(t1);
RWTexture2D<float4> dstTex : register(u0);

inline float wrapAngleDiff(float a, float b) {
    float d = a - b;
    while (d > PHOS_PI) d -= 2.0f * PHOS_PI;
    while (d < -PHOS_PI) d += 2.0f * PHOS_PI;
    return d;
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    float4 px = readClamped(srcTex, int2(gid.xy) + int2(u_offsetX, u_offsetY));
    float3 rgb = px.rgb;
    float peak = max(1.0f, max(rgb.r, max(rgb.g, rgb.b)));
    float3 normRGB = rgb / peak;

    float3 lab = linearSRGBToOKLab(normRGB);
    float L = lab.x;
    float C = length(float2(lab.y, lab.z));
    float h = safeAtan2(lab.z, lab.y);

    if (u_hslActive != 0 && C > 0.008f) {
        const float centersDeg[8] = { 29.0f, 58.0f, 102.0f, 142.0f, 195.0f, 258.0f, 305.0f, 345.0f };
        float hues[8] = { u_bandHue.x, u_bandHue.y, u_bandHue.z, u_bandHue.w, u_bandHue2.x, u_bandHue2.y, u_bandHue2.z, u_bandHue2.w };
        float sats[8] = { u_bandSat.x, u_bandSat.y, u_bandSat.z, u_bandSat.w, u_bandSat2.x, u_bandSat2.y, u_bandSat2.z, u_bandSat2.w };
        float lums[8] = { u_bandLum.x, u_bandLum.y, u_bandLum.z, u_bandLum.w, u_bandLum2.x, u_bandLum2.y, u_bandLum2.z, u_bandLum2.w };

        float hDeg = h * 180.0f / PHOS_PI;
        if (hDeg < 0.0f) hDeg += 360.0f;
        float wSum = 0.0f, dH = 0.0f, dS = 0.0f, dL = 0.0f;
        [unroll]
        for (int i = 0; i < 8; ++i) {
            float d = abs(hDeg - centersDeg[i]);
            if (d > 180.0f) d = 360.0f - d;
            float w = max(0.0f, 1.0f - d / 46.0f);
            w = w * w * (3.0f - 2.0f * w);
            if (w > 0.0f) {
                wSum += w;
                dH += hues[i] * w;
                dS += sats[i] * w;
                dL += lums[i] * w;
            }
        }
        if (wSum > 0.0f) {
            float satMask = smoothstep(0.008f, 0.04f, C);
            h += (dH / wSum) * (PHOS_PI / 180.0f) * satMask;
            C = max(0.0f, C * (1.0f + (dS / wSum) * 0.9f));
            L = clamp(L + (dL / wSum) * 0.22f * satMask, 0.0f, 1.0f);
        }
    }

    if (abs(u_localHueShift) > 1e-4f && C > 0.004f) {
        h += u_localHueShift * (PHOS_PI / 180.0f);
    }

    for (int i = 0; i < u_pointCount; ++i) {
        PointColorUniform pt = gPoints[i];
        if (pt.targetLCH.w < 0.5f) continue;
        float tL = pt.targetLCH.x, tC = pt.targetLCH.y, tH = pt.targetLCH.z;
        float dh = abs(wrapAngleDiff(h, tH)) / max(pt.rangeLCH.z * pt.rangeLCH.w * PHOS_PI * 0.55f, 0.05f);
        float dc = abs(C - tC) / max(pt.rangeLCH.y * pt.rangeLCH.w * 0.18f, 0.015f);
        float dl = abs(L - tL) / max(pt.rangeLCH.x * pt.rangeLCH.w * 0.45f, 0.05f);
        float chromaGate = smoothstep(0.005f, 0.03f, C);
        float w = exp(-0.5f * (dh * dh + dc * dc * 0.65f + dl * dl * 0.45f)) * chromaGate;
        if (w > 0.001f) {
            h += pt.shiftLCH.z * w;
            C = max(0.0f, C * (1.0f + pt.shiftLCH.y * w));
            L = clamp(L + pt.shiftLCH.x * 0.28f * w, 0.0f, 1.0f);
        }
    }

    float3 outLab = float3(L, C * cos(h), C * sin(h));
    float3 outRGB = okLabToLinearSRGB(outLab) * peak;
    dstTex[gid.xy] = float4(outRGB, px.a);
}

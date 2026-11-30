#include "common_color.hlsli"

cbuffer OpticalBokehUniforms : register(b0) {
    float u_maxRadiusPx;
    float u_focusDepth;
    float u_focusRange;
    int u_blades;
    float u_highlightBoost;
    float u_catEye;
    float u_fullWidth;
    float u_fullHeight;
    float u_outOriginX;
    float u_outOriginY;
    int u_offsetX;
    int u_offsetY;
    int u_depthOffsetX;
    int u_depthOffsetY;
    int2 _pad;
};

Texture2D<float4> srcTex : register(t0);
Texture2D<float4> depthTex : register(t1);
RWTexture2D<float4> dstTex : register(u0);

inline float cocForDepth(float d, float focusDepth, float focusRange, float maxRadiusPx) {
    float deadZone = max(0.02f, focusRange * 0.75f);
    float dist = max(0.0f, abs(d - focusDepth) - deadZone);
    float span = max(0.12f, 1.0f - deadZone);
    return clamp(dist / span, 0.0f, 1.0f) * maxRadiusPx;
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh;
    dstTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;

    int2 srcC = int2(gid.xy) + int2(u_offsetX, u_offsetY);
    int2 depC = int2(gid.xy) + int2(u_depthOffsetX, u_depthOffsetY);
    float4 centerPx = readClamped(srcTex, srcC);
    float d0 = clamp(readClamped(depthTex, depC).r, 0.0f, 1.0f);
    float coc0 = cocForDepth(d0, u_focusDepth, u_focusRange, u_maxRadiusPx);
    if (coc0 < 0.75f) {
        dstTex[gid.xy] = centerPx;
        return;
    }

    float2 uvNorm = (float2(float(gid.x) + u_outOriginX, float(gid.y) + u_outOriginY)
                     / max(float2(u_fullWidth, u_fullHeight), float2(1.0f, 1.0f))) * 2.0f - 1.0f;
    float2 catCenter = uvNorm * (u_catEye * 0.55f);
    float catR2 = dot(uvNorm, uvNorm);
    float catScale = 1.0f / max(1.0f - min(catR2 * u_catEye * 0.35f, 0.45f), 0.55f);

    float3 sumRGB = centerPx.rgb * 0.65f;
    float sumW = 0.65f;

    float sec = u_blades >= 5 ? (2.0f * PHOS_PI / float(u_blades)) : 1.0f;
    for (int k = 0; k < 37; ++k) {
        float theta = float(k) * 2.39996323f;
        float r = sqrt((float(k) + 0.5f) / 37.0f);
        float2 disk = float2(cos(theta), sin(theta)) * r;

        float pupilMask = 1.0f;
        if (u_blades >= 5) {
            float ang = safeAtan2(disk.y, disk.x);
            if (ang < 0.0f) ang += 2.0f * PHOS_PI;
            float la = fmod(ang, sec) - 0.5f * sec;
            float polyMax = cos(0.5f * sec) / max(cos(la), 0.35f);
            pupilMask *= smoothstep(1.06f, 0.88f, r / polyMax);
        }
        if (u_catEye > 0.001f) {
            float2 shifted = (disk - catCenter) * float2(catScale, 1.0f);
            pupilMask *= smoothstep(1.05f, 0.85f, length(shifted));
        }
        if (pupilMask < 0.02f) continue;

        int2 off = int2(int(round(disk.x * coc0)), int(round(disk.y * coc0)));
        float4 spx = readClamped(srcTex, srcC + off);
        float ds = clamp(readClamped(depthTex, depC + off).r, 0.0f, 1.0f);
        float cocS = cocForDepth(ds, u_focusDepth, u_focusRange, u_maxRadiusPx);

        float bleed = (ds >= d0 - 0.06f) ? 1.0f : smoothstep(0.15f * coc0, 0.45f * coc0, cocS);
        float luma = dot(max(spx.rgb, float3(0.0f, 0.0f, 0.0f)), LUMA_W);
        float hiWeight = 1.0f;
        if (luma > 0.65f && u_highlightBoost > 0.001f) {
            hiWeight += safePow1(clamp((luma - 0.65f) / 1.4f, 0.0f, 3.0f), 1.35f) * (u_highlightBoost * 4.5f);
        }
        float w = pupilMask * lerp(0.12f, 1.0f, bleed) * hiWeight;
        sumRGB += spx.rgb * w;
        sumW += w;
    }

    float3 outRGB = sumRGB / max(sumW, 1e-4f);
    float edgeBlend = smoothstep(0.75f, 2.2f, coc0);
    dstTex[gid.xy] = float4(lerp(centerPx.rgb, outRGB, edgeBlend), centerPx.a);
}

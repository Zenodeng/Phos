#include "common_color.hlsli"

cbuffer FilmPrintExposeUniforms : register(b0) {
    float4 u_insetRow0;
    float4 u_insetRow1;
    float4 u_insetRow2;
    float4 u_exposureAndLatitude; // (exposureEV, hiHeadroom, shFloor, knee)
    float4 u_filmGamma;
    float4 u_filmToe;
    float4 u_filmShoulder;
};

cbuffer FilmPrintBlurUniforms : register(b0) {
    float u_sigma;
    int u_radius;
    int u_pad0;
    int u_pad1;
};

cbuffer FilmPrintDevelopUniforms : register(b0) {
    float4 u_devFilmGamma;
    float4 u_devFilmToe;
    float4 u_devFilmShoulder;
    float4 u_dirParams;      // (dirAmount, dirEdgeAmount, dirSpatialMix, 0)
    float4 u_dirRow0;        // (0, rRG, rRB, rRG+rRB)
    float4 u_dirRow1;        // (gGR, 0, gGB, gGR+gGB)
    float4 u_dirRow2;        // (bBR, bBG, 0, bBR+bBG)
    float4 u_printTone;      // (printContrast, printExposure, subtractiveSat, gamutCompress)
    float4 u_printerOffset;  // (rEV, gEV, bEV, strength)
    float4 u_preFlash;       // (rLin, gLin, bLin, outputLumaKnee)
    float4 u_paperToe;
    float4 u_paperShoulder;
    float4 u_outsetRow0;
    float4 u_outsetRow1;
    float4 u_outsetRow2;
    int u_offsetX;
    int u_offsetY;
    int u_devPad0;
    int u_devPad1;
};

Texture2D<float4> srcTex0 : register(t0);
Texture2D<float4> srcTex1 : register(t1);
Texture2D<float4> srcTex2 : register(t2);
Texture2D<float4> srcTex3 : register(t3);

RWTexture2D<float4> dstTex0 : register(u0);
RWTexture2D<float4> dstTex1 : register(u1);

inline float safeTanh(float z) {
    if (z > 10.0f) return 1.0f;
    if (z < -10.0f) return -1.0f;
    return tanh(z);
}

inline float3 mulMat3(float3 v, float4 r0, float4 r1, float4 r2) {
    return float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
}

inline float filmLatitudeMap1(float x, float knee, float hiHeadroom, float shFloor) {
    float y = x;
    if (y > knee && hiHeadroom > knee + 1e-4f) {
        float span = hiHeadroom - knee;
        y = knee + span * safeTanh((y - knee) / span);
    } else if (y < -3.0f && shFloor < -3.0f - 1e-4f) {
        float span = -3.0f - shFloor;
        y = -3.0f - span * safeTanh((-3.0f - y) / span);
    }
    return y;
}

inline float3 filmLatitudeMap3(float3 x, float knee, float hiHeadroom, float shFloor) {
    return float3(
        filmLatitudeMap1(x.r, knee, hiHeadroom, shFloor),
        filmLatitudeMap1(x.g, knee, hiHeadroom, shFloor),
        filmLatitudeMap1(x.b, knee, hiHeadroom, shFloor)
    );
}

inline float filmAsymCurve1(float u, float toe, float shoulder) {
    return u >= 0.0f
        ? (u / (1.0f + max(shoulder, 0.0f) * u))
        : (u / (1.0f - max(toe, 0.0f) * u));
}

inline float3 filmAsymCurve3(float3 u, float3 toe, float3 shoulder) {
    return float3(
        filmAsymCurve1(u.r, toe.r, shoulder.r),
        filmAsymCurve1(u.g, toe.g, shoulder.g),
        filmAsymCurve1(u.b, toe.b, shoulder.b)
    );
}

inline bool outOfSRGB(float3 c) {
    return c.r < -1e-5f || c.g < -1e-5f || c.b < -1e-5f || c.r > 1.00001f || c.g > 1.00001f || c.b > 1.00001f;
}

inline float3 oklchGamutCompress(float3 rgb, float strength, float lumaKnee) {
    if (strength <= 1e-4f) return rgb;
    float3 inPos = max(rgb, float3(0.0f, 0.0f, 0.0f));
    float3 lab = linearSRGBToOKLab(inPos);
    float L = lab.x;
    float C = length(float2(lab.y, lab.z));
    float h = safeAtan2(lab.z, lab.y);
    float cosH = cos(h);
    float sinH = sin(h);

    float Lc = L;
    if (L > lumaKnee && lumaKnee < 0.999f) {
        float span = max(1.0f - lumaKnee, 1e-4f);
        Lc = lumaKnee + span * safeTanh((L - lumaKnee) / span);
    }

    float3 probe = okLabToLinearSRGB(float3(Lc, C * cosH, C * sinH));
    float3 compRGB = probe;
    if (C > 1e-5f && outOfSRGB(probe)) {
        float lo = 0.0f;
        float hi = C;
        [unroll]
        for (int i = 0; i < 8; ++i) {
            float mid = 0.5f * (lo + hi);
            float3 cand = okLabToLinearSRGB(float3(Lc, mid * cosH, mid * sinH));
            if (outOfSRGB(cand)) hi = mid;
            else lo = mid;
        }
        float cMax = max(lo, 1e-5f);
        float kc = 0.80f * cMax;
        float cSpan = max(cMax - kc, 1e-5f);
        float cNew = C > kc ? (kc + cSpan * safeTanh((C - kc) / cSpan)) : C;
        compRGB = clamp(okLabToLinearSRGB(float3(Lc, cNew * cosH, cNew * sinH)), float3(0.0f, 0.0f, 0.0f), float3(1.0f, 1.0f, 1.0f));
    } else if (L != Lc || outOfSRGB(rgb)) {
        compRGB = clamp(probe, float3(0.0f, 0.0f, 0.0f), float3(1.0f, 1.0f, 1.0f));
    } else {
        compRGB = rgb;
    }
    return lerp(rgb, compRGB, clamp(strength, 0.0f, 1.0f));
}

[numthreads(16, 16, 1)]
void film_print_expose_density(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex0.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 px = srcTex0[gid.xy];
    float3 inset = max(mulMat3(px.rgb, u_insetRow0, u_insetRow1, u_insetRow2), float3(1e-5f, 1e-5f, 1e-5f));
    float3 xRaw = log2(inset / 0.18f) + u_exposureAndLatitude.x;
    float3 xLog = filmLatitudeMap3(xRaw, u_exposureAndLatitude.w, u_exposureAndLatitude.y, u_exposureAndLatitude.z);
    float3 d = filmAsymCurve3(xLog * u_filmGamma.rgb, u_filmToe.rgb, u_filmShoulder.rgb);
    dstTex0[gid.xy] = float4(xLog, px.a);
    dstTex1[gid.xy] = float4(d, 1.0f);
}

[numthreads(16, 16, 1)]
void film_print_blur_h(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex0.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    int r = clamp(u_radius, 1, 14);
    float inv2s2 = 0.5f / max(u_sigma * u_sigma, 0.25f);
    float3 acc = float3(0.0f, 0.0f, 0.0f);
    float wSum = 0.0f;
    for (int dx = -r; dx <= r; ++dx) {
        float wt = exp(-float(dx * dx) * inv2s2);
        acc += readClamped(srcTex0, int2(gid.xy) + int2(dx, 0)).rgb * wt;
        wSum += wt;
    }
    dstTex0[gid.xy] = float4(acc / max(wSum, 1e-6f), 1.0f);
}

[numthreads(16, 16, 1)]
void film_print_blur_v(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex0.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    int r = clamp(u_radius, 1, 14);
    float inv2s2 = 0.5f / max(u_sigma * u_sigma, 0.25f);
    float3 acc = float3(0.0f, 0.0f, 0.0f);
    float wSum = 0.0f;
    for (int dy = -r; dy <= r; ++dy) {
        float wt = exp(-float(dy * dy) * inv2s2);
        acc += readClamped(srcTex0, int2(gid.xy) + int2(0, dy)).rgb * wt;
        wSum += wt;
    }
    dstTex0[gid.xy] = float4(acc / max(wSum, 1e-6f), 1.0f);
}

[numthreads(16, 16, 1)]
void film_print_develop_print(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex0.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    int2 c = int2(gid.xy) + int2(u_offsetX, u_offsetY);
    float4 orig = readClamped(srcTex0, c);
    float3 xLog = readClamped(srcTex1, c).rgb;
    float3 dLocal = readClamped(srcTex2, c).rgb;
    float3 dBlur = readClamped(srcTex3, c).rgb;

    // 1) Zero-gray-bias DIR interimage color separation + chemical adjacency edge contrast
    float3 dRef = lerp(dLocal, dBlur, u_dirParams.z);
    float3 cross = float3(
        dot(u_dirRow0.xyz, dRef) - u_dirRow0.w * dRef.x,
        dot(u_dirRow1.xyz, dRef) - u_dirRow1.w * dRef.y,
        dot(u_dirRow2.xyz, dRef) - u_dirRow2.w * dRef.z
    );
    float3 edge = dLocal - dBlur;
    float3 xEff = xLog - u_dirParams.x * cross + u_dirParams.y * edge;
    float3 dNeg = filmAsymCurve3(xEff * u_devFilmGamma.rgb, u_devFilmToe.rgb, u_devFilmShoulder.rgb);

    // 2) Enlarger printer filter (Log offset) + Paper pre-flash + Paper H&D characteristic curve
    float3 xPaper = u_printTone.x * (dNeg + u_printerOffset.rgb) + u_printTone.y;
    float3 ePaper = 0.18f * exp2(clamp(xPaper, -12.0f, 12.0f)) + max(u_preFlash.rgb, float3(0.0f, 0.0f, 0.0f));
    float3 pLog = log2(max(ePaper, float3(1e-5f, 1e-5f, 1e-5f)) / 0.18f);
    float3 pOut = filmAsymCurve3(pLog, u_paperToe.rgb, u_paperShoulder.rgb);
    float3 linOut = 0.18f * exp2(clamp(pOut, -12.0f, 12.0f));

    // 3) Beer-Lambert subtractive optical density saturation boost (preserving >1.0 HDR headroom)
    if (abs(u_printTone.z) > 1e-4f) {
        float hdrScale = max(1.0f, max(linOut.r, max(linOut.g, linOut.b)));
        float3 norm = clamp(linOut / hdrScale, 1e-5f, 1.0f);
        float3 optD = -log10(norm);
        float meanD = dot(optD, LUMA_W);
        float3 modD = max(meanD + (optD - meanD) * (1.0f + u_printTone.z), float3(0.0f, 0.0f, 0.0f));
        linOut = pow(float3(10.0f, 10.0f, 10.0f), -modD) * hdrScale;
    }

    // 4) Partial Outset + OKLCH hue-preserving gamut compression
    linOut = mulMat3(linOut, u_outsetRow0, u_outsetRow1, u_outsetRow2);
    linOut = oklchGamutCompress(linOut, u_printTone.w, u_preFlash.w);

    float strength = clamp(u_printerOffset.w, 0.0f, 1.0f);
    float3 outRGB = lerp(orig.rgb, linOut, strength);
    dstTex0[gid.xy] = float4(outRGB, orig.a);
}

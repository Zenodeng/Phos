#include "common_color.hlsli"

cbuffer LensUniforms : register(b0) {
    float4 u_dist;      // (modelType: 0=none,1=poly3,2=poly5,3=ptlens; p0(k1/a); p1(k2/b); p2(c))
    float4 u_tca;       // (modelType: 0=none,1=linear,2=poly3; vr_or_kr; vb_or_kb; 0)
    float4 u_tcaPoly;   // (cr, br, cb, bb)
    float4 u_vig;       // (enabled; k1; k2; k3)
    float4 u_scale;     // (lensScale = cropRatio / autoScale, invAspectRatio, halfMinPx, ptlensConstant)
    float4 u_cropFlags; // (applyDistortion, applyTCA, applyVig, 0)
};

cbuffer GeometryUniforms : register(b0) {
    float4 u_homRow0;   // invH row 0 (mapped normalized src uv -> dst uv)
    float4 u_homRow1;
    float4 u_homRow2;   // (h20, h21, h22, hasHomography)
    float4 u_cropRect;  // (cropX, cropY_topDown, cropW, cropH)
    float4 u_xform;     // (rotQuarters 0..3, flipped 0/1, sinTheta, cosTheta)
    float4 u_dims;      // (srcW, srcH, inscribedScale, dstW / max(1, dstH))
};

SamplerState linearClamp : register(s0);
Texture2D<float4> srcTex : register(t0);
RWTexture2D<float4> dstTex : register(u0);

float3 sampleSrcBilinear(float2 uv) {
    return srcTex.SampleLevel(linearClamp, clamp(uv, 0.0f, 1.0f), 0).rgb;
}

float evalDistortionRadius(float r, float4 dist, float ptlensConstant) {
    int m = int(dist.x + 0.5f);
    if (m == 1) {
        // poly3: rd = r * (1 - k1 + k1 * r^2)
        float k1 = dist.y;
        return r * (1.0f - k1 + k1 * r * r);
    } else if (m == 2) {
        // poly5: rd = r * (1 + k1*r^2 + k2*r^4)
        float r2 = r * r;
        return r * (1.0f + dist.y * r2 + dist.z * r2 * r2);
    } else if (m == 3) {
        // ptlens: rd = r * (a*r^3 + b*r^2 + c*r + (1 - a - b - c))
        float a = dist.y, b = dist.z, c = dist.w;
        float d = ptlensConstant;
        return r * (((a * r + b) * r + c) * r + d);
    }
    return r;
}

[numthreads(16, 16, 1)]
void phos_lens(uint3 gid : SV_DispatchThreadID) {
    uint uw, uh;
    dstTex.GetDimensions(uw, uh);
    if (gid.x >= uw || gid.y >= uh) return;

    float w = float(uw), h = float(uh);
    float2 px = float2(gid.xy) + 0.5f;
    float halfMin = max(1.0f, 0.5f * min(w, h));
    float2 center = float2(w * 0.5f, h * 0.5f);

    float autoScale = max(u_scale.x, 0.25f);
    float cropRatio = max(u_cropFlags.w, 0.25f);
    float2 dCam = (px - center) / (halfMin * autoScale);
    float2 d = dCam / cropRatio;
    float r = length(d);

    float rd = (u_cropFlags.x > 0.5f && r > 1e-6f) ? evalDistortionRadius(r, u_dist, u_scale.w) : r;
    float factor = (r > 1e-6f) ? (rd / r) : 1.0f;

    float2 dDist = (d * factor) * cropRatio;

    float2 uvG = (dDist * halfMin + center) / float2(w, h);
    float2 uvR = uvG;
    float2 uvB = uvG;

    int tcaType = int(u_tca.x + 0.5f);
    if (u_cropFlags.y > 0.5f && tcaType > 0) {
        float rd2 = rd * rd;
        float scaleR = 1.0f;
        float scaleB = 1.0f;
        if (tcaType == 1) {
            scaleR = u_tca.y;
            scaleB = u_tca.z;
        } else {
            // poly3: r * (br*r^2 + cr*r + vr)
            scaleR = u_tcaPoly.y * rd2 + u_tcaPoly.x * rd + u_tca.y;
            scaleB = u_tcaPoly.w * rd2 + u_tcaPoly.z * rd + u_tca.z;
        }
        uvR = (dDist * scaleR * halfMin + center) / float2(w, h);
        uvB = (dDist * scaleB * halfMin + center) / float2(w, h);
    }

    float rCh = sampleSrcBilinear(uvR).r;
    float gCh = sampleSrcBilinear(uvG).g;
    float bCh = sampleSrcBilinear(uvB).b;
    float alpha = srcTex.SampleLevel(linearClamp, clamp(uvG, 0.0f, 1.0f), 0).a;

    float3 rgb = float3(rCh, gCh, bCh);

    if (u_cropFlags.z > 0.5f && u_vig.x > 0.5f) {
        // Lensfun PA vignetting: I_out = I_in / (1 + k1*r^2 + k2*r^4 + k3*r^6)
        float diagHalf = max(1.0f, 0.5f * length(float2(w, h)));
        float rv = length(px - center) / diagHalf;
        float rv2 = rv * rv;
        float den = 1.0f + u_vig.y * rv2 + u_vig.z * rv2 * rv2 + u_vig.w * rv2 * rv2 * rv2;
        float gain = clamp(1.0f / max(den, 0.15f), 0.2f, 4.0f);
        rgb *= gain;
    }

    dstTex[gid.xy] = float4(max(rgb, 0.0f), alpha);
}

[numthreads(16, 16, 1)]
void geometry_warp(uint3 gid : SV_DispatchThreadID) {
    uint uw, uh;
    dstTex.GetDimensions(uw, uh);
    if (gid.x >= uw || gid.y >= uh) return;

    // Destination normalized coordinate [0,1] (Y down)
    float2 dstUV = (float2(gid.xy) + 0.5f) / float2(max(1u, uw), max(1u, uh));

    // 1) Map cropped region back to post-straighten normalized [0,1]
    float2 cropUV = float2(
        u_cropRect.x + dstUV.x * u_cropRect.z,
        u_cropRect.y + dstUV.y * u_cropRect.w
    );

    // 2) Undo straighten + inscribedCrop scale around center (0.5, 0.5)
    float srcW = max(1.0f, u_dims.x);
    float srcH = max(1.0f, u_dims.y);
    float rotQ = u_xform.x; // 0, 1 (90 CW), 2 (180), 3 (270 CW)
    uint iq = uint(max(rotQ, 0.0f) + 0.5f) & 3u;
    float orientW = (iq == 1u || iq == 3u) ? srcH : srcW;
    float orientH = (iq == 1u || iq == 3u) ? srcW : srcH;

    float2 pxCentered = (cropUV - 0.5f) * float2(orientW, orientH);
    float ins = max(0.05f, u_dims.z);
    pxCentered *= ins;

    float sT = u_xform.z;
    float cT = u_xform.w;
    float2 unrotPx = float2(
        pxCentered.x * cT + pxCentered.y * sT,
        -pxCentered.x * sT + pxCentered.y * cT
    );
    float2 orientUV = unrotPx / float2(orientW, orientH) + 0.5f;

    // 3) Inverse perspective homography in oriented normalized UV [0,1]
    float2 perspUV = orientUV;
    if (u_homRow2.w > 0.5f) {
        float hx = u_homRow0.x * orientUV.x + u_homRow0.y * orientUV.y + u_homRow0.z;
        float hy = u_homRow1.x * orientUV.x + u_homRow1.y * orientUV.y + u_homRow1.z;
        float hw = u_homRow2.x * orientUV.x + u_homRow2.y * orientUV.y + u_homRow2.z;
        perspUV = abs(hw) > 1e-6f ? float2(hx / hw, hy / hw) : float2(-1.0f, -1.0f);
    }

    // 4) Undo flip and CW 90*iq rotation back to source UV
    float2 u = perspUV;
    if (u_xform.y > 0.5f) {
        u.x = 1.0f - u.x;
    }
    float2 srcUV = u;
    if (iq == 1u) {
        // 90 CW: dst(x, y) came from src(y, 1 - x)
        srcUV = float2(u.y, 1.0f - u.x);
    } else if (iq == 2u) {
        srcUV = float2(1.0f - u.x, 1.0f - u.y);
    } else if (iq == 3u) {
        // 270 CW: dst(x, y) came from src(1 - y, x)
        srcUV = float2(1.0f - u.y, u.x);
    }

    if (srcUV.x < 0.0f || srcUV.x > 1.0f || srcUV.y < 0.0f || srcUV.y > 1.0f) {
        dstTex[gid.xy] = float4(0.0f, 0.0f, 0.0f, 1.0f);
        return;
    }

    float4 sampled = srcTex.SampleLevel(linearClamp, srcUV, 0);
    dstTex[gid.xy] = sampled;
}

Texture2D<float4> afterTex : register(t1);

[numthreads(16, 16, 1)]
void split_compare(uint3 gid : SV_DispatchThreadID) {
    uint uw, uh;
    dstTex.GetDimensions(uw, uh);
    if (gid.x >= uw || gid.y >= uh) return;
    float u = (float(gid.x) + 0.5f) / float(max(1u, uw));
    // u_dims.z carries splitPos [0.05..0.95]
    dstTex[gid.xy] = (u < u_dims.z) ? srcTex[gid.xy] : afterTex[gid.xy];
}

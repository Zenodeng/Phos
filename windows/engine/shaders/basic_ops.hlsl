#include "common_color.hlsli"

cbuffer BasicColorUniforms : register(b0) {
    float4 u_wbGains;         // (r, g, b, enabled)
    float4 u_tempTint;        // (tempScaleR, tempScaleG, tempScaleB, enabled)
    float4 u_calibRow0;       // (m00, m01, m02, enabled)
    float4 u_calibRow1;       // (m10, m11, m12, 0)
    float4 u_calibRow2;       // (m20, m21, m22, 0)
    float4 u_toneBasic;       // (exposureEV, vibrance, saturation, caAmountNorm)
    float4 u_monoWeights;     // (mr, mg, mb, monoEnabled)
    float4 u_effects;         // (vignette, vignetteStart, purpleFringe, hdrAmt)
    float4 u_hdrFlags;        // (hdrEnabled, 0, 0, 0)
};

cbuffer BlurUniforms : register(b0) {
    float u_sigma;
    int u_radius;
    int u_horizontal;
    float u_maskPower;
    float4 u_params; // sharpen: (amt, edgeMaskStrength, 0, 0); halation: (amt, threshold, 0, 0); blend: (invert, 0, 0, 0)
};

SamplerState linearClamp : register(s0);
Texture2D<float4> srcTex : register(t0);
Texture2D<float4> auxTex : register(t1);
Texture3D<float4> lut3D : register(t1);
Texture2D<float4> maskTex : register(t2);
RWTexture2D<float4> dstTex : register(u0);

inline float3 sampleBilinear(Texture2D<float4> tex, float2 uv) {
    return tex.SampleLevel(linearClamp, clamp(uv, 0.0f, 1.0f), 0).rgb;
}

[numthreads(16, 16, 1)]
void basic_pre_stage(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float2 uv = (float2(gid.xy) + 0.5f) / float2(w, h);
    float4 px = srcTex[gid.xy];
    float3 rgb = px.rgb;

    // 1) White balance gains
    if (u_wbGains.w > 0.5f) {
        rgb *= u_wbGains.rgb;
    }

    // 2) Lateral CA (R/B counter-scaled around center)
    float ca = u_toneBasic.w;
    if (abs(ca) > 1e-6f) {
        float2 centered = uv - 0.5f;
        float rScale = 1.0f / (1.0f + ca * 0.0012f);
        float bScale = 1.0f / (1.0f - ca * 0.0012f);
        rgb.r = sampleBilinear(srcTex, 0.5f + centered * rScale).r * (u_wbGains.w > 0.5f ? u_wbGains.r : 1.0f);
        rgb.b = sampleBilinear(srcTex, 0.5f + centered * bScale).b * (u_wbGains.w > 0.5f ? u_wbGains.b : 1.0f);
    }

    // 3) Purple fringe suppression
    if (u_effects.z > 1e-4f) {
        float k = clamp(u_effects.z, 0.0f, 1.0f) * 0.85f;
        float3 p = toPerceptual(clamp(rgb, 0.0f, 1.0f));
        float y = dot(p, LUMA_W);
        float bl = p.b - (p.r + p.g) * 0.5f;
        float w1 = clamp((y - 0.55f) / 0.1f, 0.0f, 1.0f);
        float w2 = clamp((bl - 0.05f) / 0.08f, 0.0f, 1.0f);
        float wf = w1 * w2 * k;
        if (wf > 1e-4f && max(rgb.r, max(rgb.g, rgb.b)) <= 1.0f) {
            float gr = clamp(y, 0.0f, 1.0f);
            rgb = toLinear(lerp(p, float3(gr, gr, gr), wf));
        }
    }

    // 4) Temperature / Tint approximation in linear space
    if (u_tempTint.w > 0.5f) {
        rgb *= u_tempTint.rgb;
    }

    // 5) 3x3 Camera Calibration matrix (row-normalized)
    if (u_calibRow0.w > 0.5f) {
        rgb = float3(
            dot(u_calibRow0.xyz, rgb),
            dot(u_calibRow1.xyz, rgb),
            dot(u_calibRow2.xyz, rgb)
        );
    }

    // 6) Exposure
    if (abs(u_toneBasic.x) > 1e-5f) {
        rgb *= exp2(u_toneBasic.x);
    }

    // 7) Vibrance (boost low-saturation colors while protecting skin & high-sat)
    if (abs(u_toneBasic.y) > 1e-4f) {
        float vib = u_toneBasic.y;
        float mx = max(rgb.r, max(rgb.g, rgb.b));
        float mn = min(rgb.r, min(rgb.g, rgb.b));
        float avg = (rgb.r + rgb.g + rgb.b) / 3.0f;
        float sat = mx > 1e-4f ? (mx - mn) / max(mx, 1.0f) : 0.0f;
        float skinDamp = (rgb.r > rgb.g && rgb.g > rgb.b) ? 0.55f : 1.0f;
        float amt = vib * (1.0f - clamp(sat, 0.0f, 1.0f)) * skinDamp * 0.75f;
        rgb = max(rgb + (rgb - avg) * amt, float3(0.0f, 0.0f, 0.0f));
    }

    // 8) Saturation
    if (abs(u_toneBasic.z) > 1e-4f) {
        float y = dot(rgb, LUMA_W);
        float satScale = max(0.0f, 1.0f + u_toneBasic.z * 0.5f);
        rgb = lerp(float3(y, y, y), rgb, satScale);
    }

    // 9) HDR Highlight/Shadow compression
    if (u_hdrFlags.x > 0.5f) {
        float amt = clamp(u_effects.w, 0.0f, 1.0f);
        float y = max(dot(rgb, LUMA_W), 1e-5f);
        float py = toPerceptual1(y);
        float hiPull = smoothstep(0.45f, 1.0f, py) * amt * 0.42f;
        float shLift = (1.0f - smoothstep(0.0f, 0.5f, py)) * (amt * 0.8f - 0.1f) * 0.35f;
        float newPy = clamp(py - hiPull + shLift, 0.0f, 1.25f);
        rgb *= toLinear1(newPy) / y;
    }

    dstTex[gid.xy] = float4(rgb, px.a);
}

[numthreads(16, 16, 1)]
void basic_post_stage(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 px = srcTex[gid.xy];
    float3 rgb = px.rgb;

    // Mono B&W channel mix
    if (u_monoWeights.w > 0.5f) {
        float gray = dot(rgb, u_monoWeights.xyz);
        rgb = float3(gray, gray, gray);
    }

    // Vignette
    if (abs(u_effects.x) > 1e-4f) {
        float2 uv = (float2(gid.xy) + 0.5f) / float2(w, h);
        float2 d = (uv - 0.5f) * 2.0f;
        float aspect = float(w) / max(float(h), 1.0f);
        if (aspect >= 1.0f) d.x *= aspect; else d.y /= aspect;
        float dist = length(d) / max(length(float2(max(aspect, 1.0f), max(1.0f / aspect, 1.0f))), 1.0f);
        float startR = 0.25f + u_effects.y * 0.55f;
        float falloff = smoothstep(startR * 0.6f, max(startR + 0.35f, 0.5f), dist);
        float vig = u_effects.x;
        float gain = vig < 0.0f ? max(0.05f, 1.0f + vig * 0.85f * falloff)
                                : (1.0f + vig * 0.75f * falloff);
        rgb *= gain;
    }

    dstTex[gid.xy] = float4(rgb, px.a);
}

[numthreads(16, 16, 1)]
void clut_apply_3d(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 px = srcTex[gid.xy];
    float3 rgb = px.rgb;
    float strength = clamp(u_params.x, 0.0f, 1.0f);

    if (u_params.z > 0.5f) {
        // Linear working-space 3D LUT mode (used by DCP Camera Profiles and Soft Proofing)
        float dim = u_params.y > 1.5f ? u_params.y : 33.0f;
        float3 linIn = clamp(rgb, 0.0f, 1.0f);
        float3 uvw = (linIn * (dim - 1.0f) + 0.5f) / dim;
        float3 mapped = lut3D.SampleLevel(linearClamp, uvw, 0).rgb;
        float3 outLin = lerp(linIn, mapped, strength);
        if (u_params.w < 0.5f) {
            outLin = float3(
                rgb.r > 1.0f ? (outLin.r + (rgb.r - 1.0f)) : outLin.r,
                rgb.g > 1.0f ? (outLin.g + (rgb.g - 1.0f)) : outLin.g,
                rgb.b > 1.0f ? (outLin.b + (rgb.b - 1.0f)) : outLin.b
            );
        }
        dstTex[gid.xy] = float4(max(outLin, float3(0.0f, 0.0f, 0.0f)), px.a);
        return;
    }

    float3 p = clamp(toPerceptual(max(rgb, float3(0.0f, 0.0f, 0.0f))), 0.0f, 1.0f);
    // Exact half-texel center lookup for 64^3 3D LUT + live strength blend in perceptual domain
    float3 uvw = (p * 63.0f + 0.5f) / 64.0f;
    float3 mapped = lut3D.SampleLevel(linearClamp, uvw, 0).rgb;
    float3 blendedP = lerp(p, mapped, strength);
    float3 lin = toLinear(blendedP);
    rgb = float3(rgb.r <= 1.0f && rgb.r >= 0.0f ? lin.r : rgb.r,
                 rgb.g <= 1.0f && rgb.g >= 0.0f ? lin.g : rgb.g,
                 rgb.b <= 1.0f && rgb.b >= 0.0f ? lin.b : rgb.b);
    dstTex[gid.xy] = float4(rgb, px.a);
}

[numthreads(16, 16, 1)]
void gaussian_blur_pass(uint3 gid : SV_DispatchThreadID) {
    uint uw, uh;
    dstTex.GetDimensions(uw, uh);
    int w = int(uw), h = int(uh);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    int r = clamp(u_radius, 1, 48);
    float sigma = max(u_sigma, 0.4f);
    float inv2s2 = 1.0f / (2.0f * sigma * sigma);
    float3 sum = float3(0.0f, 0.0f, 0.0f);
    float wSum = 0.0f;

    for (int i = -r; i <= r; ++i) {
        float wt = exp(-float(i * i) * inv2s2);
        int2 c = u_horizontal != 0
            ? int2(clamp(int(gid.x) + i, 0, w - 1), int(gid.y))
            : int2(int(gid.x), clamp(int(gid.y) + i, 0, h - 1));
        sum += srcTex[uint2(c)].rgb * wt;
        wSum += wt;
    }
    dstTex[gid.xy] = float4(sum / max(wSum, 1e-5f), srcTex[gid.xy].a);
}

[numthreads(16, 16, 1)]
void unsharp_apply(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 orig = srcTex[gid.xy];
    float3 blurred = auxTex[gid.xy].rgb;
    float3 diff = orig.rgb - blurred;
    float mask = 1.0f;
    if (u_params.y > 0.001f) {
        float edge = dot(abs(diff), LUMA_W);
        mask = clamp(safePow1(edge * 10.0f, u_maskPower), 0.0f, 1.0f);
        mask = lerp(1.0f, mask, clamp(u_params.y, 0.0f, 1.0f));
    }
    float3 outRGB = orig.rgb + diff * (u_params.x * mask);
    dstTex[gid.xy] = float4(max(outRGB, float3(0.0f, 0.0f, 0.0f)), orig.a);
}

[numthreads(16, 16, 1)]
void halation_extract(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float3 rgb = max(srcTex[gid.xy].rgb, float3(0.0f, 0.0f, 0.0f));
    float y = dot(toPerceptual(min(rgb, float3(1.0f, 1.0f, 1.0f))), LUMA_W);
    float thresh = 0.30f + clamp(u_params.y, 0.0f, 1.0f) * 0.65f;
    float weight = clamp((y - thresh) / 0.08f + 0.5f, 0.0f, 1.0f);
    dstTex[gid.xy] = float4(rgb * weight, 1.0f);
}

[numthreads(16, 16, 1)]
void halation_screen_blend(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 orig = srcTex[gid.xy];
    float3 glow = max(auxTex[gid.xy].rgb, float3(0.0f, 0.0f, 0.0f));
    glow *= float3(1.0f, 0.38f, 0.16f) * clamp(u_params.x, 0.0f, 1.0f);
    float3 base = max(orig.rgb, float3(0.0f, 0.0f, 0.0f));
    // Screen blend that preserves HDR highlights smoothly
    float3 screened = base + glow - min(base, 1.0f) * min(glow, 1.0f);
    dstTex[gid.xy] = float4(screened, orig.a);
}

[numthreads(16, 16, 1)]
void mask_blend_local(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    dstTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float4 basePx = srcTex[gid.xy];
    float4 adjPx = auxTex[gid.xy];
    float a = saturate(maskTex[gid.xy].r);
    dstTex[gid.xy] = float4(lerp(basePx.rgb, adjPx.rgb, a), basePx.a);
}

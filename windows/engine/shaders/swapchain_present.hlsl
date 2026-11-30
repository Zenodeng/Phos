#include "common_color.hlsli"

cbuffer PresentUniforms : register(b0) {
    float4 u_imageRectNorm;   // (x, y, w, h) in normalized viewport coordinates [0..1]
    float4 u_flags;           // (edrEnabled, sdrWhiteNitsRatio, isBGRA8Output, zoomScale)
};

Texture2D<float4> canvasTex : register(t0);
SamplerState linearClamp : register(s0);

struct VSOut {
    float4 pos : SV_Position;
    float2 uv  : TEXCOORD0;
};

VSOut VSMain(uint vid : SV_VertexID) {
    // Fullscreen triangle (3 vertices covering [-1..1])
    float2 uv = float2((vid << 1) & 2, vid & 2);
    VSOut o;
    o.pos = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    o.uv = uv;
    return o;
}

float4 PSMain(VSOut i) : SV_Target {
    // Map viewport UV into image UV
    float2 imgUV = (i.uv - u_imageRectNorm.xy) / max(u_imageRectNorm.zw, float2(1e-5f, 1e-5f));
    if (imgUV.x < 0.0f || imgUV.x > 1.0f || imgUV.y < 0.0f || imgUV.y > 1.0f) {
        // Phos dark canvas surround (#0E0E0E -> linear ~0.0046), scaled to desktop SDR white on scRGB
        float whiteScale = max(u_flags.y, 1.0f);
        float bg = u_flags.z > 0.5f ? 0.055f : (0.0046f * whiteScale);
        return float4(bg, bg, bg, 1.0f);
    }

    float3 lin = canvasTex.SampleLevel(linearClamp, imgUV, 0).rgb;
    float whiteScale = max(u_flags.y, 1.0f);
    if (u_flags.x > 0.5f && u_flags.z < 0.5f) {
        // scRGB Extended Linear sRGB (1.0 = 80 nits; scale by sdrWhiteNits/80 if set)
        return float4(lin * whiteScale, 1.0f);
    }

    // Soft highlight rolloff when displaying HDR values on SDR swapchain or SDR mode on scRGB
    float peak = max(lin.r, max(lin.g, lin.b));
    if (peak > 1.0f) {
        float knee = 0.85f;
        float ex = peak - knee;
        float comp = knee + ex / (1.0f + ex * 1.6f);
        lin *= comp / peak;
    }
    lin = clamp(lin, 0.0f, 1.0f);
    if (u_flags.z > 0.5f) {
        return float4(toPerceptual(lin), 1.0f);
    }
    return float4(lin * whiteScale, 1.0f);
}

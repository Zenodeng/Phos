#include "common_color.hlsli"

cbuffer GuidedFilterPackUniforms : register(b0) {
    float u_scaleX;
    float u_scaleY;
    int u_inOriginX;
    int u_inOriginY;
    int u_selfGuided;
    int3 _padPack;
};

cbuffer BoxPassUniforms : register(b0) {
    int u_radius;
    int3 _padBox;
};

cbuffer GuidedCoeffUniforms : register(b0) {
    float u_eps;
    float3 _padCoeff;
};

cbuffer OffsetUniforms : register(b0) {
    int2 u_offset;
    int2 _padOff;
};

SamplerState linearClamp : register(s0);
Texture2D<float4> tex0 : register(t0);
Texture2D<float4> tex1 : register(t1);
RWTexture2D<float4> outTex : register(u0);

[numthreads(16, 16, 1)]
void gf_pack(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    outTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float2 uv = (float2(gid.xy) + 0.5f) / float2(w, h);
    float4 g4 = tex0.SampleLevel(linearClamp, uv, 0);
    float I = clamp(toPerceptual1(max(dot(g4.rgb, LUMA_W), 0.0f)), 0.0f, 1.5f);
    float p = I;
    if (u_selfGuided == 0) {
        p = clamp(tex1.SampleLevel(linearClamp, uv, 0).r, 0.0f, 1.5f);
    }
    outTex[gid.xy] = float4(I, p, I * I, I * p);
}

[numthreads(16, 16, 1)]
void gf_pack_logluma(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    outTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float2 uv = (float2(gid.xy) + 0.5f) / float2(w, h);
    float3 rgb = max(tex0.SampleLevel(linearClamp, uv, 0).rgb, float3(0.0f, 0.0f, 0.0f));
    float y = max(dot(rgb, LUMA_W), 1e-4f);
    float L = clamp((log2(y) + 10.0f) / 14.0f, 0.0f, 1.5f);
    outTex[gid.xy] = float4(L, L, L * L, L * L);
}

[numthreads(16, 16, 1)]
void gf_pack_darkchannel(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    outTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float2 uv = (float2(gid.xy) + 0.5f) / float2(w, h);
    float2 texel = 1.0f / float2(w, h);
    float dark = 1.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            float3 c = toPerceptual(clamp(tex0.SampleLevel(linearClamp, uv + float2(dx, dy) * texel, 0).rgb, 0.0f, 1.0f));
            dark = min(dark, min(c.r, min(c.g, c.b)));
        }
    }
    float3 c0 = toPerceptual(clamp(tex0.SampleLevel(linearClamp, uv, 0).rgb, 0.0f, 1.0f));
    float I = dot(c0, LUMA_W);
    outTex[gid.xy] = float4(I, dark, I * I, I * dark);
}

[numthreads(16, 16, 1)]
void gf_box_h(uint3 gid : SV_DispatchThreadID) {
    uint uw, uh;
    outTex.GetDimensions(uw, uh);
    int w = int(uw), h = int(uh);
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    int r = max(1, u_radius);
    float4 acc = float4(0.0f, 0.0f, 0.0f, 0.0f);
    int y = int(gid.y);
    for (int dx = -r; dx <= r; ++dx) {
        int x = clamp(int(gid.x) + dx, 0, w - 1);
        acc += tex0[uint2(x, y)];
    }
    outTex[gid.xy] = acc / float(2 * r + 1);
}

[numthreads(16, 16, 1)]
void gf_box_v(uint3 gid : SV_DispatchThreadID) {
    uint uw, uh;
    outTex.GetDimensions(uw, uh);
    int w = int(uw), h = int(uh);
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    int r = max(1, u_radius);
    float4 acc = float4(0.0f, 0.0f, 0.0f, 0.0f);
    int x = int(gid.x);
    for (int dy = -r; dy <= r; ++dy) {
        int y = clamp(int(gid.y) + dy, 0, h - 1);
        acc += tex0[uint2(x, y)];
    }
    outTex[gid.xy] = acc / float(2 * r + 1);
}

[numthreads(16, 16, 1)]
void gf_coeff(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    outTex.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;
    float4 m = tex0[gid.xy];
    float meanI = m.x, meanP = m.y, corrII = m.z, corrIp = m.w;
    float varI = max(corrII - meanI * meanI, 0.0f);
    float covIp = corrIp - meanI * meanP;
    float a = covIp / (varI + u_eps);
    float b = meanP - a * meanI;
    outTex[gid.xy] = float4(a, b, 0.0f, 1.0f);
}

[numthreads(16, 16, 1)]
void gf_apply_mask(uint3 gid : SV_DispatchThreadID) {
    uint dw, dh, gw, gh;
    outTex.GetDimensions(dw, dh);
    if (gid.x >= dw || gid.y >= dh) return;
    tex0.GetDimensions(gw, gh);
    float2 uv = (float2(int2(gid.xy) + u_offset) + 0.5f) / float2(gw, gh);
    float4 ab = tex1.SampleLevel(linearClamp, uv, 0);
    float4 g4 = readClamped(tex0, int2(gid.xy) + u_offset);
    float I = clamp(toPerceptual1(max(dot(g4.rgb, LUMA_W), 0.0f)), 0.0f, 1.5f);
    float q = clamp(ab.x * I + ab.y, 0.0f, 1.0f);
    outTex[gid.xy] = float4(q, q, q, 1.0f);
}

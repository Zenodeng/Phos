#include "common_color.hlsli"

cbuffer LocalToneUniforms : register(b0) {
    float u_highlights;
    float u_shadows;
    float u_whites;
    float u_blacks;
    int u_offsetX;
    int u_offsetY;
    int2 _pad;
};

SamplerState linearClamp : register(s0);
Texture2D<float4> srcTex : register(t0);
Texture2D<float4> meanCoeffTex : register(t1);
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

    if ((abs(u_highlights) > 1e-4f || abs(u_shadows) > 1e-4f) && y > 1e-5f) {
        float2 uv = (float2(int2(gid.xy) + int2(u_offsetX, u_offsetY)) + 0.5f) / float2(sw, sh);
        float4 ab = meanCoeffTex.SampleLevel(linearClamp, uv, 0);
        float L = clamp((log2(max(y, 1e-4f)) + 10.0f) / 14.0f, 0.0f, 1.5f);
        float baseL = ab.x * L + ab.y;
        float detailL = L - baseL;

        float baseLin = exp2(baseL * 14.0f - 10.0f);
        float basePerc = toPerceptual1(baseLin);

        float delta = 0.0f;
        if (abs(u_highlights) > 1e-4f) {
            float hw = smoothstep(0.38f, 0.92f, basePerc);
            if (u_highlights < 0.0f) {
                float extra = min(max(log2(max(baseLin, 1.0f)) * 0.35f, 0.0f), 1.5f) / 14.0f;
                delta += u_highlights * (0.10f + extra) * hw;
            } else {
                delta += u_highlights * 0.085f * hw;
            }
        }
        if (abs(u_shadows) > 1e-4f) {
            float swW = 1.0f - smoothstep(0.08f, 0.58f, basePerc);
            delta += u_shadows * 0.13f * swW;
        }

        float newBaseL = baseL + delta;
        float detailKeep = 1.0f + (u_highlights < 0.0f ? 0.08f * (-u_highlights) * smoothstep(0.5f, 1.0f, basePerc) : 0.0f);
        float newL = newBaseL + detailL * detailKeep;
        float newY = exp2(clamp(newL * 14.0f - 10.0f, -13.5f, 4.5f));
        float gain = clamp(newY / y, 0.05f, 12.0f);
        rgb *= gain;
    }

    if (abs(u_whites) > 1e-4f || abs(u_blacks) > 1e-4f) {
        float y2 = max(dot(rgb, LUMA_W), 0.0f);
        float pY = toPerceptual1(y2);
        float gain = 1.0f;
        if (abs(u_whites) > 1e-4f) {
            float ww = smoothstep(0.45f, 0.98f, pY);
            gain *= max(1.0f + u_whites * 0.42f * ww, 0.15f);
        }
        rgb *= gain;

        if (abs(u_blacks) > 1e-4f) {
            float3 safeRGB = max(rgb, float3(0.0f, 0.0f, 0.0f));
            float3 perc = toPerceptual(safeRGB);
            float3 percOrig = perc;
            if (u_blacks > 0.0f) {
                float lift = u_blacks * 0.095f;
                float3 w = 1.0f - smoothstep(float3(0.0f, 0.0f, 0.0f), float3(0.45f, 0.45f, 0.45f), perc);
                perc = perc + lift * w;
            } else {
                float crush = -u_blacks * 0.11f;
                float3 w = 1.0f - smoothstep(float3(0.0f, 0.0f, 0.0f), float3(0.38f, 0.38f, 0.38f), perc);
                perc = max(perc - crush * w, float3(0.0f, 0.0f, 0.0f));
            }
            float3 deltaLin = toLinear(min(perc, float3(1.0f, 1.0f, 1.0f))) - toLinear(min(percOrig, float3(1.0f, 1.0f, 1.0f)));
            bool3 inRange = (rgb <= 1.0f) && (rgb >= -0.0001f);
            rgb += float3(inRange.x ? deltaLin.x : 0.0f,
                          inRange.y ? deltaLin.y : 0.0f,
                          inRange.z ? deltaLin.z : 0.0f);
        }
    }

    dstTex[gid.xy] = float4(rgb, px.a);
}

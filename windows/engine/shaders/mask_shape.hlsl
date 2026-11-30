cbuffer MaskShapeUniforms : register(b0) {
    float4 u_endpoints;  // x0, y0, x1, y1 (y points up)
    float4 u_radial;     // x radius, y radius, feather, angle in radians
    float4 u_range;      // sampled RGB and color tolerance, or low/high/soft luminance
    int u_kind;         // linear=1, radial=2, color range=3, luminance range=4, brush=5, model matte=6
    int u_inverted;
    int u_legacyRadial;
    int u_pad;
};

Texture2D<float4> colorImage : register(t0);
Texture2D<float4> paintLayer : register(t1);
SamplerState linearClamp : register(s0);
RWTexture2D<float4> maskImage : register(u0);

float3 perceptualSrgb(float3 linearRgb) {
    float3 v = saturate(linearRgb);
    return lerp(12.92f * v, 1.055f * pow(v, 1.0f / 2.4f) - 0.055f, step(0.0031308f, v));
}

[numthreads(16, 16, 1)]
void main(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    maskImage.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;

    float2 dims = float2(w, h);
    float2 p = float2(gid.x + 0.5f, h - gid.y - 0.5f);
    float2 a = u_endpoints.xy * dims;
    float weight = 0;
    if (u_kind == 1) {
        float2 direction = u_endpoints.zw * dims - a;
        float t = dot(p - a, direction) / max(dot(direction, direction), 0.0001f);
        weight = 1.0f - smoothstep(0.0f, 1.0f, t);
    } else if (u_kind == 2) {
        float shortEdge = min(w, h);
        float2 delta = p - a;
        float feather = saturate(u_radial.z);
        if (u_legacyRadial != 0) {
            float radius = max(0.001f, u_radial.x) * shortEdge;
            float inner = radius * (1.0f - feather);
            float outer = max(inner + 1.0f, radius * (1.0f + 0.5f * feather));
            weight = 1.0f - saturate((length(delta) - inner) / (outer - inner));
        } else {
            float s = sin(u_radial.w), c = cos(u_radial.w);
            float2 local = float2(c * delta.x - s * delta.y, s * delta.x + c * delta.y);
            float2 axes = clamp(u_radial.xy, 0.003f, 4.0f) * shortEdge;
            float r = length(local / axes);
            weight = feather <= 0 ? (r <= 1 ? 1 : 0) : saturate((1.0f - r) / feather);
        }
    } else if (u_kind == 3) {
        float3 rgb = perceptualSrgb(colorImage[gid.xy].rgb);
        float tolerance = max(u_range.a, 0.02f);
        weight = saturate(1.5f - length(rgb - u_range.rgb) / tolerance);
    } else if (u_kind == 4) {
        float3 rgb = perceptualSrgb(colorImage[gid.xy].rgb);
        float luma = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
        float lo = min(u_range.x, u_range.y);
        float hi = max(u_range.x, u_range.y);
        float soft = max(u_range.z, 0.01f);
        weight = saturate(min((luma - lo + soft) / soft, (hi + soft - luma) / soft));
    }

    if (u_kind == 5 || u_kind == 6) {
        float2 uv = (float2(gid.xy) + 0.5f) / dims;
        weight = paintLayer.SampleLevel(linearClamp, uv, 0).r;
    }
    if (u_inverted != 0) weight = 1.0f - weight;
    maskImage[gid.xy] = float4(weight, weight, weight, 1.0f);
}

[numthreads(16, 16, 1)]
void mask_paint(uint3 gid : SV_DispatchThreadID) {
    uint w, h;
    maskImage.GetDimensions(w, h);
    if (gid.x >= w || gid.y >= h) return;
    float2 uv = (float2(gid.xy) + 0.5f) / float2(w, h);
    float4 paint = paintLayer.SampleLevel(linearClamp, uv, 0);
    float value = saturate(colorImage[gid.xy].r * (1.0f - paint.a) + paint.r);
    maskImage[gid.xy] = float4(value, value, value, 1.0f);
}

[numthreads(16, 16, 1)]
void mask_apply_alpha(uint3 gid : SV_DispatchThreadID) {
    uint width, height;
    maskImage.GetDimensions(width, height);
    if (gid.x >= width || gid.y >= height) return;
    float4 pixel = colorImage[gid.xy];
    pixel.a *= saturate(paintLayer[gid.xy].r);
    maskImage[gid.xy] = pixel;
}

[numthreads(16, 16, 1)]
void mask_red_overlay(uint3 gid : SV_DispatchThreadID) {
    uint width, height;
    maskImage.GetDimensions(width, height);
    if (gid.x >= width || gid.y >= height) return;
    float4 basePx = colorImage[gid.xy];
    float2 uv = (float2(gid.xy) + 0.5f) / float2(width, height);
    float m = saturate(paintLayer.SampleLevel(linearClamp, uv, 0).r);
    float a = m * 0.48f;
    float3 redTint = float3(0.92f, 0.025f, 0.032f);
    maskImage[gid.xy] = float4(lerp(basePx.rgb, redTint, a), basePx.a);
}

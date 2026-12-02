#version 460 core
#include <flutter/runtime_effect.glsl>

// Uniforms matching Dart FragmentShader slot order:
// 0, 1: uSize (width, height in logical px)
// 2: uRadius (corner radius in logical px)
// 3: uDark (1.0 = dark smoked obsidian glass, 0.0 = light frosted crystal glass)
// 4: uSelected (0.0..1.0 champagne gold active tint weight)
// 5: uHover (0.0..1.0 cursor hover specular illumination)
// 6, 7: uPointer (cursor local position in logical px)
// 8: uElevation (0.0 = recessed well, 1.0 = floating panel, 2.0 = crisp capsule pill)
// 9: uOpacity (surface body tint density, 0.0..1.0)
uniform vec2 uSize;
uniform float uRadius;
uniform float uDark;
uniform float uSelected;
uniform float uHover;
uniform vec2 uPointer;
uniform float uElevation;
uniform float uOpacity;

out vec4 fragColor;

float sdRoundBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

vec2 sdRoundBoxGrad(vec2 p, vec2 b, float r) {
  float eps = 0.75;
  float dx = sdRoundBox(p + vec2(eps, 0.0), b, r) - sdRoundBox(p - vec2(eps, 0.0), b, r);
  float dy = sdRoundBox(p + vec2(0.0, eps), b, r) - sdRoundBox(p - vec2(0.0, eps), b, r);
  vec2 g = vec2(dx, dy);
  float l = length(g);
  return l > 1e-4 ? g / l : vec2(0.0, -1.0);
}

float hash21(vec2 p) {
  p = fract(p * vec2(234.34, 435.345));
  p += dot(p, p + 34.23);
  return fract(p.x * p.y);
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 size = max(uSize, vec2(2.0));
  vec2 halfSize = size * 0.5;
  vec2 p = fragCoord - halfSize;
  float r = min(uRadius, min(halfSize.x, halfSize.y));

  float dist = sdRoundBox(p, halfSize, r);
  // Anti-aliased mask inside rounded rect
  float inside = 1.0 - smoothstep(-0.75, 0.75, dist);
  if (inside <= 0.001) {
    fragColor = vec4(0.0);
    return;
  }

  vec2 uv = fragCoord / size;
  vec2 normal = sdRoundBoxGrad(p, halfSize, r);

  // Distance inward from edge (0 at perimeter, positive inside)
  float edgeIn = max(-dist, 0.0);

  // Physically-inspired Liquid Glass optical bevel (curved meniscus thickness ~9-14px)
  float bevelWidth = mix(7.0, 14.0, clamp(uElevation * 0.5, 0.0, 1.0));
  float rimFactor = 1.0 - smoothstep(0.0, bevelWidth, edgeIn);
  float crispRim = 1.0 - smoothstep(0.0, 1.6, edgeIn);
  float innerCaustic = exp(-edgeIn * 0.28) * 0.65;

  // Directional key light from top-left + subtle warm floor bounce bottom-right
  vec2 keyDir = normalize(vec2(-0.52, -0.85));
  vec2 bounceDir = normalize(vec2(0.45, 0.89));
  float keySpec = pow(max(dot(normal, keyDir), 0.0), 1.6);
  float bounceSpec = pow(max(dot(normal, bounceDir), 0.0), 2.2);

  // Subtle top specular liquid meniscus sheen
  float topSheen = exp(-uv.y * 5.2) * (0.065 + 0.03 * uElevation);
  // Subtle concave refraction band along edges
  float refractionGlow = rimFactor * rimFactor * (0.28 + 0.55 * keySpec + 0.22 * bounceSpec);

  // Champagne gold brand accent #C9A876 = (0.788, 0.659, 0.463)
  vec3 gold = vec3(0.788, 0.659, 0.463);

  // Smoked obsidian dark glass vs crystal milk light glass
  vec3 darkBase = mix(vec3(0.072, 0.072, 0.078), vec3(0.045, 0.045, 0.050), uv.y);
  vec3 lightBase = mix(vec3(0.985, 0.985, 0.992), vec3(0.935, 0.938, 0.948), uv.y);
  vec3 baseColor = mix(lightBase, darkBase, uDark);

  // Apply champagne-gold optical wash when selected
  baseColor = mix(baseColor, mix(baseColor, gold, 0.24), uSelected);

  // Pointer-reactive interactive liquid specular highlight
  float pointerDist = length(fragCoord - uPointer);
  float pointerRadius = max(min(size.x, size.y) * 0.95, 72.0);
  float pointerGlow = uHover * exp(-(pointerDist * pointerDist) / (pointerRadius * pointerRadius * 0.35));
  float pointerRim = uHover * crispRim * exp(-pointerDist / (pointerRadius * 0.85));

  // Subtle chromatic dispersion along curved liquid glass perimeter
  float dispAngle = dot(normal, normalize(vec2(0.7, -0.7)));
  vec3 prism = vec3(
    0.5 + 0.5 * clamp(dispAngle, 0.0, 1.0),
    0.52,
    0.5 + 0.5 * clamp(-dispAngle, 0.0, 1.0)
  );
  vec3 rimTint = mix(
    mix(vec3(1.0), prism, 0.16),
    mix(vec3(1.0, 0.95, 0.86), gold, 0.55),
    uSelected
  );

  // Compose glass color
  vec3 color = baseColor;

  // Vertical glass body depth + top specular liquid sheen
  color += mix(vec3(0.03), vec3(0.16, 0.165, 0.18), uDark) * topSheen * (0.6 + 0.4 * uElevation);

  // Inner edge caustic refraction
  float causticStrength = mix(0.22, 0.12, uDark) * (0.55 + 0.45 * uElevation);
  color += rimTint * (refractionGlow * causticStrength + innerCaustic * keySpec * mix(0.09, 0.055, uDark));

  // Pointer interactive liquid sheen
  color += mix(vec3(1.0), gold, uSelected * 0.45) * (pointerGlow * mix(0.11, 0.085, uDark));

  // Crisp Fresnel 1px glass edge highlight (signature macOS Tahoe 26 liquid glass border)
  float borderIntensity = crispRim * (
    mix(0.28, 0.17, uDark)
    + keySpec * mix(0.48, 0.38, uDark)
    + bounceSpec * mix(0.22, 0.14, uDark)
    + pointerRim * 0.34
    + uSelected * 0.32
  );
  color = mix(color, rimTint, clamp(borderIntensity, 0.0, 0.92));

  // Micro-grain optical dithering (eliminates dark banding, feels tactile like etched glass)
  float grain = (hash21(fragCoord) - 0.5) * 0.012;
  color = clamp(color + grain, 0.0, 1.0);

  // Alpha: translucent body so live blurred/saturated photo shines through, denser crisp Fresnel rim
  float bodyAlpha = mix(uOpacity * 0.72, uOpacity, uDark);
  bodyAlpha += uSelected * 0.08 + pointerGlow * 0.05;
  float alpha = clamp(bodyAlpha + crispRim * (0.28 + keySpec * 0.25 + uSelected * 0.22), 0.0, 0.96);

  // Premultiplied output for Flutter FragmentShader
  float outA = alpha * inside;
  fragColor = vec4(color * outA, outA);
}

#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform vec2 uOffset;
uniform float uZoom;

out vec4 fragColor;

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 uv = (fragCoord - 0.5 * uSize) / max(min(uSize.x, uSize.y), 1.0);

  // Base Deep Space Black (#05070A = rgb(5, 7, 10) / 255.0)
  vec3 base = vec3(0.0196, 0.0275, 0.0392);

  // Subtle radial observatory depth vignette (keeps center calm, edges darker)
  float radial = length(uv);
  vec3 depthTint = vec3(0.008, 0.013, 0.022) * exp(-radial * radial * 2.2);
  vec3 col = base + depthTint;

  // Ultra-faint parallax background starfield dust (zero UI noise)
  vec2 worldCell = floor((fragCoord - uOffset * 0.12) / 64.0);
  vec2 localUv = fract((fragCoord - uOffset * 0.12) / 64.0) - 0.5;
  float h = hash21(worldCell);
  if (h > 0.92) {
    vec2 jitter = vec2(fract(h * 31.7) - 0.5, fract(h * 57.3) - 0.5) * 0.65;
    float d = length(localUv - jitter);
    float dust = smoothstep(0.035, 0.0, d) * 0.08 * clamp(uZoom * 0.8, 0.3, 1.0);
    col += vec3(0.72, 0.80, 0.92) * dust;
  }

  fragColor = vec4(col, 1.0);
}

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
  float minDim = max(min(uSize.x, uSize.y), 1.0);
  vec2 uv = (fragCoord - 0.5 * uSize) / minDim;

  // Base Deep Space Black (#05070A) + branchless rational vignette (no per-pixel exp/sqrt)
  vec3 base = vec3(0.0196, 0.0275, 0.0392);
  float r2 = dot(uv, uv);
  float vignette = 1.0 / (1.0 + r2 * 2.6);
  vec3 col = base + vec3(0.008, 0.013, 0.022) * vignette;

  // Ultra-faint parallax starfield dust (branchless)
  vec2 parallax = (fragCoord - uOffset * 0.12) * 0.015625; // / 64.0
  vec2 worldCell = floor(parallax);
  vec2 localUv = fract(parallax) - 0.5;
  float h = hash21(worldCell);
  float dustMask = step(0.92, h);
  vec2 jitter = (fract(vec2(h * 31.7, h * 57.3)) - 0.5) * 0.65;
  vec2 diff = localUv - jitter;
  float d2 = dot(diff, diff);
  float dust = dustMask * max(0.0, 1.0 - d2 * 820.0) * 0.08 * clamp(uZoom * 0.8, 0.3, 1.0);
  col += vec3(0.72, 0.80, 0.92) * dust;

  fragColor = vec4(col, 1.0);
}

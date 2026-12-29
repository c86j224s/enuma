#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;

out vec4 fragColor;

float distToSegment(vec2 p, vec2 a, vec2 b) {
  vec2 pa = p - a;
  vec2 ba = b - a;
  float h = clamp(dot(pa, ba) / max(dot(ba, ba), 0.000001), 0.0, 1.0);
  return length(pa - ba * h);
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 uv = fragCoord / max(uSize, vec2(1.0));

  // 8x8 = 64 3D inclination tiles: signed ring normal Z `nz` in [-1.0, +1.0]
  vec2 tileIdx = floor(uv * 8.0);
  int id = int(tileIdx.y * 8.0 + tileIdx.x + 0.5);
  float nz = (float(id) / 63.0) * 2.0 - 1.0;

  vec2 p = fract(uv * 8.0) * 2.0 - 1.0;
  float r = length(p);
  float edgeMask = 1.0 - smoothstep(0.86, 0.98, r);

  // 1. Solid 3D Shaded Sphere (uniform radius Rs = 0.34)
  const float Rs = 0.34;
  float sphereMask = 1.0 - smoothstep(Rs - 0.028, Rs + 0.022, r);
  float rn = clamp(r / Rs, 0.0, 1.0);
  float sz = sqrt(max(0.0, 1.0 - rn * rn));
  // Volumetric dome + crisp 3D Fresnel rim (radially symmetric for arbitrary 2D RSXform rotation)
  float sphereLum = clamp(
    0.34 + 0.56 * pow(sz, 0.75) + 0.32 * pow(1.0 - sz, 2.2),
    0.0,
    0.94
  );
  float sphereAura = exp(-max(0.0, r - Rs) * 7.5) * 0.22;

  // 2. 3D Gyroscopic Ring (Rring = 0.70) split into Back Arc [pi..2pi] and Front Arc [0..pi]
  const float Rring = 0.70;
  const float PI = 3.14159265;

  float dBack = 10.0;
  vec2 prevBack = vec2(-Rring, 0.0);
  for (int k = 1; k <= 16; k++) {
    float th = PI + (float(k) / 16.0) * PI;
    vec2 curBack = vec2(Rring * cos(th), -nz * Rring * sin(th));
    dBack = min(dBack, distToSegment(p, prevBack, curBack));
    prevBack = curBack;
  }

  float dFront = 10.0;
  vec2 prevFront = vec2(Rring, 0.0);
  for (int k = 1; k <= 16; k++) {
    float th = (float(k) / 16.0) * PI;
    vec2 curFront = vec2(Rring * cos(th), -nz * Rring * sin(th));
    dFront = min(dFront, distToSegment(p, prevFront, curFront));
    prevFront = curFront;
  }

  // Back arc (dimmer depth cue, 100% occluded behind solid 3D sphere)
  float backLine = smoothstep(0.050, 0.014, dBack) * 0.60;
  float backGlow = exp(-dBack * 22.0) * 0.14;

  float lum = (backLine + backGlow) * (1.0 - sphereMask)
            + sphereLum * sphereMask
            + sphereAura * (1.0 - sphereMask);
  float alpha = clamp(
    max(backLine + backGlow * 0.75, sphereMask) + sphereAura * (1.0 - sphereMask),
    0.0,
    1.0
  );

  // Subtle 3D ring occlusion shadow where the front arc crosses the sphere face
  float frontShadow = smoothstep(0.095, 0.038, dFront) * sphereMask * 0.52;
  lum *= (1.0 - frontShadow);

  // Front arc (crisp bright ridge passing IN FRONT of the 3D sphere)
  float frontLine = smoothstep(0.052, 0.013, dFront) * 1.0;
  float frontGlow = exp(-dFront * 20.0) * 0.24;

  lum = lum * (1.0 - frontLine) + frontLine + frontGlow * (1.0 - frontLine);
  alpha = clamp(max(alpha, frontLine) + frontGlow * 0.85, 0.0, 1.0);

  alpha *= edgeMask;
  lum = clamp(lum * edgeMask, 0.0, alpha);

  // Premultiplied white+alpha for Canvas.drawRawAtlas BlendMode.modulate tinting
  fragColor = vec4(vec3(lum), alpha);
}

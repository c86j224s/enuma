#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uOrigin;
uniform float uTime;

out vec4 fragColor;

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  float dist = length(fragCoord - uOrigin);

  // Outward-traveling Action Potential photon wave along active 1-hop synapses
  float wave = 0.5 + 0.5 * sin(dist * 0.048 - uTime * 8.5);
  float crest = pow(wave, 3.5);

  vec3 baseAmber = vec3(0.96, 0.62, 0.05);
  vec3 hotGold = vec3(1.00, 0.96, 0.80);
  vec3 rgb = mix(baseAmber, hotGold, crest);
  float alpha = mix(0.42, 0.96, crest);

  // Premultiplied RGBA
  fragColor = vec4(rgb * alpha, alpha);
}

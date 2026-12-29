#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;

out vec4 fragColor;

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 uv = fragCoord / max(uSize, vec2(1.0));

  // 2x2 procedural sprite atlas:
  // (0,0) standard thought star | (1,0) document star (with subtle orbital ring)
  // (0,1) hub diffraction star  | (1,1) distant pinpoint star
  vec2 tileIdx = floor(uv * 2.0);
  vec2 p = fract(uv * 2.0) * 2.0 - 1.0;
  float r = length(p);

  // Smooth zero boundary before tile edge (r >= 0.94 -> 0)
  float edgeMask = 1.0 - smoothstep(0.78, 0.95, r);

  float intensity = 0.0;
  int id = int(tileIdx.y * 2.0 + tileIdx.x + 0.5);

  if (id == 0) {
    // Tile 0: Crisp core + soft corona
    float core = smoothstep(0.22, 0.03, r);
    float corona = exp(-r * 4.4) * 0.52;
    intensity = clamp(core + corona, 0.0, 1.0);
  } else if (id == 1) {
    // Tile 1: Multi-line Document Star (denser core + subtle 1px orbital halo)
    float core = smoothstep(0.26, 0.04, r);
    float corona = exp(-r * 3.8) * 0.56;
    float ring = exp(-pow((r - 0.50) * 16.0, 2.0)) * 0.34;
    intensity = clamp(core + corona + ring, 0.0, 1.0);
  } else if (id == 2) {
    // Tile 2: Hub Star with telescope diffraction spikes
    float core = smoothstep(0.24, 0.03, r);
    float corona = exp(-r * 4.0) * 0.55;
    float spikeX = exp(-abs(p.y) * 32.0) * exp(-abs(p.x) * 3.0);
    float spikeY = exp(-abs(p.x) * 32.0) * exp(-abs(p.y) * 3.0);
    float spikes = (spikeX + spikeY) * 0.42;
    intensity = clamp(core + corona + spikes, 0.0, 1.0);
  } else {
    // Tile 3: Distant pinpoint star
    float core = smoothstep(0.30, 0.0, r);
    intensity = core * 0.88;
  }

  intensity *= edgeMask;
  // Premultiplied white for Canvas.drawRawAtlas BlendMode.modulate tinting
  fragColor = vec4(vec3(intensity), intensity);
}

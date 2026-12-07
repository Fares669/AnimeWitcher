// SPDX-License-Identifier: GPL-3.0-only
/// Independent source-size SDR effect, not a learned/upscale pass. Off never
/// materializes a shader, allocates a surface, or dispatches work.
enum AdaptiveLines {
  off,
  light,
  medium,
  strong,
  veryStrong;

  static const storageKey = 'player_adaptive_lines';
  static AdaptiveLines parse(Object? raw) =>
      values.where((e) => e.name == raw).firstOrNull ?? off;
}

const adaptiveLinePassName = 'AW-Adaptive-Lines-v1';

/// Keep the neutral scalar core identical to the native Hybrid kernel
/// (the cross-backend regression test enforces the shared expression). At a pixel
/// already on a line we require two brighter sides, and a similar neighbour
/// along its tangent. A single step, inter-line gap and flat fill cannot pass.
const adaptiveLineMath = """
float awPair(float c, float a, float b, float t, float u) {
    float support = 1.0 - smoothstep(0.015, 0.075, min(abs(t-c), abs(u-c)));
    return max(0.0, min(a,b)-c) * support;
}
float awGain(float c, float l, float r, float u, float d, float ul, float dr, float ur, float dl, float strength) {
    float axial = max(awPair(c,l,r,u,d), awPair(c,u,d,l,r));
    float diagonal = max(awPair(c,ul,dr,ur,dl), awPair(c,ur,dl,ul,dr));
    float valley = max(axial, diagonal);
    float gate = smoothstep(0.030, 0.10, valley) * (1.0 - smoothstep(0.24, 0.50, valley));
    float delta = strength * smoothstep(0.14, 0.37, c) * gate * min(0.055, 0.32 * valley);
    return 1.0 - delta / max(0.001, c);
}
""";

String adaptiveLineShader(AdaptiveLines level) {
  if (level == AdaptiveLines.off) return '';
  // Operate on SDR nonlinear display RGB, not YUV or gamma-linearized HDR.
  // Multiply all RGB channels by one gain; preserve hue and alpha.
  return """//!DESC $adaptiveLinePassName
//!HOOK MAIN
//!BIND HOOKED
$adaptiveLineMath
float awL(vec4 v) {
    return float(v.r) * 0.2126 + float(v.g) * 0.7152 + float(v.b) * 0.0722;
}
#define AW_AT(x,y) awL(HOOKED_texOff(vec2(x,y)))
vec4 hook() {
    vec4 c = HOOKED_tex(HOOKED_pos);
    float gain = awGain(awL(c), AW_AT(-1,0), AW_AT(1,0), AW_AT(0,-1), AW_AT(0,1), AW_AT(-1,-1), AW_AT(1,1), AW_AT(1,-1), AW_AT(-1,1), ${level.index * 0.25});
    return vec4(c.rgb * vec3(gain), c.a);
}
""";
}

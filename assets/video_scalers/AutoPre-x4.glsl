// AnimeWitcher geometric resampling only. No CNN weights or layer samplers.
// The two passes retain the original Anime4K AutoDownscalePre geometry/gate.

//!DESC AW-Lanczos3-AutoPre-x4-V
//!HOOK MAIN
//!BIND HOOKED
//!BIND NATIVE
//!WHEN OUTPUT.w NATIVE.w / 4 < OUTPUT.h NATIVE.h / 4 < * OUTPUT.w NATIVE.w / 2.4 > OUTPUT.h NATIVE.h / 2.4 > * *
//!WIDTH HOOKED.w
//!HEIGHT OUTPUT.h 2 /

vec4 hook() {
    const vec2 axis = vec2(0, 1);
    float size = HOOKED_size.y;
    float target = floor(target_size.y * 0.5 + 0.5);
    if (size == target) return HOOKED_tex(HOOKED_pos);
    float pos = HOOKED_pos.y * size - 0.5;
    float base = floor(pos);
    float phase = pos - base;
    float stretch = max(1.0, size / target);
    float support = 3.0 * stretch;
    vec2 stepv = HOOKED_pt * axis;
    vec2 start = HOOKED_pos - stepv * phase;
    vec4 lo = vec4(0.0), hi = vec4(0.0), sum = vec4(0.0);
    float norm = 0.0;
    for (int i = int(ceil(phase - support)); i <= int(floor(phase + support)); i++) {
        float x = 3.14159265359 * (float(i) - phase) / stretch;
        float w = abs(x) < 0.0001 ? 1.0 : 3.0 * sin(x) * sin(x/3.0) / (x*x);
        vec4 c = HOOKED_tex(start + float(i) * stepv);
        sum += c*w;
        norm += w;
        if (i == 0) { lo = c; hi = c; }
        if (i == 1) { lo = min(lo,c); hi = max(hi,c); }
    }
    vec4 value = sum / norm;
    return mix(value, clamp(value, lo, hi), 0.7);
}

//!DESC AW-Lanczos3-AutoPre-x4-H
//!HOOK MAIN
//!BIND HOOKED
//!BIND NATIVE
//!WHEN OUTPUT.w NATIVE.w / 4 < OUTPUT.h NATIVE.h / 4 < * OUTPUT.w NATIVE.w / 2.4 > OUTPUT.h NATIVE.h / 2.4 > * *
//!WIDTH OUTPUT.w 2 /
//!HEIGHT HOOKED.h

vec4 hook() {
    const vec2 axis = vec2(1, 0);
    float size = HOOKED_size.x;
    float target = floor(target_size.x * 0.5 + 0.5);
    if (size == target) return HOOKED_tex(HOOKED_pos);
    float pos = HOOKED_pos.x * size - 0.5;
    float base = floor(pos);
    float phase = pos - base;
    float stretch = max(1.0, size / target);
    float support = 3.0 * stretch;
    vec2 stepv = HOOKED_pt * axis;
    vec2 start = HOOKED_pos - stepv * phase;
    vec4 lo = vec4(0.0), hi = vec4(0.0), sum = vec4(0.0);
    float norm = 0.0;
    for (int i = int(ceil(phase - support)); i <= int(floor(phase + support)); i++) {
        float x = 3.14159265359 * (float(i) - phase) / stretch;
        float w = abs(x) < 0.0001 ? 1.0 : 3.0 * sin(x) * sin(x/3.0) / (x*x);
        vec4 c = HOOKED_tex(start + float(i) * stepv);
        sum += c*w;
        norm += w;
        if (i == 0) { lo = c; hi = c; }
        if (i == 1) { lo = min(lo,c); hi = max(hi,c); }
    }
    vec4 value = sum / norm;
    return mix(value, clamp(value, lo, hi), 0.7);
}

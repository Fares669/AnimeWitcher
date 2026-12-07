// SPDX-License-Identifier: GPL-3.0-only
// Source-space implementation of CuNNy's LUMA convolution and two-by-two
// shuffle, not an Anime4K shader translation. The separate model payloads
// carry their original upstream notices; no network or CPU frame copies.
enum CuNNyMetalKernels {
    static var source: String { baseSource + "\n" + sharpening + "\n" + rgbKernels + "\n" + firstAxis }
    static var fractionalSource: String { baseSource + "\n" + rgbKernels + "\n" + firstAxis }
    static var rgbSource: String { common + "\n" + rgbKernels }
    static var sharpSource: String { baseSource + "\n" + sharpening }
    private static let common = """
    #include <metal_stdlib>
    using namespace metal;

    struct Color { float4 y; }; // rgb coefficients include legal-range scale, w = offset
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);

    """
    static let baseSource = common + "\n" + """
    // Every 8x8 workgroup cooperatively loads its 10x10 clamped halo before
    // using it. Padded edge lanes take all barriers even when not writing.
    kernel void cunnyInput(texture2d<float, access::read> src [[texture(0)]],
                           texture2d_array<float, access::write> dst [[texture(1)]],
                           device const float4 *weights [[buffer(0)]],
                           device const float4 *bias [[buffer(1)]],
                           constant Color &c [[buffer(2)]],
                           constant uint &relu [[buffer(3)]],
                           uint3 g [[thread_position_in_grid]], uint3 l [[thread_position_in_threadgroup]],
                           uint3 group [[threadgroup_position_in_grid]]) {
        threadgroup float tile[100];
        int2 size = int2(src.get_width(), src.get_height());
        for (uint i = l.y * 8 + l.x; i < 100; i += 64) {
            int2 at = clamp(int2(group.xy * 8) + int2(i % 10, i / 10) - 1, int2(0), size - 1);
            tile[i] = dot(src.read(uint2(at)).rgb, c.y.xyz) + c.y.w;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g.xy >= uint2(size))) return;
        float4 a = 0;
        for (uint y = 0; y < 3; y++) for (uint x = 0; x < 3; x++)
            a += weights[g.z * 9 + y * 3 + x] * tile[(l.y + y) * 10 + l.x + x];
        a += bias[g.z];
        dst.write(relu ? max(a, 0.f) : clamp(a, 0.f, 1.f), g.xy, g.z);
    }

    struct Layer { uint inGroups; uint activation; }; // 0 clipped, 1 linear, 2 ReLU
    kernel void cunnyConv(texture2d_array<float, access::read> src [[texture(0)]],
                          texture2d_array<float, access::write> dst [[texture(1)]],
                          device const float4 *weights [[buffer(0)]],
                          device const float4 *bias [[buffer(1)]],
                          constant Layer &p [[buffer(2)]],
                          uint3 g [[thread_position_in_grid]], uint3 l [[thread_position_in_threadgroup]],
                          uint3 group [[threadgroup_position_in_grid]]) {
        threadgroup float4 tile[100];
        int2 size = int2(src.get_width(), src.get_height());
        float4 a = 0;
        for (uint ig = 0; ig < p.inGroups; ig++) {
            for (uint i = l.y * 8 + l.x; i < 100; i += 64) {
                int2 at = clamp(int2(group.xy * 8) + int2(i % 10, i / 10) - 1, int2(0), size - 1);
                tile[i] = src.read(uint2(at), ig);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            for (uint y = 0; y < 3; y++) for (uint x = 0; x < 3; x++) {
                float4 v = tile[(l.y + y) * 10 + l.x + x];
                uint b = ((g.z * p.inGroups + ig) * 9 + y * 3 + x) * 4;
                a += weights[b] * v.x + weights[b+1] * v.y + weights[b+2] * v.z + weights[b+3] * v.w;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
        if (any(g.xy >= uint2(size))) return;
        a += bias[g.z];
        dst.write(p.activation == 1 ? a : (p.activation == 2 ? max(a, 0.f) : clamp(a, 0.f, 1.f)), g.xy, g.z);
    }

    // Resample the *shuffled* luma at the requested destination instead of
    // materialising a potentially 4K full-colour 2x intermediate. Chroma
    // remains from the rendered SDR source, sampled at the output pixel centre.
    inline float cunnyY(int2 xy, int2 doubled, texture2d<float, access::sample> src,
                        texture2d_array<float, access::read> residual, float4 coeff) {
        uint2 q = uint2(clamp(xy, int2(0), doubled - 1));
        uint phase = (q.x & 1u) + ((q.y & 1u) << 1);
        float r = residual.read(q >> 1, 0)[phase];
        float3 rgb = src.sample(linearClamp, (float2(q) + 0.5f) / float2(doubled)).rgb;
        return dot(rgb, coeff.xyz) + coeff.w + r;
    }
    kernel void cunnyOutput(texture2d<float, access::sample> src [[texture(0)]],
                            texture2d_array<float, access::read> residual [[texture(1)]],
                            texture2d<float, access::write> dst [[texture(2)]],
                            constant Color &c [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
        uint2 size(dst.get_width(), dst.get_height());
        if (any(g >= size)) return;
        int2 doubled = int2(src.get_width(), src.get_height()) * 2;
        float2 uv = (float2(g) + 0.5f) / float2(size);
        float4 base = src.sample(linearClamp, uv);
        float yOld = dot(base.rgb, c.y.xyz) + c.y.w;
        float yNew;
        if (all(size == uint2(doubled))) {
            uint phase = (g.x & 1u) + ((g.y & 1u) << 1);
            yNew = yOld + residual.read(g >> 1, 0)[phase];
        } else {
            // Explicit DS restoration at native size, equal to a 2x2 box
            // reduction of the upstream shuffled LUMA BEFORE display clipping.
            // All four phase residuals belong to this single source texel.
            // Source RGB samples reproduce LUMA_tex at upstream's 4 centres;
            // taking just sourceY + mean(residual) would not be equivalent.
            float2 d = 0.25f / float2(size);
            float3 avg = (src.sample(linearClamp, uv - d).rgb
                        + src.sample(linearClamp, uv + float2(d.x, -d.y)).rgb
                        + src.sample(linearClamp, uv + float2(-d.x, d.y)).rgb
                        + src.sample(linearClamp, uv + d).rgb) * 0.25f;
            yNew = dot(avg, c.y.xyz) + c.y.w + dot(residual.read(g, 0), float4(0.25f));
        }
        // Adding equal R'G'B' offsets changes Y' alone; Cb/Cr differences
        // are preserved exactly until the final SDR display quantisation.
        float scale = c.y.x + c.y.y + c.y.z;
        dst.write(float4(base.rgb + (yNew - yOld) / scale, base.a), g);
    }
    """

    // CuNNy2's upstream MAIN hook operates on gamma-encoded RGB after the
    // host's YUV/range conversion. Do not recover video-range luma or feed it
    // to the three fitted input channels. BGRA Metal textures read as RGBA.
    private static let rgbKernels = """
    kernel void cunnyRGBInput(texture2d<float, access::read> src [[texture(0)]],
                              texture2d_array<float, access::write> dst [[texture(1)]],
                              device const float4 *weights [[buffer(0)]],
                              device const float4 *bias [[buffer(1)]],
                              uint3 g [[thread_position_in_grid]], uint3 l [[thread_position_in_threadgroup]],
                              uint3 group [[threadgroup_position_in_grid]]) {
        threadgroup float3 tile[100];
        int2 size = int2(src.get_width(), src.get_height());
        for (uint i = l.y * 8 + l.x; i < 100; i += 64) {
            int2 at = clamp(int2(group.xy * 8) + int2(i % 10, i / 10) - 1, int2(0), size - 1);
            tile[i] = src.read(uint2(at)).rgb;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g.xy >= uint2(size))) return;
        float4 a = 0;
        for (uint y = 0; y < 3; y++) for (uint x = 0; x < 3; x++) {
            float3 v = tile[(l.y + y) * 10 + l.x + x];
            uint b = (g.z * 9 + y * 3 + x) * 3;
            a += weights[b] * v.r + weights[b+1] * v.g + weights[b+2] * v.b;
        }
        dst.write(clamp(a + bias[g.z], 0.f, 1.f), g.xy, g.z);
    }

    // One array slice of four row-major shuffle phases per output channel.
    // Reconstruct from the original RGB skip at EACH lattice point, including
    // edge replication. No additional full-sized RGB intermediate or readback.
    inline float3 cunnyRGBAt(int2 at, int2 doubled, texture2d<float, access::sample> src,
                             texture2d_array<float, access::read> residual) {
        uint2 q = uint2(clamp(at, int2(0), doubled - 1));
        uint2 cell = q >> 1;
        uint phase = (q.x & 1u) + ((q.y & 1u) << 1);
        float3 value(residual.read(cell, 0)[phase], residual.read(cell, 1)[phase],
                     residual.read(cell, 2)[phase]);
        return src.sample(linearClamp, (float2(q) + 0.5f) / float2(doubled)).rgb + value;
    }
    kernel void cunnyRGBOutput(texture2d<float, access::sample> src [[texture(0)]],
                               texture2d_array<float, access::read> residual [[texture(1)]],
                               texture2d<float, access::write> dst [[texture(2)]],
                               uint2 g [[thread_position_in_grid]]) {
        uint2 size(dst.get_width(), dst.get_height());
        if (any(g >= size)) return;
        int2 doubled = int2(src.get_width(), src.get_height()) * 2;
        float3 result = cunnyRGBAt(int2(g), doubled, src, residual);
        // The upstream RGB output sets opaque alpha, even on nonopaque input.
        dst.write(float4(result, 1.f), g);
    }
    """

    private static let sharpening = """
    // Optional DS sharpening on its native or 2x lattice, not a resizer.
    inline float cunnyNativeLuma(uint2 p, texture2d<float, access::sample> src,
                                texture2d_array<float, access::read> residual, float4 coeff) {
        const float2 size(src.get_width(), src.get_height());
        const float2 uv = (float2(p) + 0.5f) / size, d = 0.25f / size;
        const float3 avg = (src.sample(linearClamp, uv - d).rgb
                          + src.sample(linearClamp, uv + float2(d.x, -d.y)).rgb
                          + src.sample(linearClamp, uv + float2(-d.x, d.y)).rgb
                          + src.sample(linearClamp, uv + d).rgb) * 0.25f;
        return dot(avg, coeff.xyz) + coeff.w + dot(residual.read(p, 0), float4(0.25f));
    }

    inline float cunnySharpSample(threadgroup const float *tile, int2 point, float2 p) {
        int i = point.y * 16 + point.x;
        float c = tile[i], n = tile[i-16], s = tile[i+16], w = tile[i-1], e = tile[i+1];
        float delta = clamp(p.x * (c - (n+s+w+e)*0.25f), -p.y, p.y);
        float lo = min(c, min(min(n, s), min(w, e)));
        float hi = max(c, max(max(n, s), max(w, e)));
        return clamp(c + delta, lo, hi);
    }

    kernel void cunnySharpOutput(texture2d<float, access::sample> src [[texture(0)]],
                                 texture2d_array<float, access::read> residual [[texture(1)]],
                                 texture2d<float, access::write> dst [[texture(2)]],
                                 constant Color &c [[buffer(0)]], constant float2 &sharp [[buffer(1)]],
                                 uint3 g [[thread_position_in_grid]], uint3 l [[thread_position_in_threadgroup]],
                                 uint3 group [[threadgroup_position_in_grid]]) {
        const uint2 size(dst.get_width(), dst.get_height()), source(src.get_width(), src.get_height());
        const bool native = all(size == source);
        const int2 lattice = int2(source) * (native ? 1 : 2);
        const uint2 first = group.xy * 8, last = min(first + uint2(7), size - 1);
        const int2 lo = int2(first) - 1;
        const uint2 span = last - first + 3;
        threadgroup float tile[16 * 16];
        for (uint i = l.y * 8 + l.x; i < span.x * span.y; i += 64) {
            uint2 q(i % span.x, i / span.x);
            int2 at = clamp(lo + int2(q), int2(0), lattice - 1);
            tile[q.y * 16 + q.x] = native ? cunnyNativeLuma(uint2(at), src, residual, c.y)
                                         : cunnyY(at, lattice, src, residual, c.y);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g.xy >= size)) return;
        const int2 center = int2(g.xy) - lo;
        float yNew = cunnySharpSample(tile, center, sharp);
        float4 base = src.sample(linearClamp, (float2(g.xy) + 0.5f) / float2(size));
        float oldY = dot(base.rgb, c.y.xyz) + c.y.w;
        float scale = c.y.x + c.y.y + c.y.z;
        dst.write(float4(base.rgb + (yNew - oldY) / scale, base.a), g.xy);
    }
    """
    // The model's skip connection is linear by definition on the *trained*
    // lattice. Only the subsequent projection to display pixels uses Lanczos.
    private static let firstAxis = VideoMetalResizer.math + "\n" + """
    inline float4 cunnyLatticePixel(uint2 q, int2 size2, texture2d<float, access::sample> src,
                              texture2d_array<float, access::read> residual, float4 coeff,
                              float2 sharp, uint mode) {
        if (mode == 2) return float4(cunnyRGBAt(int2(q), size2, src, residual), 1.f);
        float4 base = src.sample(linearClamp, (float2(q) + 0.5f) / float2(size2));
        uint phase = (q.x & 1u) + ((q.y & 1u) << 1);
        float delta = residual.read(q >> 1, 0)[phase];
        if (mode == 1) {
            float y = dot(base.rgb, coeff.xyz) + coeff.w + delta;
            float n = cunnyY(int2(q)+int2(0,-1),size2,src,residual,coeff);
            float s = cunnyY(int2(q)+int2(0,1),size2,src,residual,coeff);
            float w = cunnyY(int2(q)+int2(-1,0),size2,src,residual,coeff);
            float e = cunnyY(int2(q)+int2(1,0),size2,src,residual,coeff);
            float bump = clamp(sharp.x * (y - (n+s+w+e)*.25f), -sharp.y, sharp.y);
            delta += clamp(y+bump, min(y,min(min(n,s),min(w,e))), max(y,max(max(n,s),max(w,e)))) - y;
        }
        return float4(base.rgb + delta / (coeff.x + coeff.y + coeff.z), base.a);
    }

    kernel void cunnyLanczosFirst(texture2d<float, access::sample> src [[texture(0)]],
                            texture2d_array<float, access::read> residual [[texture(1)]],
                            texture2d<float, access::write> dst [[texture(2)]],
                            constant Color &c [[buffer(0)]], constant float2 &sharp [[buffer(1)]],
                            constant uint &mode [[buffer(2)]], device const int *starts [[buffer(3)]],
                            device const float *weights [[buffer(4)]], constant uint4 &cfg [[buffer(5)]],
                            uint2 g [[thread_position_in_grid]]) {
        if (g.x >= dst.get_width() || g.y >= dst.get_height()) return;
        uint u = cfg.x != 0 ? g.y : g.x, n = cfg.y;
        int2 lattice = int2(src.get_width(), src.get_height()) * 2;
        float4 sum = 0.f, a = 0.f, b = 0.f;
        for (uint j = 0; j < n; ++j) {
            uint2 q = awTap(g, starts[u] + int(j), cfg);
            float4 v = cunnyLatticePixel(q, lattice, src, residual, c.y, sharp, mode);
            sum += v * weights[u*n + j];
            if (j + 1 == n / 2) a = v;
            if (j == n / 2) b = v;
        }
        float4 v = awRing(sum, a, b);
        if (cfg.w != 0) v.a = 1.f;
        dst.write(v, g);
    }
    """
}

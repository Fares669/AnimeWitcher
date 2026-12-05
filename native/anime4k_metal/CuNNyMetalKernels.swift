// SPDX-License-Identifier: GPL-3.0-only
// Source-space implementation of CuNNy's LUMA convolution and two-by-two
// shuffle, not an Anime4K shader translation. The separate model payloads
// carry their original upstream notices; no network or CPU frame copies.
enum CuNNyMetalKernels {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Color { float4 y; }; // rgb coefficients include legal-range scale, w = offset
    constexpr sampler linearClamp(coord::normalized, address::clamp_to_edge, filter::linear);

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
        } else if (all(size == uint2(src.get_width(), src.get_height()))) {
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
        } else {
            float2 p = uv * float2(doubled) - 0.5f, f = fract(p);
            int2 lo = int2(floor(p));
            yNew = mix(mix(cunnyY(lo, doubled, src, residual, c.y),
                           cunnyY(lo + int2(1,0), doubled, src, residual, c.y), f.x),
                       mix(cunnyY(lo + int2(0,1), doubled, src, residual, c.y),
                           cunnyY(lo + 1, doubled, src, residual, c.y), f.x), f.y);
        }
        // Adding equal R'G'B' offsets changes Y' alone; Cb/Cr differences
        // are preserved exactly until the final SDR display quantisation.
        float scale = c.y.x + c.y.y + c.y.z;
        dst.write(float4(base.rgb + (yNew - yOld) / scale, base.a), g);
    }
    """
}

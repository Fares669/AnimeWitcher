// SPDX-License-Identifier: GPL-3.0-only
// Source-sized Anime4K Restore CNN S front-end for the CuNNy2 upscaler.
// See CuNNyMetalHybridTables.swift for upstream weight provenance and MIT notice.
import Foundation
import Metal

final class CuNNyMetalHybrid {
    // All four passes have one four-component feature plane. Use slice zero of
    // the existing NVL ping-pong arrays, whose contents begin their NVL lifetime
    // only AFTER the final restore pass. The sole extra frame-sized texture is
    // the restored source, shared by NVL's first conv and its final residual.
    private let head, body, tail: MTLComputePipelineState
    private let adaptive: Bool
    private let weights: MTLBuffer

    init(_ device: MTLDevice, adaptive: Bool = false) throws {
        self.adaptive = adaptive
        let options = MTLCompileOptions()
        options.fastMathEnabled = false
        let library = try device.makeLibrary(source: (adaptive ? "#define AW_ENABLE_LINES 1\n" : "") + Self.source, options: options)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let f = library.makeFunction(name: name) else { throw CuNNyError.unsupported }
            let p = try device.makeComputePipelineState(function: f)
            guard p.maxTotalThreadsPerThreadgroup >= 64 else { throw CuNNyError.unsupported }
            return p
        }
        head = try pipeline("hybridRestoreHead")
        body = try pipeline("hybridRestoreBody")
        tail = try pipeline("hybridRestoreTail")
        guard let data = Data(base64Encoded: CuNNyMetalHybridTables.packed, options: .ignoreUnknownCharacters),
              data.count == 4 * CuNNyMetalHybridTables.stride else { throw CuNNyError.invalidModel }
        let upload: MTLBuffer? = data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
        }
        guard let upload else { throw CuNNyError.outOfMemory }
        weights = upload
    }

    func encode(source: MTLTexture, temporary: [MTLTexture], output: MTLTexture,
                strength: Float = 0, into cb: MTLCommandBuffer) throws {
        let groups = MTLSize(width: (source.width + 7) / 8, height: (source.height + 7) / 8, depth: 1)
        let threads = MTLSize(width: 8, height: 8, depth: 1)
        for i in 0..<4 {
            guard let e = cb.makeComputeCommandEncoder() else { throw CuNNyError.failedGPU }
            e.label = "Anime4K Restore CNN S \(i)"
            e.setComputePipelineState(i == 0 ? head : (i == 3 ? tail : body))
            e.setTexture(i == 0 ? source : temporary[(i-1) % 2], index: 0)
            e.setTexture(i == 3 ? output : temporary[i % 2], index: 1)
            if i == 3 { e.setTexture(source, index: 2) }
            e.setBuffer(weights, offset: i * CuNNyMetalHybridTables.stride, index: 0)
            if adaptive && (i == 0 || i == 3) {
                var amount = strength
                e.setBytes(&amount, length: MemoryLayout<Float>.size, index: 1)
            }
            e.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
            e.endEncoding()
        }
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    #ifdef AW_ENABLE_LINES
    // Same scalar core as adaptive_line_source.dart. Tests check token parity.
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
    inline float awY(float4 v) { return v.r * 0.2126 + v.g * 0.7152 + v.b * 0.0722; }
    inline float4 awRGB(threadgroup const float4 *tile, uint i, uint n, float strength) {
        float4 v=tile[i];
        float g=awGain(awY(v), awY(tile[i-1]), awY(tile[i+1]), awY(tile[i-n]), awY(tile[i+n]),
                       awY(tile[i-n-1]), awY(tile[i+n+1]), awY(tile[i-n+1]), awY(tile[i+n-1]), strength);
        return float4(v.rgb * g, v.a);
    }
    #endif

    struct HybridTaps { float4 bias; float4x4 pos[9]; float4x4 neg[9]; };
    inline uint2 hybridCoord(uint n, uint2 grp, uint2 size) {
        return uint2(clamp(int2(grp * 8) + int2(n % 10, n / 10) - 1, int2(0), int2(size) - 1));
    }
    inline float4 hybridHidden(threadgroup const float4 *tile, uint2 l, constant HybridTaps &w) {
        float4 v = 0.f;
        // The two independently learned halves are not a ReLU/LeakyReLU.
        for (uint x = 0; x < 3; ++x) for (uint y = 0; y < 3; ++y)
            v += w.pos[y*3+x] * max(tile[(l.y+y)*10 + l.x+x], 0.f);
        for (uint x = 0; x < 3; ++x) for (uint y = 0; y < 3; ++y)
            v += w.neg[y*3+x] * max(-tile[(l.y+y)*10 + l.x+x], 0.f);
        return v + w.bias;
    }
    kernel void hybridRestoreHead(texture2d<float, access::read> src [[texture(0)]],
                                  texture2d_array<float, access::write> dst [[texture(1)]],
                                  constant HybridTaps &w [[buffer(0)]],
    #ifdef AW_ENABLE_LINES
                                  constant float &strength [[buffer(1)]],
    #endif
                                  uint2 g [[thread_position_in_grid]], uint2 l [[thread_position_in_threadgroup]],
                                  uint2 grp [[threadgroup_position_in_grid]]) {
        threadgroup float4 tile[100];
        const uint2 size(src.get_width(), src.get_height());
    #ifdef AW_ENABLE_LINES
        // 12×12 source tile supplies the darkening halo around the 10×10
        // restoration halo. No source-sized temporary or extra dispatch.
        threadgroup float4 original[144];
        for (uint i = 8*l.y+l.x; i < 144; i += 64)
            original[i] = src.read(uint2(clamp(int2(grp*8) + int2(i%12, i/12) - 2, int2(0), int2(size)-1)));
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint i = 8*l.y+l.x; i < 100; i += 64) {
            // At a replicated edge evaluate the *clamped center* and its
            // neighbours; simply replicating taps of a fictitious center is
            // not equivalent to clamping a prefiltered source texture.
            uint2 center = hybridCoord(i, grp, size);
            int2 block = int2(center) - int2(grp*8) + 2;
            tile[i] = awRGB(original, uint(block.y)*12+uint(block.x), 12, strength);
        }
    #else
        for (uint i = 8*l.y+l.x; i < 100; i += 64)
            tile[i] = src.read(hybridCoord(i, grp, size));
    #endif
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g >= size)) return;
        float4 v = 0.f;
        for (uint x = 0; x < 3; ++x) for (uint y = 0; y < 3; ++y)
            v += w.pos[y*3+x] * tile[(l.y+y)*10 + l.x+x];
        dst.write(v + w.bias, g, 0);
    }
    kernel void hybridRestoreBody(texture2d_array<float, access::read> src [[texture(0)]],
                                  texture2d_array<float, access::write> dst [[texture(1)]],
                                  constant HybridTaps &w [[buffer(0)]],
                                  uint2 g [[thread_position_in_grid]], uint2 l [[thread_position_in_threadgroup]],
                                  uint2 grp [[threadgroup_position_in_grid]]) {
        threadgroup float4 tile[100];
        const uint2 size(src.get_width(), src.get_height());
        for (uint i = 8*l.y+l.x; i < 100; i += 64)
            tile[i] = src.read(hybridCoord(i, grp, size), 0);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g >= size)) return;
        dst.write(hybridHidden(tile, l, w), g, 0);
    }
    kernel void hybridRestoreTail(texture2d_array<float, access::read> src [[texture(0)]],
                                  texture2d<float, access::write> dst [[texture(1)]],
                                  texture2d<float, access::read> mainColor [[texture(2)]],
                                  constant HybridTaps &w [[buffer(0)]],
    #ifdef AW_ENABLE_LINES
                                  constant float &strength [[buffer(1)]],
    #endif
                                  uint2 g [[thread_position_in_grid]], uint2 l [[thread_position_in_threadgroup]],
                                  uint2 grp [[threadgroup_position_in_grid]]) {
        threadgroup float4 tile[100];
        const uint2 size(src.get_width(), src.get_height());
    #ifdef AW_ENABLE_LINES
        threadgroup float4 original[100];
        for (uint i = 8*l.y+l.x; i < 100; i += 64)
            original[i] = mainColor.read(hybridCoord(i, grp, size));
    #endif
        for (uint i = 8*l.y+l.x; i < 100; i += 64)
            tile[i] = src.read(hybridCoord(i, grp, size), 0);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g >= size)) return;
        // Preserve the original residual semantics: use the same source
        // as the head, not an unprocessed copy. The neutral path is unchanged.
    #ifdef AW_ENABLE_LINES
        float4 base=awRGB(original, (l.y+1)*10+l.x+1, 10, strength);
    #else
        float4 base=mainColor.read(g);
    #endif
        dst.write(hybridHidden(tile, l, w) + base, g);
    }
    """
}

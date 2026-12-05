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
    private let weights: MTLBuffer

    init(_ device: MTLDevice) throws {
        let options = MTLCompileOptions()
        options.fastMathEnabled = false
        let library = try device.makeLibrary(source: Self.source, options: options)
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
                into cb: MTLCommandBuffer) throws {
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
            e.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
            e.endEncoding()
        }
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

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
                                  uint2 g [[thread_position_in_grid]], uint2 l [[thread_position_in_threadgroup]],
                                  uint2 grp [[threadgroup_position_in_grid]]) {
        threadgroup float4 tile[100];
        const uint2 size(src.get_width(), src.get_height());
        for (uint i = 8*l.y+l.x; i < 100; i += 64)
            tile[i] = src.read(hybridCoord(i, grp, size));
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
                                  uint2 g [[thread_position_in_grid]], uint2 l [[thread_position_in_threadgroup]],
                                  uint2 grp [[threadgroup_position_in_grid]]) {
        threadgroup float4 tile[100];
        const uint2 size(src.get_width(), src.get_height());
        for (uint i = 8*l.y+l.x; i < 100; i += 64)
            tile[i] = src.read(hybridCoord(i, grp, size), 0);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (any(g >= size)) return;
        // Preserve the actual float restore signal (including overshoot).
        // The original final layer leaves alpha untouched and adds source RGB.
        dst.write(hybridHidden(tile, l, w) + mainColor.read(g), g);
    }
    """
}

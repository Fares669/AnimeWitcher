// SPDX-License-Identifier: GPL-3.0-only
// Geometric video presentation only. CNN/phase residual sampling is not a resize.
// Tables are built at geometry changes; the frame loop has no sinc/trig or readback.
import Foundation
#if canImport(Metal)
import Metal
#endif

enum VideoResizeError: Error { case dimensions, allocation, pipeline, encoder }

struct LanczosAxisTable {
    let source, target, taps: Int
    let starts: [Int32]
    let weights: [Float]
    // Both immediately flanking samples fit in Lanczos' widened positive
    // lobe at 2:1 minification and above, for every subpixel phase.
    var suppressesPlateauAliasing: Bool { source >= 2 * target }

    init(source: Int, target: Int) throws {
        guard (1...32768).contains(source), (1...32768).contains(target) else {
            throw VideoResizeError.dimensions
        }
        self.source = source; self.target = target
        // Lower the cutoff, not just the output sampling rate, on minification.
        let step = Double(source) / Double(target)
        let stretch = max(1, step), radius = Int(ceil(3 * stretch)), n = radius * 2
        taps = n
        var origins = [Int32](), w = [Float]()
        origins.reserveCapacity(target); w.reserveCapacity(target * n)
        func sinc(_ x: Double) -> Double { abs(x) < 1e-10 ? 1 : sin(.pi * x) / (.pi * x) }
        for u in 0..<target {
            let center = (Double(u) + 0.5) * step - 0.5
            let first = Int(floor(center)) - radius + 1
            origins.append(Int32(first))
            let offset = w.count
            var sum = 0.0
            for i in 0..<n {
                let x = (Double(first + i) - center) / stretch
                let l = abs(x) < 3 ? sinc(x) * sinc(x / 3) : 0
                w.append(Float(l)); sum += l
            }
            let inv = Float(1 / sum)
            for i in offset..<w.count { w[i] *= inv }
        }
        starts = origins; weights = w
    }
}

#if canImport(Metal)
/// One immutable axis shared by every pixel in a column or row.
struct VideoResizeAxis {
    let starts, weights: MTLBuffer
    let params: SIMD4<UInt32>  // vertical, taps, source length, flags
    let suppressesPlateauAliasing: Bool
    let outputWidth, outputHeight: Int

    init(_ device: MTLDevice, vertical: Bool, source: Int, width: Int, height: Int) throws {
        let table = try LanczosAxisTable(source: source, target: vertical ? height : width)
        func upload<T>(_ values: [T]) throws -> MTLBuffer {
            guard let b = values.withUnsafeBufferPointer({ ptr in device.makeBuffer(bytes: ptr.baseAddress!,
                length: ptr.count * MemoryLayout<T>.stride, options: .storageModeShared) })
            else { throw VideoResizeError.allocation }
            return b
        }
        starts = try upload(table.starts); weights = try upload(table.weights)
        params = SIMD4(vertical ? 1 : 0, UInt32(table.taps), UInt32(source), 0)
        suppressesPlateauAliasing = table.suppressesPlateauAliasing
        outputWidth = width; outputHeight = height
    }
    func bind(_ enc: MTLComputeCommandEncoder, opaque: Bool, allowPlateauGuard: Bool = false) {
        enc.setBuffer(starts, offset: 0, index: 3)
        enc.setBuffer(weights, offset: 0, index: 4)
        var p = params
        if opaque { p.w |= 1 }
        if allowPlateauGuard && suppressesPlateauAliasing { p.w |= 2 }
        enc.setBytes(&p, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 5)
    }
}

/// A plan owns just one private separable intermediate (half-float in production) for a
/// two-axis resize. Each instance belongs to a serial runtime/in-flight slot.
final class VideoResizePlan {
    let widths: SIMD4<Int32> // source w/h and destination w/h
    let first: VideoResizeAxis?
    let second: VideoResizeAxis?
    let middle: MTLTexture?
    static func scratchBytes(_ w: Int, _ h: Int, _ dw: Int, _ dh: Int, fullFloat: Bool = false) -> Int {
        w != dw && h != dh ? w * dh * (fullFloat ? 16 : 8) : 0
    }

    init(_ device: MTLDevice, _ w: Int, _ h: Int, _ dw: Int, _ dh: Int, fullFloat: Bool = false) throws {
        guard [w,h,dw,dh].allSatisfy({ (1...32768).contains($0) }) else { throw VideoResizeError.dimensions }
        widths = SIMD4(Int32(w), Int32(h), Int32(dw), Int32(dh))
        let vertical = h == dh ? nil : try VideoResizeAxis(device, vertical: true, source: h, width: w, height: dh)
        let horizontal = w == dw ? nil : try VideoResizeAxis(device, vertical: false, source: w, width: dw, height: dh)
        first = vertical ?? horizontal
        second = vertical == nil ? nil : horizontal
        if Self.scratchBytes(w, h, dw, dh) != 0 {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fullFloat ? .rgba32Float : .rgba16Float, width: w, height: dh, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw VideoResizeError.allocation }
            t.label = "Lanczos3 separable intermediate"; middle = t
        } else { middle = nil }
    }
}

/// Identity uses an integer-coordinate copy (possibly packing BGRA/alpha),
/// never a geometric filter. Changed axes use FP32 accumulation and 0.7
/// soft anti-ringing. The usual central-tap clamp stays unchanged except
/// for a local plateau guard when reducing an axis by at least 2:1.
final class VideoMetalResizer {
    let copy, axis: MTLComputePipelineState
    static let math = """
    inline uint2 awTap(uint2 p, int i, uint4 cfg) {
        uint at = uint(clamp(i, 0, int(cfg.z) - 1));
        return cfg.x != 0 ? uint2(p.x, at) : uint2(at, p.y);
    }
    inline float4 awRing(float4 sum, float4 a, float4 b) {
        return mix(sum, clamp(sum, min(a,b), max(a,b)), 0.7f);
    }
    struct AWRingTaps { float4 left, a, b, right; };
    inline bool awPlateauGuard(uint4 cfg) { return (cfg.w & 2u) != 0; }
    inline bool awOpaque(uint4 cfg) { return (cfg.w & 1u) != 0; }
    inline void awCaptureRingTap(thread AWRingTaps &edge, uint j, uint middle,
                                 float4 v, bool protect) {
        if (j + 1 == middle) edge.a = v;
        if (j == middle) edge.b = v;
        if (protect) {
            if (j + 2 == middle) edge.left = v;
            if (j == middle + 1) edge.right = v;
        }
    }
    inline float4 awRing(float4 sum, AWRingTaps edge, bool protect) {
        float4 lo = min(edge.a, edge.b), hi = max(edge.a, edge.b);
        if (protect) {
            // A central pair on the crest/trough of a narrow stripe can
            // incorrectly clamp away the antialiased mean. Require BOTH
            // neighboring samples to support widening. The soft margin
            // keeps monotone edges and weak/nonflat features on the old
            // clamp without an abrupt change at the threshold.
            float3 margin = max(4.0f * (hi.rgb - lo.rgb), float3(32.0f / 255.0f));
            lo.rgb -= max(lo.rgb - max(edge.left.rgb, edge.right.rgb) - margin, float3(0.f));
            hi.rgb += max(min(edge.left.rgb, edge.right.rgb) - hi.rgb - margin, float3(0.f));
        }
        return mix(sum, clamp(sum, lo, hi), 0.7f);
    }
    """
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    """ + "\n" + math + "\n" + """
    kernel void awCopy(texture2d<float, access::read> src [[texture(0)]],
                       texture2d<float, access::write> dst [[texture(1)]],
                       constant uint &opaque [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
        if (g.x >= dst.get_width() || g.y >= dst.get_height()) return;
        float4 v = src.read(g); if (opaque != 0) v.a = 1.f;
        dst.write(v, g);
    }
    kernel void awLanczos(texture2d<float, access::read> src [[texture(0)]],
                          texture2d<float, access::write> dst [[texture(1)]],
                          device const int *starts [[buffer(3)]], device const float *weights [[buffer(4)]],
                          constant uint4 &cfg [[buffer(5)]], uint2 g [[thread_position_in_grid]]) {
        if (g.x >= dst.get_width() || g.y >= dst.get_height()) return;
        uint u = cfg.x != 0 ? g.y : g.x, n = cfg.y;
        int first = starts[u];
        float4 sum = 0.f;
        AWRingTaps edge{};
        const bool protect = awPlateauGuard(cfg);
        for (uint j = 0; j < n; ++j) {
            float4 v = src.read(awTap(g, first + int(j), cfg));
            sum += v * weights[u * n + j];
            awCaptureRingTap(edge, j, n / 2, v, protect);
        }
        float4 v = awRing(sum, edge, protect);
        if (awOpaque(cfg)) v.a = 1.f;
        dst.write(v, g);
    }
    """
    init(_ device: MTLDevice) throws {
        let lib = try device.makeLibrary(source: Self.source, options: nil)
        guard let c = lib.makeFunction(name: "awCopy"), let f = lib.makeFunction(name: "awLanczos")
        else { throw VideoResizeError.pipeline }
        copy = try device.makeComputePipelineState(function: c)
        axis = try device.makeComputePipelineState(function: f)
    }
    static func dispatch(_ enc: MTLComputeCommandEncoder, _ p: MTLComputePipelineState, _ width: Int, _ height: Int) {
        let x = min(32, p.threadExecutionWidth), y = min(8, max(1, p.maxTotalThreadsPerThreadgroup / x))
        enc.dispatchThreadgroups(MTLSize(width:(width+x-1)/x, height:(height+y-1)/y, depth:1),
                                 threadsPerThreadgroup:MTLSize(width:x,height:y,depth:1))
    }
    func encodeAxis(_ step: VideoResizeAxis?, src: MTLTexture, dst: MTLTexture,
                    opaque: Bool, cb: MTLCommandBuffer) throws {
        guard let enc = cb.makeComputeCommandEncoder() else { throw VideoResizeError.encoder }
        let p = step == nil ? copy : axis
        enc.label = step == nil ? "Video pack (no resize)" : "Separable Lanczos3"
        enc.setComputePipelineState(p); enc.setTexture(src, index:0); enc.setTexture(dst, index:1)
        if let step { step.bind(enc, opaque: opaque, allowPlateauGuard: true) }
        else { var o: UInt32 = opaque ? 1 : 0; enc.setBytes(&o, length:4, index:0) }
        Self.dispatch(enc, p, dst.width, dst.height); enc.endEncoding()
    }
    func encode(_ plan: VideoResizePlan, src: MTLTexture, dst: MTLTexture, opaque: Bool, cb: MTLCommandBuffer) throws {
        if let mid = plan.middle, let second = plan.second {
            try encodeAxis(plan.first, src:src, dst:mid, opaque:false, cb:cb)
            try encodeAxis(second, src:mid, dst:dst, opaque:opaque, cb:cb)
        } else {
            try encodeAxis(plan.first, src:src, dst:dst, opaque:opaque, cb:cb)
        }
    }
}
#endif

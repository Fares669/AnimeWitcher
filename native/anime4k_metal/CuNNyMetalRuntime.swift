// SPDX-License-Identifier: GPL-3.0-only
import CoreVideo
import Foundation
import Metal

final class CuNNyMetalProgram {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let input, conv, output: MTLComputePipelineState
    let cache: CVMetalTextureCache
    private let pipelineLock = NSLock()
    private var cachedHybrid: CuNNyMetalHybrid?
    private var cachedHybridAdaptive: CuNNyMetalHybrid?
    private var sharpPipeline: MTLComputePipelineState?
    private var cachedRGB: (input: MTLComputePipelineState, output: MTLComputePipelineState)?

    private var resizePair: (scaler: VideoMetalResizer, reconstruction: MTLComputePipelineState)?

    /// Exact 2x and native DS never compile or allocate the fractional path.
    func fractionalPipelines() throws -> (scaler: VideoMetalResizer, reconstruction: MTLComputePipelineState) {
        pipelineLock.lock(); defer { pipelineLock.unlock() }
        if let pair = resizePair { return pair }
        let lib = try Self.makeLibrary(device:device, source:CuNNyMetalKernels.fractionalSource)
        let pair = (scaler: try VideoMetalResizer(device), reconstruction: try Self.pipeline(lib,"cunnyLanczosFirst"))
        resizePair = pair; return pair
    }

    private static func makeLibrary(device: MTLDevice, source: String) throws -> MTLLibrary {
        let options = MTLCompileOptions()
        options.fastMathEnabled = false
        return try device.makeLibrary(source:source, options:options)
    }

    private static func pipeline(_ library: MTLLibrary, _ name: String) throws -> MTLComputePipelineState {
        guard let f = library.makeFunction(name:name) else { throw CuNNyError.unsupported }
        let p = try library.device.makeComputePipelineState(function:f)
        guard p.maxTotalThreadsPerThreadgroup >= 64 else { throw CuNNyError.unsupported }
        return p
    }

    func hybridFrontEnd(adaptive: Bool = false) throws -> CuNNyMetalHybrid {
        pipelineLock.lock(); defer { pipelineLock.unlock() }
        if adaptive {
            if let h = cachedHybridAdaptive { return h }
            let h = try CuNNyMetalHybrid(device, adaptive: true)
            cachedHybridAdaptive = h
            return h
        }
        if let h = cachedHybrid { return h }
        let h = try CuNNyMetalHybrid(device)
        cachedHybrid = h
        return h
    }

    func sharpenOutput() throws -> MTLComputePipelineState {
        pipelineLock.lock(); defer { pipelineLock.unlock() }
        if let sharpPipeline { return sharpPipeline }
        let lib = try Self.makeLibrary(device:device, source:CuNNyMetalKernels.sharpSource)
        let p = try Self.pipeline(lib,"cunnySharpOutput")
        sharpPipeline = p
        return p
    }

    func rgbPipelines() throws -> (input: MTLComputePipelineState, output: MTLComputePipelineState) {
        pipelineLock.lock(); defer { pipelineLock.unlock() }
        if let pair = cachedRGB { return pair }
        let lib = try Self.makeLibrary(device:device, source:CuNNyMetalKernels.rgbSource)
        let pair = (input: try Self.pipeline(lib,"cunnyRGBInput"), output: try Self.pipeline(lib,"cunnyRGBOutput"))
        cachedRGB = pair
        return pair
    }

    init(_ device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw CuNNyError.unsupported }
        queue = q
        let lib = try Self.makeLibrary(device:device, source:CuNNyMetalKernels.baseSource)
        input = try Self.pipeline(lib,"cunnyInput")
        conv = try Self.pipeline(lib,"cunnyConv")
        output = try Self.pipeline(lib,"cunnyOutput")
        var c: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &c) == kCVReturnSuccess, let c
        else { throw CuNNyError.unsupported }
        cache = c
    }

    func view(_ buf: CVPixelBuffer, usage: MTLTextureUsage) throws -> (CVMetalTexture, MTLTexture) {
        guard CVPixelBufferGetPixelFormatType(buf) == kCVPixelFormatType_32BGRA
        else { throw CuNNyError.unsupported }
        var wrapper: CVMetalTexture?
        let attrs = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        let code = CVMetalTextureCacheCreateTextureFromImage(nil, cache, buf, attrs,
            .bgra8Unorm, CVPixelBufferGetWidth(buf), CVPixelBufferGetHeight(buf), 0, &wrapper)
        guard code == kCVReturnSuccess, let ref = wrapper, let tex = CVMetalTextureGetTexture(ref)
        else { throw CuNNyError.unsupported }
        return (ref, tex)
    }
}

/// One bounded source-sized ping-pong working set and one GPU command buffer
/// in flight per active player, regardless of the number of hidden layers.
/// Float accumulation; compact half *storage* admitted only after GPU golden.
final class CuNNyMetalRuntime {
    private struct Layer {
        let inGroups, outGroups: Int
        let bias, weights: MTLBuffer
    }
    let program: CuNNyMetalProgram
    let estimatedImageBytes: Int
    private let layers: [Layer]
    private let scratch: [MTLTexture]
    private let hybrid: CuNNyMetalHybrid?
    private let restored: MTLTexture?
    private let pool: CVPixelBufferPool
    private let lock = NSLock()
    private var busy = false
    private let width, height, outputW, outputH: Int
    private let color: SIMD4<Float>
    private let hiddenActivation: UInt32 // 0 = clipped 0...1; 2 = ReLU
    private let isRGB: Bool
    private let inputPipeline, finalPipeline: MTLComputePipelineState
    private let sharpen: SIMD2<Float>?
    private let fractional: (scaler: VideoMetalResizer, reconstruction: MTLComputePipelineState, plan: VideoResizePlan)?
    private let lineStrength: Float

    init(program: CuNNyMetalProgram, weights: CuNNyWeights, configuration c: CuNNyMetalConfiguration) throws {
        guard c.eligible, let color = c.color else { throw CuNNyError.unsupported }
        self.color = color
        lineStrength = Float(c.adaptiveLines ?? 0) * 0.25
        isRGB = weights.isRGB
        sharpen = c.sharpness.parameters
        if weights.isRGB {
            guard c.nativeResolutionDS != true && c.sharpness == .original else { throw CuNNyError.unsupported }
            let rgb = try program.rgbPipelines()
            inputPipeline = rgb.input
            finalPipeline = rgb.output
        } else {
            inputPipeline = program.input
            finalPipeline = sharpen == nil ? program.output : try program.sharpenOutput()
        }
        hiddenActivation = weights.relu ? 2 : 0
        self.program = program
        width = c.sourceWidth; height = c.sourceHeight
        outputW = c.outputWidth; outputH = c.outputHeight

        let d = program.device
        func upload(_ a: [Float]) throws -> MTLBuffer {
            let b = a.withUnsafeBufferPointer { p in
                d.makeBuffer(bytes: p.baseAddress!, length: p.count * MemoryLayout<Float>.stride, options: .storageModeShared)
            }
            guard let b else { throw CuNNyError.outOfMemory }
            return b
        }
        layers = try weights.layers.map { Layer(inGroups: max(1,$0.inputs/4), outGroups: $0.outputs/4,
                                                bias: try upload($0.bias), weights: try upload($0.weights)) }
        var depths = [1,1]
        for (i, l) in weights.layers.enumerated() { depths[i % 2] = max(depths[i % 2], l.outputs/4) }
        let wantsHybrid = c.hybridRestore == true
        // The extra half-RGBA restored RGB texture must live through the last
        // CuNNy residual; the restore front-end reuses both CuNNy scratch arrays.
        let useFractional = c.nativeResolutionDS != true && (outputW != 2 * width || outputH != 2 * height)
        let resizeBytes = useFractional ? VideoResizePlan.scratchBytes(2 * width, 2 * height, outputW, outputH) : 0
        let byteEstimate = resizeBytes + width * height * 8 * (depths[0] + depths[1] + (wantsHybrid ? 1 : 0))
            + outputW * outputH * 4 * 3
        estimatedImageBytes = byteEstimate
        // Do not attempt a 256 MiB budget on a low-memory device. This
        // is an upper admission bound, not a measured total VRAM figure.
        let budget = min(UInt64(256 * 1024 * 1024), ProcessInfo.processInfo.physicalMemory / 16)
        guard UInt64(byteEstimate) <= budget else { throw CuNNyError.outOfMemory }
        if useFractional {
            let pair = try program.fractionalPipelines()
            fractional = (pair.scaler, pair.reconstruction, try VideoResizePlan(d, width*2, height*2, outputW, outputH))
        } else { fractional = nil }
        if wantsHybrid {
            hybrid = try program.hybridFrontEnd(adaptive: (c.adaptiveLines ?? 0) > 0)
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: c.sourceWidth,
                                                               height: c.sourceHeight, mipmapped: false)
            desc.usage = [.shaderRead, .shaderWrite]; desc.storageMode = .private
            guard let t = d.makeTexture(descriptor: desc) else { throw CuNNyError.outOfMemory }
            t.label = "Hybrid source-sized restored RGB"
            restored = t
        } else {
            hybrid = nil; restored = nil
        }
        var tmp = [MTLTexture]()
        for depth in depths {
            let desc = MTLTextureDescriptor()
            desc.textureType = .type2DArray; desc.width = c.sourceWidth; desc.height = c.sourceHeight
            desc.arrayLength = depth; desc.pixelFormat = .rgba16Float
            desc.usage = [.shaderRead, .shaderWrite]; desc.storageMode = .private
            guard let t = d.makeTexture(descriptor: desc) else { throw CuNNyError.outOfMemory }
            tmp.append(t)
        }
        scratch = tmp
        var p: CVPixelBufferPool?
        let attrs: [String: Any] = [
            kCVPixelBufferWidthKey as String: c.outputWidth, kCVPixelBufferHeightKey as String: c.outputHeight,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        guard CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &p) == kCVReturnSuccess, let p
        else { throw CuNNyError.outOfMemory }
        pool = p
    }

    private func reserve() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !busy else { return false }; busy = true; return true
    }

    private func release() { lock.lock(); busy = false; lock.unlock() }

    // An NSLock serialises admission only; it is never held across GPU execution.
    // false = no callback, bypass this frame; throw = disable the active plan.
    func submit(_ input: CVPixelBuffer, completion: @escaping (CVPixelBuffer?) -> Void) throws -> Bool {
        guard CVPixelBufferGetWidth(input) == width, CVPixelBufferGetHeight(input) == height,
              CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA else { throw CuNNyError.unsupported }
        if let transfer = CVBufferGetAttachment(input, kCVImageBufferTransferFunctionKey, nil)?.takeUnretainedValue() {
            // Conservative native guard in addition to the upstream media metadata gate.
            let sdr: [CFString] = [kCVImageBufferTransferFunction_ITU_R_709_2,
                                   kCVImageBufferTransferFunction_sRGB, kCVImageBufferTransferFunction_SMPTE_240M_1995,
                                   kCVImageBufferTransferFunction_UseGamma]
            guard sdr.contains(where: { CFEqual(transfer, $0) }) else { throw CuNNyError.unsupported }
        }
        guard reserve() else { return false }
        do {
            var out: CVPixelBuffer?
            let aux = [kCVPixelBufferPoolAllocationThresholdKey as String: 3] as CFDictionary
            let code = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux, &out)
            if code == kCVReturnWouldExceedAllocationThreshold { release(); return false }
            guard code == kCVReturnSuccess, let out else { throw CuNNyError.outOfMemory }
            // Only propagate color, not spatial aperture / pixel-aspect metadata
            // from a buffer of a different size. Clear stale pooled attachments.
            CVBufferRemoveAllAttachments(out)
            for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey,
                        kCVImageBufferGammaLevelKey, kCVImageBufferYCbCrMatrixKey,
                        kCVImageBufferICCProfileKey, kCVImageBufferCGColorSpaceKey] {
                var mode = CVAttachmentMode.shouldPropagate
                if let value = CVBufferGetAttachment(input, key, &mode) {
                    CVBufferSetAttachment(out, key, value.takeUnretainedValue(), mode)
                }
            }
            let (ir, src) = try program.view(input, usage: .shaderRead)
            let (orr, dst) = try program.view(out, usage: .shaderWrite)
            guard let cb = program.queue.makeCommandBuffer() else { throw CuNNyError.failedGPU }
            let neuralInput: MTLTexture
            if let hybrid, let restored {
                cb.label = "Anime4K Restore CNN S + CuNNy2 NVL SDR"
                try hybrid.encode(source: src, temporary: scratch, output: restored, strength: lineStrength, into: cb)
                neuralInput = restored
            } else {
                cb.label = "CuNNy SDR"
                neuralInput = src
            }
            let threads = MTLSize(width:8, height:8, depth:1)
            var k = color
            for (i, l) in layers.enumerated() {
                guard let enc = cb.makeComputeCommandEncoder() else { throw CuNNyError.failedGPU }
                enc.label = "CuNNy layer " + String(i)
                enc.setComputePipelineState(i == 0 ? inputPipeline : program.conv)
                enc.setTexture(i == 0 ? neuralInput : scratch[(i - 1) % 2], index: 0)
                enc.setTexture(scratch[i % 2], index: 1)
                enc.setBuffer(l.weights, offset:0, index:0)
                enc.setBuffer(l.bias, offset:0, index:1)
                if i == 0 {
                    if !isRGB {
                        enc.setBytes(&k, length:16, index:2)
                        var activation = hiddenActivation
                        enc.setBytes(&activation, length:4, index:3)
                    }
                }
                else {
                    var p = SIMD2<UInt32>(UInt32(l.inGroups), i == layers.count - 1 ? 1 : hiddenActivation)
                    enc.setBytes(&p, length:8, index:2)
                }
                enc.dispatchThreadgroups(MTLSize(width:(width+7)/8, height:(height+7)/8, depth:l.outGroups),
                                         threadsPerThreadgroup:threads)
                enc.endEncoding()
            }
            guard let enc = cb.makeComputeCommandEncoder() else { throw CuNNyError.failedGPU }
            enc.setTexture(neuralInput, index:0); enc.setTexture(scratch[(layers.count - 1) % 2], index:1)
            if let f = fractional, let first = f.plan.first {
                // Reconstruct only the virtual 2x lattice taps needed by the first
                // Lanczos axis. Never allocate a full-sized RGB 2x scratch image.
                let out = f.plan.middle ?? dst
                enc.label = "CuNNy shuffle + Lanczos3 first axis"
                enc.setComputePipelineState(f.reconstruction)
                enc.setTexture(out, index:2); enc.setBytes(&k, length:16, index:0)
                var sharp = sharpen ?? .zero
                var mode: UInt32 = isRGB ? 2 : (sharpen == nil ? 0 : 1)
                enc.setBytes(&sharp, length:8, index:1); enc.setBytes(&mode, length:4, index:2)
                first.bind(enc, opaque:isRGB)
                VideoMetalResizer.dispatch(enc, f.reconstruction, out.width, out.height)
                enc.endEncoding()
                if let mid = f.plan.middle, let second = f.plan.second {
                    try f.scaler.encodeAxis(second, src:mid, dst:dst, opaque:isRGB, cb:cb)
                }
            } else {
                enc.label = sharpen == nil ? "CuNNy shuffle + color reconstruction" : "CuNNy DS sharpen + color reconstruction"
                enc.setComputePipelineState(finalPipeline)
                enc.setTexture(dst, index:2)
                if !isRGB { enc.setBytes(&k, length:16, index:0) }
                if var p = sharpen { enc.setBytes(&p, length:8, index:1) }
                enc.dispatchThreadgroups(MTLSize(width:(outputW+7)/8,height:(outputH+7)/8,depth:1),
                                         threadsPerThreadgroup:threads)
                enc.endEncoding()
            }
            cb.addCompletedHandler { [self, input, out, ir, orr] finished in
                withExtendedLifetime((input, ir, orr)) {
                    release()
                    completion(finished.status == .completed ? out : nil)
                }
            }
            cb.commit(); return true
        } catch { release(); throw error }
    }
}

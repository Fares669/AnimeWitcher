// Copyright 2026 AnimeWitcher contributors
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import CoreVideo
import Foundation
import IOSurface
import Metal

struct Anime4KMetalRuntimeConfiguration: Equatable {
    let shaderPaths: [String]
    let pipelineHash: String
    let sourceWidth: Int
    let sourceHeight: Int
    let outputWidth: Int
    let outputHeight: Int
    let precision: Anime4KMetalPrecisionPolicy

    init(
        shaderPaths: [String],
        pipelineHash: String,
        sourceWidth: Int,
        sourceHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        precision: Anime4KMetalPrecisionPolicy = .mixedFP16
    ) {
        self.shaderPaths = shaderPaths
        self.pipelineHash = pipelineHash
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.precision = precision
    }
}

enum Anime4KMetalRuntimeStatus: Equatable {
    case disabled
    case ready
    case failed(String)
}

enum Anime4KMetalRuntimeSubmission: Equatable {
    case submitted
    case bypassed
    case busy
}

struct Anime4KMetalSlotLease: Equatable {
    let slot: Int
    let epoch: UInt64
}

/// Keeps the finite GPU working set bounded across configure/disable cycles.
/// A slot owned by an older command buffer never becomes reusable merely
/// because a new pipeline configuration was installed.
struct Anime4KMetalSlotLedger {
    private let capacity: Int
    private var availableSlots: [Int]
    private var inflightEpochBySlot: [Int: UInt64] = [:]
    private(set) var epoch: UInt64 = 0

    init(capacity: Int) {
        self.capacity = capacity
        self.availableSlots = Array(0..<capacity)
    }

    var availableCount: Int { availableSlots.count }
    var inflightCount: Int { inflightEpochBySlot.count }

    mutating func reserve() -> Anime4KMetalSlotLease? {
        guard !availableSlots.isEmpty else { return nil }
        let slot = availableSlots.removeFirst()
        inflightEpochBySlot[slot] = epoch
        return Anime4KMetalSlotLease(slot: slot, epoch: epoch)
    }

    mutating func advanceEpoch() {
        epoch &+= 1
        availableSlots = (0..<capacity).filter {
            inflightEpochBySlot[$0] == nil
        }
    }

    mutating func release(_ lease: Anime4KMetalSlotLease) {
        guard inflightEpochBySlot[lease.slot] == lease.epoch else {
            return
        }
        inflightEpochBySlot.removeValue(forKey: lease.slot)
        guard !availableSlots.contains(lease.slot) else { return }
        availableSlots.append(lease.slot)
        availableSlots.sort()
    }
}

enum Anime4KMetalRuntimeError: Error, LocalizedError {
    case invalidDimensions
    case workingSetLimit
    case commandQueueUnavailable
    case textureCacheCreation(CVReturn)
    case shaderRead(String)
    case shaderCompile(String)
    case pipelineFunction(String)
    case outputPoolCreation(CVReturn)
    case outputBufferCreation(CVReturn)
    case inputTextureCreation(CVReturn)
    case outputTextureCreation(CVReturn)
    case missingTexture(String)
    case scratchTextureUnavailable(width: Int, height: Int)
    case commandBufferUnavailable
    case encoderUnavailable(String)
    case invalidWhen(String)

    case unsupportedColorSurface

    var errorDescription: String? {
        switch self {
        case .workingSetLimit:
            return "Anime4K live working set exceeds its admission budget"
        case .unsupportedColorSurface:
            return "Anime4K Metal requires a supported SDR BGRA8 presentation surface"
        case .invalidDimensions:
            return "Anime4K Metal runtime received invalid dimensions"
        case .commandQueueUnavailable:
            return "Anime4K Metal command queue is unavailable"
        case .textureCacheCreation(let value):
            return "Anime4K Metal texture-cache creation failed: \(value)"
        case .shaderRead(let path):
            return "Anime4K Metal shader could not be read: \(path)"
        case .shaderCompile(let detail):
            return "Anime4K Metal shader compilation failed: \(detail)"
        case .pipelineFunction(let name):
            return "Anime4K Metal kernel function is missing: \(name)"
        case .outputPoolCreation(let value):
            return "Anime4K Metal output pool creation failed: \(value)"
        case .outputBufferCreation(let value):
            return "Anime4K Metal output buffer creation failed: \(value)"
        case .inputTextureCreation(let value):
            return "Anime4K Metal input texture creation failed: \(value)"
        case .outputTextureCreation(let value):
            return "Anime4K Metal output texture creation failed: \(value)"
        case .missingTexture(let name):
            return "Anime4K Metal input texture is missing: \(name)"
        case let .scratchTextureUnavailable(width, height):
            return "Anime4K Metal scratch texture allocation failed: \(width)×\(height)"
        case .commandBufferUnavailable:
            return "Anime4K Metal command buffer is unavailable"
        case .encoderUnavailable(let name):
            return "Anime4K Metal encoder is unavailable for: \(name)"
        case .invalidWhen(let expression):
            return "Anime4K Metal WHEN expression is invalid: \(expression)"
        }
    }
}

/// The FBO has *already* gone through mpv's range, matrix and chroma
/// conversion. These are coded R′G′B′ values in a non-sRGB-unorm texture:
/// do not range-expand, decode a transfer, or apply YCbCr coefficients again.
enum Anime4KVideoColor {
    // RGB interpretation only. Pixel aspect, clean aperture, chroma siting
    // and YCbCr conversion metadata do not describe the newly sized RGB image.
    static let outputKeys: [CFString] = [
        kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey,
        kCVImageBufferGammaLevelKey, kCVImageBufferICCProfileKey, kCVImageBufferCGColorSpaceKey,
    ]

    static func accepts(_ image: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA else { return false }
        // The GL-backed carrier often has no transfer attachment. Such buffers
        // are admitted by the independent source SDR metadata gate. A contrary
        // per-frame tag always wins, even on a track switch.
        guard let transfer = CVBufferGetAttachment(image, kCVImageBufferTransferFunctionKey, nil)?
            .takeUnretainedValue() else { return true }
        return CFEqual(transfer, kCVImageBufferTransferFunction_ITU_R_709_2)
            || CFEqual(transfer, kCVImageBufferTransferFunction_sRGB)
            || CFEqual(transfer, kCVImageBufferTransferFunction_ITU_R_2020)
            || CFEqual(transfer, kCVImageBufferTransferFunction_SMPTE_240M_1995)
            || CFEqual(transfer, kCVImageBufferTransferFunction_UseGamma)
    }

    static func copyAppearance(from input: CVPixelBuffer, to output: CVPixelBuffer) {
        guard input !== output else { return }
        // All distinct destinations are owned by the renderer for this frame.
        // Limiting removal to RGB appearance tags leaves unrelated
        // caller-owned metadata untouched. Never retain stale pooled tags.
        for key in outputKeys {
            var mode = CVAttachmentMode.shouldPropagate
            if let value = CVBufferGetAttachment(input, key, &mode)?.takeUnretainedValue() {
                var oldMode = CVAttachmentMode.shouldPropagate
                if let old = CVBufferGetAttachment(output, key, &oldMode)?.takeUnretainedValue() {
                    if oldMode == mode && CFEqual(old, value) { continue }
                    // Core Video can keep separate values for the same key
                    // in the two propagation dictionaries. Clear the old mode.
                    if oldMode != mode { CVBufferRemoveAttachment(output, key) }
                }
                CVBufferSetAttachment(output, key, value, mode)
            } else {
                CVBufferRemoveAttachment(output, key)
            }
        }
        // No changes to the caller's presentation geometry. For pooled
        // surfaces (created without geometry tags), geometry stays absent.
    }
}

final class Anime4KMetalRuntime {
    private struct CompiledPass {
        let shader: Anime4KMetalShader
        let sourceName: String
        var pipeline: MTLComputePipelineState?
        let geometryOnly: Bool
    }

    private struct ScratchDescriptor: Equatable {
        let width: Int
        let height: Int
        let format: MTLPixelFormat
    }

    /// During planning, inputs and output identify logical SAVE versions. In
    /// the executable plan they identify physical scratch slots (-1 = input).
    private struct PassBinding {
        let index: Int
        let compiled: CompiledPass
        let inputs: [Int]
        let output: Int
    }

    private struct FramePlan {
        let passes: [PassBinding]
        let final: Int
        let scratch: [ScratchDescriptor]
        let fullFloat: Bool
    }

    /// Mutated only by the holder of this in-flight slot's lease. A new
    /// configuration gets fresh workspaces; old commands retain their own.
    private final class SlotWorkspace {
        var inputWidth = 0
        var inputHeight = 0
        var plan: FramePlan?
        var textures: [MTLTexture] = []
        var opaqueCopySource: MTLTexture?
        var resizes: [Int: VideoResizePlan] = [:]
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let textureCache: CVMetalTextureCache
    private let linearSampler: MTLSamplerState
    private let resizer: VideoMetalResizer
    private let opaqueOutput: Bool
    private let liveWorkingSetLimit: UInt64?
    private let poolAllocationLimit = [
        kCVPixelBufferPoolAllocationThresholdKey as String: 3
    ] as CFDictionary
    private let maxInflightFrames: Int
    private let stateLock = NSLock()

    private var compiledPasses: [CompiledPass] = []
    private var activeConfiguration: Anime4KMetalRuntimeConfiguration?
    private var outputPool: CVPixelBufferPool?
    private var slotLedger: Anime4KMetalSlotLedger
    private var workspaces: [SlotWorkspace]
    private var telemetryAccumulator = Anime4KMetalTelemetryAccumulator()
    private var _status: Anime4KMetalRuntimeStatus = .disabled
    private var _compileGeneration = 0

    var status: Anime4KMetalRuntimeStatus {
        stateLock.withLock { _status }
    }

    var compileGeneration: Int {
        stateLock.withLock { _compileGeneration }
    }

    var materializedPipelineCount: Int {
        stateLock.withLock { compiledPasses.lazy.filter { !$0.geometryOnly && $0.pipeline != nil }.count }
    }

    var telemetry: Anime4KMetalRuntimeTelemetry {
        stateLock.withLock { telemetryAccumulator.snapshot }
    }

    func recordLateOrDroppedFrame() {
        stateLock.withLock {
            telemetryAccumulator.recordLateOrDroppedFrame()
        }
    }

    init(device: MTLDevice, maxInflightFrames: Int = 3, opaqueOutput: Bool = false, liveWorkingSetLimit: UInt64? = nil) throws {
        guard maxInflightFrames > 0 else {
            throw Anime4KMetalRuntimeError.invalidDimensions
        }
        guard let queue = device.makeCommandQueue() else {
            throw Anime4KMetalRuntimeError.commandQueueUnavailable
        }

        var cache: CVMetalTextureCache?
        let cacheResult = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            device,
            nil,
            &cache
        )
        guard cacheResult == kCVReturnSuccess, let cache else {
            throw Anime4KMetalRuntimeError.textureCacheCreation(cacheResult)
        }

        let linearDescriptor = MTLSamplerDescriptor()
        linearDescriptor.minFilter = .linear
        linearDescriptor.magFilter = .linear
        linearDescriptor.sAddressMode = .clampToEdge
        linearDescriptor.tAddressMode = .clampToEdge
        guard let linear = device.makeSamplerState(descriptor: linearDescriptor) else {
            throw Anime4KMetalRuntimeError.shaderCompile("linear sampler")
        }

        self.device = device
        self.commandQueue = queue
        self.textureCache = cache
        self.linearSampler = linear
        self.resizer = try VideoMetalResizer(device)
        self.opaqueOutput = opaqueOutput
        self.liveWorkingSetLimit = liveWorkingSetLimit
        self.maxInflightFrames = maxInflightFrames
        self.slotLedger = Anime4KMetalSlotLedger(capacity: maxInflightFrames)
        self.workspaces = (0..<maxInflightFrames).map { _ in SlotWorkspace() }
    }

    func configure(_ configuration: Anime4KMetalRuntimeConfiguration) throws {
        guard (1...16384).contains(configuration.sourceWidth),
              (1...16384).contains(configuration.sourceHeight),
              (1...16384).contains(configuration.outputWidth),
              (1...16384).contains(configuration.outputHeight),
              !configuration.shaderPaths.isEmpty else {
            return try failAndThrow(.invalidDimensions)
        }

        if stateLock.withLock({ activeConfiguration == configuration && _status == .ready }) {
            return
        }

        do {
            // Geometry, unlike shader paths/hash/arithmetic, is not part of
            // MSL specialization. A window resize or ABR event must not
            // compile every layer again. Keep one current program, not an
            // unbounded cache. New workspaces own any differently sized data.
            let reusable = stateLock.withLock { () -> [CompiledPass]? in
                guard _status == .ready, let old = activeConfiguration,
                      old.shaderPaths == configuration.shaderPaths,
                      old.pipelineHash == configuration.pipelineHash,
                      old.precision == configuration.precision else { return nil }
                return compiledPasses
            }
            var ordered: [CompiledPass]
            if let reusable {
                ordered = reusable
            } else {
                var compiled: [CompiledPass] = []

                for path in configuration.shaderPaths {
                    let url = URL(fileURLWithPath: path)
                    guard let source = try? String(contentsOf: url, encoding: .utf8) else {
                        throw Anime4KMetalRuntimeError.shaderRead(path)
                    }
                    let shaders = try Anime4KMetalShader.parse(source)
                    for shader in shaders {
                        // The pinned AutoDownscalePre shader is purely geometric. Its
                        // eligibility, ordering, BIND/SAVE and dimensions still come
                        // from the file. Do NOT rewrite any learned sampling operation.
                        let copyBody = shader.code.joined().filter { !$0.isWhitespace }
                        let geometryOnly =
                            ["Anime4K-v4.0-AutoDownscalePre-x2", "Anime4K-v4.0-AutoDownscalePre-x4"].contains(shader.name) &&
                            shader.binds.first == "HOOKED" && copyBody == "vec4hook(){returnHOOKED_tex(HOOKED_pos);}"
                        compiled.append(CompiledPass(shader: shader, sourceName: url.lastPathComponent,
                                                     pipeline: nil, geometryOnly: geometryOnly))
                    }
                }
                ordered = try Anime4KMetalShader.executionOrder(compiled) { $0.shader.hook }
            }

            // The live plug-in accepts a single in-flight publication. Preflight
            // on its configuration worker, before committing to a decoder FBO
            // resize or allocating GPU textures. Unbounded file input must not
            // dictate an unbounded allocation on a small phone.
            let preflight: FramePlan?
            if let limit = liveWorkingSetLimit {
                let plan = try makePlan(ordered, nativeWidth: configuration.sourceWidth,
                    nativeHeight: configuration.sourceHeight,
                    outputWidth: configuration.outputWidth, outputHeight: configuration.outputHeight,
                    fullFloat: configuration.precision == .fp32)
                try Self.admitLivePlan(plan, configuration, limit: limit)
                // Compile only the active WHEN branches on the configuration
                // worker. A new viewport can activate more passes; keep the
                // already built states of this same bounded program.
                for binding in plan.passes {
                    try materializePipeline(&ordered[binding.index], precision: configuration.precision)
                }
                let bound = plan.passes.map {
                    PassBinding(index: $0.index, compiled: ordered[$0.index], inputs: $0.inputs, output: $0.output)
                }
                preflight = FramePlan(passes: bound, final: plan.final,
                                      scratch: plan.scratch, fullFloat: plan.fullFloat)
            } else {
                // Still/export callers can submit an input size other than the
                // configuration's advisory source size; preserve that contract.
                for index in ordered.indices {
                    try materializePipeline(&ordered[index], precision: configuration.precision)
                }
                preflight = nil
            }
            let pool = try makeOutputPool(
                width: configuration.outputWidth,
                height: configuration.outputHeight
            )

            stateLock.withLock {
                compiledPasses = ordered
                outputPool = pool
                activeConfiguration = configuration
                workspaces = (0..<maxInflightFrames).map { _ in SlotWorkspace() }
                slotLedger.advanceEpoch()
                telemetryAccumulator.resetTimingWindow()
                if let preflight {
                    for slot in workspaces {
                        slot.plan = preflight
                        slot.inputWidth = configuration.sourceWidth
                        slot.inputHeight = configuration.sourceHeight
                    }
                }
                if reusable == nil { _compileGeneration += 1 }
                _status = .ready
            }
        } catch {
            stateLock.withLock {
                compiledPasses = []
                outputPool = nil
                activeConfiguration = nil
                workspaces = (0..<maxInflightFrames).map { _ in SlotWorkspace() }
                slotLedger.advanceEpoch()
                telemetryAccumulator.resetTimingWindow()
                _status = .failed(String(describing: error))
            }
            throw error
        }
    }

    private func materializePipeline(
        _ pass: inout CompiledPass, precision: Anime4KMetalPrecisionPolicy
    ) throws {
        guard pass.pipeline == nil, !pass.geometryOnly else { return }
        let shader = pass.shader
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(
                source: shader.metalSource(precision: precision, manualFloatFiltering: precision == .fp32),
                options: nil
            )
        } catch {
            throw Anime4KMetalRuntimeError.shaderCompile("\(pass.sourceName)/\(shader.name): \(error)")
        }
        guard let function = library.makeFunction(name: shader.functionName) else {
            throw Anime4KMetalRuntimeError.pipelineFunction(shader.functionName)
        }
        pass.pipeline = try device.makeComputePipelineState(function: function)
    }

    func disable() {
        stateLock.withLock {
            compiledPasses = []
            outputPool = nil
            activeConfiguration = nil
            workspaces = (0..<maxInflightFrames).map { _ in SlotWorkspace() }
            slotLedger.advanceEpoch()
            telemetryAccumulator.resetTimingWindow()
            _status = .disabled
        }
    }

    @discardableResult
    func process(
        pixelBuffer inputBuffer: CVPixelBuffer,
        destinationPixelBuffer: CVPixelBuffer? = nil,
        expectedConfiguration: Anime4KMetalRuntimeConfiguration? = nil,
        completion: @escaping (CVPixelBuffer) -> Void
    ) -> Anime4KMetalRuntimeSubmission {
        var busy = false
        let snapshot: (
            lease: Anime4KMetalSlotLease,
            passes: [CompiledPass],
            workspace: SlotWorkspace,
            configuration: Anime4KMetalRuntimeConfiguration,
            pool: CVPixelBufferPool
        )? = stateLock.withLock {
            guard _status == .ready,
                  let configuration = activeConfiguration,
                  expectedConfiguration == nil || expectedConfiguration == configuration,
                  let pool = outputPool else {
                return nil
            }
            guard let lease = slotLedger.reserve() else {
                telemetryAccumulator.recordLateOrDroppedFrame()
                busy = true
                return nil
            }
            return (lease, compiledPasses, workspaces[lease.slot], configuration, pool)
        }

        guard let snapshot else {
            return busy ? .busy : .bypassed
        }

        do {
            guard Anime4KVideoColor.accepts(inputBuffer),
                  (destinationPixelBuffer.map { CVPixelBufferGetPixelFormatType($0) } ?? kCVPixelFormatType_32BGRA)
                      == kCVPixelFormatType_32BGRA else {
                throw Anime4KMetalRuntimeError.unsupportedColorSurface
            }
            let inputWidth = CVPixelBufferGetWidth(inputBuffer)
            let inputHeight = CVPixelBufferGetHeight(inputBuffer)
            // Live reconfiguration owns compilation; a decoded-grid change
            // arriving first must not compile shaders on the render worker.
            if liveWorkingSetLimit != nil &&
                (inputWidth != snapshot.configuration.sourceWidth || inputHeight != snapshot.configuration.sourceHeight) {
                stateLock.withLock { slotLedger.release(snapshot.lease) }
                return .bypassed
            }
            let outputWidth = snapshot.configuration.outputWidth
            let outputHeight = snapshot.configuration.outputHeight
            let workspace = snapshot.workspace
            if let destinationPixelBuffer,
               CVPixelBufferGetWidth(destinationPixelBuffer) != outputWidth ||
               CVPixelBufferGetHeight(destinationPixelBuffer) != outputHeight {
                throw Anime4KMetalRuntimeError.invalidDimensions
            }
            // Use the surface actually provided by media_kit, not an estimate
            // of the decoder size. Most frames never run the planner.
            let plan: FramePlan
            if let cached = workspace.plan,
               workspace.inputWidth == inputWidth, workspace.inputHeight == inputHeight {
                plan = cached
            } else {
                plan = try makePlan(snapshot.passes, nativeWidth: inputWidth, nativeHeight: inputHeight,
                                    outputWidth: outputWidth, outputHeight: outputHeight,
                                    fullFloat: snapshot.configuration.precision == .fp32)
                // Never accumulate old and new working sets across a resize.
                // This lease's previous GPU work already completed.
                workspace.textures = []
                workspace.opaqueCopySource = nil
                workspace.resizes.removeAll()
                workspace.plan = plan
                workspace.inputWidth = inputWidth
                workspace.inputHeight = inputHeight
            }

            // media_kit normally supplies the exact same CVPixelBuffer as both
            // source and destination; two CVMetalTexture wrappers would mask
            // this alias. A fully gated/SAVE-only graph has nothing to publish.
            let sharedSurface = destinationPixelBuffer.map { Self.sharesSurface(inputBuffer, $0) } ?? false
            if plan.final < 0 && sharedSurface && !opaqueOutput {
                stateLock.withLock { slotLedger.release(snapshot.lease) }
                return .bypassed
            }

            let outputBuffer: CVPixelBuffer
            if let destinationPixelBuffer {
                outputBuffer = destinationPixelBuffer
            } else {
                var pooledOutputBuffer: CVPixelBuffer?
                let outputResult = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
                    kCFAllocatorDefault, snapshot.pool,
                    liveWorkingSetLimit == nil ? nil : poolAllocationLimit, &pooledOutputBuffer
                )
                if outputResult == kCVReturnWouldExceedAllocationThreshold {
                    stateLock.withLock {
                        slotLedger.release(snapshot.lease)
                        telemetryAccumulator.recordLateOrDroppedFrame()
                    }
                    return .busy
                }
                guard outputResult == kCVReturnSuccess, let pooledOutputBuffer else {
                    throw Anime4KMetalRuntimeError.outputBufferCreation(outputResult)
                }
                outputBuffer = pooledOutputBuffer
            }

            let inputTextureRef = try makeCVTexture(
                pixelBuffer: inputBuffer,
                width: CVPixelBufferGetWidth(inputBuffer),
                height: CVPixelBufferGetHeight(inputBuffer),
                error: Anime4KMetalRuntimeError.inputTextureCreation
            )
            let outputTextureRef = try makeCVTexture(
                pixelBuffer: outputBuffer,
                width: snapshot.configuration.outputWidth,
                height: snapshot.configuration.outputHeight,
                error: Anime4KMetalRuntimeError.outputTextureCreation
            )
            guard let nativeTexture = CVMetalTextureGetTexture(inputTextureRef),
                  let destinationTexture = CVMetalTextureGetTexture(outputTextureRef) else {
                throw Anime4KMetalRuntimeError.missingTexture("CVMetalTexture")
            }
            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw Anime4KMetalRuntimeError.commandBufferUnavailable
            }

            let final: MTLTexture
            if plan.final >= 0 {
                final = try encode(plan, workspace: workspace, native: nativeTexture, commandBuffer: commandBuffer)
            } else if sharedSurface {
                // A caller asking for opaque output still needs RGB copied and
                // alpha normalized. Never sample and write its IOSurface in
                // the same dispatch, even if it passed two CVBuffer wrappers.
                final = try stageOpaqueCopy(nativeTexture, workspace: workspace, commandBuffer: commandBuffer)
            } else {
                final = nativeTexture
            }
            try resize(final, into: destinationTexture, workspace: workspace, stage: -1,
                       opaque: opaqueOutput, commandBuffer: commandBuffer)

            Anime4KVideoColor.copyAppearance(from: inputBuffer, to: outputBuffer)
            let submittedAt = ProcessInfo.processInfo.systemUptime

            // The completion intentionally retains `self`, the source/output
            // CVPixelBuffers and their CVMetalTexture wrappers until GPU work
            // has completed. The runtime may be removed from the bridge while
            // this command is in flight; frame publication must still finish.
            commandBuffer.addCompletedHandler { [inputBuffer, outputBuffer, inputTextureRef, outputTextureRef] buffer in
                _ = inputBuffer
                _ = inputTextureRef
                _ = outputTextureRef

                let fallbackMilliseconds = max(
                    0,
                    (ProcessInfo.processInfo.systemUptime - submittedAt) * 1000
                )
                let gpuMilliseconds: Double? = {
                    let start = buffer.gpuStartTime
                    let end = buffer.gpuEndTime
                    guard start.isFinite,
                          end.isFinite,
                          end >= start,
                          end > 0 else {
                        return nil
                    }
                    return (end - start) * 1000
                }()

                self.stateLock.withLock {
                    let belongsToCurrentEpoch =
                        snapshot.lease.epoch == self.slotLedger.epoch
                    self.slotLedger.release(snapshot.lease)
                    if buffer.status == .completed {
                        self.telemetryAccumulator.recordCompletedFrame(
                            milliseconds: gpuMilliseconds ?? fallbackMilliseconds,
                            includeInTimingWindow: belongsToCurrentEpoch
                        )
                    } else {
                        self.telemetryAccumulator.recordLateOrDroppedFrame()
                    }
                    if belongsToCurrentEpoch && buffer.status == .error {
                        self._status = .failed(
                            buffer.error.map(String.init(describing:)) ??
                                "Metal command failed"
                        )
                    }
                }
                completion(buffer.status == .completed ? outputBuffer : inputBuffer)
            }
            commandBuffer.commit()
            return .submitted
        } catch {
            stateLock.withLock {
                let belongsToCurrentEpoch =
                    snapshot.lease.epoch == slotLedger.epoch
                slotLedger.release(snapshot.lease)
                telemetryAccumulator.recordLateOrDroppedFrame()
                if belongsToCurrentEpoch {
                    _status = .failed(String(describing: error))
                }
            }
            completion(inputBuffer)
            return .bypassed
        }
    }

    private static func sharesSurface(_ input: CVPixelBuffer, _ output: CVPixelBuffer) -> Bool {
        if input === output { return true }
        guard let source = CVPixelBufferGetIOSurface(input),
              let destination = CVPixelBufferGetIOSurface(output) else { return false }
        return IOSurfaceGetID(source.takeUnretainedValue()) == IOSurfaceGetID(destination.takeUnretainedValue())
    }

    /// The public API permits in-place opaque export, although normal preview
    /// uses a distinct pool buffer. Allocate this staging surface only if that
    /// edge case is requested for a graph which has no active-stage output.
    private func stageOpaqueCopy(
        _ input: MTLTexture, workspace: SlotWorkspace, commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        let target: MTLTexture
        if let texture = workspace.opaqueCopySource {
            target = texture
        } else {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: input.pixelFormat, width: input.width, height: input.height, mipmapped: false
            )
            desc.usage = .shaderRead
            desc.storageMode = .private
            guard let texture = device.makeTexture(descriptor: desc) else {
                throw Anime4KMetalRuntimeError.scratchTextureUnavailable(width: input.width, height: input.height)
            }
            target = texture
            workspace.opaqueCopySource = texture
        }
        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            throw Anime4KMetalRuntimeError.encoderUnavailable("opaque copy staging")
        }
        let origin = MTLOrigin(x: 0, y: 0, z: 0)
        blit.copy(from: input, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
                  sourceSize: MTLSize(width: input.width, height: input.height, depth: 1),
                  to: target, destinationSlice: 0, destinationLevel: 0, destinationOrigin: origin)
        blit.endEncoding()
        return target
    }

    private func encode(
        _ plan: FramePlan, workspace: SlotWorkspace, native: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        if workspace.textures.isEmpty {
            workspace.textures = try plan.scratch.map { spec in
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: spec.format, width: spec.width, height: spec.height, mipmapped: false
                )
                desc.usage = [.shaderRead, .shaderWrite]
                desc.storageMode = .private
                guard let texture = device.makeTexture(descriptor: desc) else {
                    throw Anime4KMetalRuntimeError.scratchTextureUnavailable(width: spec.width, height: spec.height)
                }
                return texture
            }
        }

        for (stage, step) in plan.passes.enumerated() {
            let output = workspace.textures[step.output]
            if step.compiled.geometryOnly, let first = step.inputs.first {
                let input = first == -1 ? native : workspace.textures[first]
                try resize(input, into: output, workspace: workspace, stage: stage,
                           opaque: false, commandBuffer: commandBuffer)
                continue
            }
            guard let pipeline = step.compiled.pipeline else {
                throw Anime4KMetalRuntimeError.pipelineFunction(step.compiled.shader.functionName)
            }
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw Anime4KMetalRuntimeError.encoderUnavailable(step.compiled.shader.functionName)
            }
            encoder.label = step.compiled.shader.name
            encoder.setComputePipelineState(pipeline)
            encoder.setSamplerState(linearSampler, index: 0)
            for (index, input) in step.inputs.enumerated() {
                encoder.setTexture(input == -1 ? native : workspace.textures[input], index: index)
            }
            encoder.setTexture(output, index: step.inputs.count)
            dispatch(encoder: encoder, pipeline: pipeline, texture: output)
            encoder.endEncoding()
        }
        return workspace.textures[plan.final]
    }

    /// mpv's hooks run in stage order, updating the hooked image only on an
    /// implicit SAVE or SAVE to that hook. All other SAVE names are auxiliaries
    /// available to later passes, including later stages. Resolve bindings
    /// *before* publishing a SAVE, even for an identically named input/output.
    private func makePlan(
        _ passes: [CompiledPass], nativeWidth: Int, nativeHeight: Int,
        outputWidth: Int, outputHeight: Int, fullFloat: Bool
    ) throws -> FramePlan {
        let nativeSize = (nativeWidth, nativeHeight)
        var sizes = ["MAIN": nativeSize, "NATIVE": nativeSize, "OUTPUT": (outputWidth, outputHeight)]
        var versions = ["MAIN": -1, "NATIVE": -1]
        var currentStage = "MAIN"
        var descriptors: [ScratchDescriptor] = []
        var lastRead: [Int] = []
        var bindings: [PassBinding] = []
        for (index, compiled) in passes.enumerated() {
            let shader = compiled.shader
            let stage = shader.hook ?? "MAIN"
            if stage != currentStage {
                // In the supported subset PREKERNEL starts with the fully
                // restored/upscaled MAIN, immediately before the final scale.
                versions[stage] = versions[currentStage]
                sizes[stage] = sizes[currentStage]
                currentStage = stage
            }
            guard let hookSize = sizes[stage] else {
                throw Anime4KMetalRuntimeError.missingTexture(stage)
            }
            sizes["HOOKED"] = hookSize
            if let when = shader.when, try !evaluateWhen(when, sizes: sizes) { continue }

            func dimension(_ expression: (String, Float)?, _ axis: Int) throws -> Int {
                guard let expression else { return axis == 0 ? hookSize.0 : hookSize.1 }
                guard let size = sizes[expression.0] else {
                    throw Anime4KMetalRuntimeError.missingTexture(expression.0)
                }
                let span = (Float(axis == 0 ? size.0 : size.1) * expression.1).rounded()
                guard span.isFinite, span >= 0, span < Float(Int32.max) else {
                    throw Anime4KMetalRuntimeError.invalidDimensions
                }
                return max(1, Int(span))
            }

            let step = bindings.count
            let inputs = try shader.inputTextureNames.map { bind -> Int in
                let name = bind == "HOOKED" ? stage : bind
                guard let source = versions[name] else {
                    throw Anime4KMetalRuntimeError.missingTexture(name)
                }
                if source >= 0 { lastRead[source] = step }
                return source
            }
            let width = try dimension(shader.width, 0)
            let height = try dimension(shader.height, 1)
            let name = shader.outputTextureName
            if stage == "PREKERNEL" && name == stage && (width != hookSize.0 || height != hookSize.1) {
                // mpv supplies no transform at this stage. Auxiliary SAVE
                // targets may resize, but replacing the stage may not.
                throw Anime4KMetalRuntimeError.invalidDimensions
            }
            // STATSMAX is scalar. Reference mode must not quantize between
            // layers: FP32 arithmetic over RGBA16F is not an FP32 oracle.
            let scalarStats = name == "STATSMAX" && shader.components == 1
            let spec = ScratchDescriptor(width: width, height: height,
                                         format: fullFloat ? (scalarStats ? .r32Float : .rgba32Float)
                                                           : (scalarStats ? .r16Float : .rgba16Float))
            descriptors.append(spec)
            lastRead.append(step)
            bindings.append(PassBinding(index: index, compiled: compiled, inputs: inputs, output: step))
            versions[name] = step
            sizes[name] = (width, height)
        }
        let final = versions[currentStage] ?? -1
        if final >= 0 { lastRead[final] = bindings.count }

        // Liveness-based ping-pong: no destination may reuse storage until
        // *after* the dispatch that last sampled it. Computed on geometry
        // changes, not for individual video frames. Standard Metal tracked
        // resources and serial encoders supply the inter-dispatch dependency.
        var scratch: [ScratchDescriptor] = []
        var busyThrough: [Int] = []
        var physical: [Int] = []
        for index in bindings.indices {
            let binding = bindings[index]
            let spec = descriptors[index]
            let slot: Int
            if let reusable = scratch.indices.first(where: { scratch[$0] == spec && busyThrough[$0] < index }) {
                slot = reusable
                busyThrough[slot] = lastRead[index]
            } else {
                slot = scratch.count
                scratch.append(spec)
                busyThrough.append(lastRead[index])
            }
            let inputs = binding.inputs.map { $0 < 0 ? $0 : physical[$0] }
            assert(!inputs.contains(slot))
            bindings[index] = PassBinding(index: binding.index, compiled: binding.compiled, inputs: inputs, output: slot)
            physical.append(slot)
        }
        return FramePlan(passes: bindings, final: final >= 0 ? physical[final] : -1, scratch: scratch, fullFloat: fullFloat)
    }

    private func resize(_ input: MTLTexture, into output: MTLTexture, workspace: SlotWorkspace,
                        stage: Int, opaque: Bool, commandBuffer: MTLCommandBuffer) throws {
        if input.width == output.width && input.height == output.height {
            // Different texture/format or opaque video/preview publication; exact texel read.
            try resizer.encodeAxis(nil, src: input, dst: output, opaque: opaque, cb: commandBuffer)
            return
        }
        let plan: VideoResizePlan
        if let cached = workspace.resizes[stage] { plan = cached }
        else {
            plan = try VideoResizePlan(device, input.width, input.height, output.width, output.height,
                                       fullFloat: workspace.plan?.fullFloat == true)
            workspace.resizes[stage] = plan
        }
        try resizer.encode(plan, src: input, dst: output, opaque: opaque, cb: commandBuffer)
    }

    private func dispatch(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        texture: MTLTexture
    ) {
        let width = pipeline.threadExecutionWidth
        let height = max(1, pipeline.maxTotalThreadsPerThreadgroup / width)
        let threads = MTLSize(width: width, height: height, depth: 1)
        let groups = MTLSize(
            width: (texture.width + width - 1) / width,
            height: (texture.height + height - 1) / height,
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
    }

    /// Conservative estimated texture bytes, not a physical RAM measurement.
    /// Input/output CV rings, the planner's actual ping-pong slots, and optional
    /// vertical-first intermediate. Native playback admits one Metal job.
    private static func admitLivePlan(_ plan: FramePlan, _ c: Anime4KMetalRuntimeConfiguration,
                                      limit: UInt64) throws {
        func pixels(_ w: Int, _ h: Int) throws -> UInt64 {
            guard (1...16384).contains(w), (1...16384).contains(h) else {
                throw Anime4KMetalRuntimeError.invalidDimensions
            }
            return UInt64(w) * UInt64(h)
        }
        let source = try pixels(c.sourceWidth, c.sourceHeight)
        let target = try pixels(c.outputWidth, c.outputHeight)
        var estimated = source * 12 // three mpv GL BGRA IOSurfaces
        if c.sourceWidth != c.outputWidth || c.sourceHeight != c.outputHeight {
            estimated += target * 12 // capped output pool, including Flutter's retained buffer
        }
        for desc in plan.scratch {
            let bytes: UInt64
            switch desc.format {
            case .r16Float: bytes = 2
            case .r32Float: bytes = 4
            case .rgba16Float: bytes = 8
            case .rgba32Float: bytes = 16
            default: throw Anime4KMetalRuntimeError.invalidDimensions
            }
            estimated += try pixels(desc.width, desc.height) * bytes
            guard estimated <= limit else { throw Anime4KMetalRuntimeError.workingSetLimit }
        }
        // A separate cached separable plan exists for each active pure
        // geometry pass and for the final presentation resize. Include
        // each vertical temporary and the amortized two-axis tap buffers.
        func reserveResize(_ w: Int, _ h: Int, _ dw: Int, _ dh: Int) throws {
            if w == dw && h == dh { return }
            estimated += UInt64(VideoResizePlan.scratchBytes(w, h, dw, dh, fullFloat: plan.fullFloat))
            if w != dw { estimated += UInt64(4 * (6 * max(w, dw) + 4 * dw)) }
            if h != dh { estimated += UInt64(4 * (6 * max(h, dh) + 4 * dh)) }
            if estimated > limit { throw Anime4KMetalRuntimeError.workingSetLimit }
        }
        func size(_ index: Int) -> (Int, Int) {
            index < 0 ? (c.sourceWidth, c.sourceHeight) :
                (plan.scratch[index].width, plan.scratch[index].height)
        }
        for step in plan.passes where step.compiled.geometryOnly {
            guard let input = step.inputs.first else { throw Anime4KMetalRuntimeError.invalidDimensions }
            let src = size(input), dst = size(step.output)
            try reserveResize(src.0, src.1, dst.0, dst.1)
        }
        let final = size(plan.final)
        try reserveResize(final.0, final.1, c.outputWidth, c.outputHeight)
        guard estimated <= limit - limit / 8 else {
            throw Anime4KMetalRuntimeError.workingSetLimit
        }
    }

    private func makeOutputPool(width: Int, height: Int) throws -> CVPixelBufferPool {
        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: maxInflightFrames,
        ]
        var pool: CVPixelBufferPool?
        let result = CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            pixelAttributes as CFDictionary,
            &pool
        )
        guard result == kCVReturnSuccess, let pool else {
            throw Anime4KMetalRuntimeError.outputPoolCreation(result)
        }
        return pool
    }

    private func makeCVTexture(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        error: (CVReturn) -> Anime4KMetalRuntimeError
    ) throws -> CVMetalTexture {
        var reference: CVMetalTexture?
        let result = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &reference
        )
        guard result == kCVReturnSuccess, let reference else {
            throw error(result)
        }
        return reference
    }

    private func evaluateWhen(
        _ expression: String,
        sizes: [String: (Int, Int)]
    ) throws -> Bool {
        let tokens = expression.split(whereSeparator: { $0.isWhitespace })
        var stack: [Double] = []

        for tokenValue in tokens {
            let token = String(tokenValue)
            if token == "WHEN" { continue }
            if let dot = token.lastIndex(of: ".") {
                let name = String(token[..<dot])
                let component = String(token[token.index(after: dot)...])
                if let size = sizes[name] {
                    if component == "w" { stack.append(Double(size.0)); continue }
                    if component == "h" { stack.append(Double(size.1)); continue }
                }
            }
            if ["+", "-", "*", "/", "<", ">"].contains(token) {
                guard stack.count >= 2 else {
                    throw Anime4KMetalRuntimeError.invalidWhen(expression)
                }
                let rhs = stack.removeLast()
                let lhs = stack.removeLast()
                switch token {
                case "+": stack.append(lhs + rhs)
                case "-": stack.append(lhs - rhs)
                case "*": stack.append(lhs * rhs)
                case "/": stack.append(lhs / rhs)
                case "<": stack.append(lhs < rhs ? 1 : 0)
                case ">": stack.append(lhs > rhs ? 1 : 0)
                default: break
                }
                continue
            }
            guard let value = Double(token) else {
                throw Anime4KMetalRuntimeError.invalidWhen(expression)
            }
            stack.append(value)
        }
        guard stack.count == 1 else {
            throw Anime4KMetalRuntimeError.invalidWhen(expression)
        }
        return stack[0] != 0
    }

    private func failAndThrow<T>(_ error: Anime4KMetalRuntimeError) throws -> T {
        stateLock.withLock {
            compiledPasses = []
            outputPool = nil
            activeConfiguration = nil
            workspaces = (0..<maxInflightFrames).map { _ in SlotWorkspace() }
            slotLedger.advanceEpoch()
            telemetryAccumulator.resetTimingWindow()
            _status = .failed(String(describing: error))
        }
        throw error
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

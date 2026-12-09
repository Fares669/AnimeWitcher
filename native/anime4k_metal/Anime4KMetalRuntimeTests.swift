import CoreVideo
import Foundation
import Metal

@main
struct Anime4KMetalRuntimeTests {
    static func main() throws {
        try testSlotLedgerAcrossReconfiguration()
        try testColorCarrierContract()

        guard let device = MTLCreateSystemDefaultDevice() else {
            preconditionFailure("Apple CI must expose a Metal device")
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "anime4k-runtime-tests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let shaderURL = root.appendingPathComponent("identity.glsl")
        try """
        //!DESC Anime4K-Runtime-Identity
        //!HOOK MAIN
        //!BIND MAIN
        vec4 hook() {
            return MAIN_tex(MAIN_pos);
        }
        """.write(to: shaderURL, atomically: true, encoding: .utf8)

        let runtime = try Anime4KMetalRuntime(
            device: device,
            maxInflightFrames: 2
        )
        precondition(runtime.status == .disabled)
        precondition(runtime.compileGeneration == 0)

        let first = Anime4KMetalRuntimeConfiguration(
            shaderPaths: [shaderURL.path],
            pipelineHash: "pipeline-a",
            sourceWidth: 8,
            sourceHeight: 8,
            outputWidth: 8,
            outputHeight: 8
        )
        precondition(
            first.precision == .mixedFP16,
            "mixed FP16 must be the production default after the numerical gate"
        )
        try runtime.configure(first)
        precondition(runtime.status == .ready)
        precondition(runtime.compileGeneration == 1)

        // An identical pipeline/dimension configuration must reuse compiled
        // Metal pipeline states instead of paying compilation cost per apply.
        try runtime.configure(first)
        precondition(runtime.compileGeneration == 1)

        let viewportResize = Anime4KMetalRuntimeConfiguration(
            shaderPaths: first.shaderPaths, pipelineHash: first.pipelineHash,
            sourceWidth: 8, sourceHeight: 8, outputWidth: 16, outputHeight: 16
        )
        try runtime.configure(viewportResize)
        precondition(runtime.compileGeneration == 1, "resize must not recompile CNNs")
        let resizeInput = try makePixelBuffer(width: 8, height: 8)
        let resized = try processAndWait(runtime: runtime, input: resizeInput)
        precondition(CVPixelBufferGetWidth(resized) == 16)
        precondition(runtime.process(pixelBuffer: resizeInput, expectedConfiguration: first) { _ in
            preconditionFailure("stale config submitted")
        } == .bypassed)

        let tinyBudget = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1,
                                                   liveWorkingSetLimit: 1024)
        do {
            try tinyBudget.configure(viewportResize)
            preconditionFailure("over-budget live plan admitted")
        } catch Anime4KMetalRuntimeError.workingSetLimit { }

        let changed = Anime4KMetalRuntimeConfiguration(
            shaderPaths: [shaderURL.path],
            pipelineHash: "pipeline-b",
            sourceWidth: 8,
            sourceHeight: 8,
            outputWidth: 16,
            outputHeight: 16
        )
        try runtime.configure(changed)
        precondition(runtime.status == .ready)
        precondition(runtime.compileGeneration == 2)

        // Invalid configuration must fail closed and publish a failed state;
        // callers can then keep/restore the mpv GLSL path.
        let missing = Anime4KMetalRuntimeConfiguration(
            shaderPaths: [root.appendingPathComponent("missing.glsl").path],
            pipelineHash: "missing",
            sourceWidth: 8,
            sourceHeight: 8,
            outputWidth: 8,
            outputHeight: 8
        )
        do {
            try runtime.configure(missing)
            preconditionFailure("missing shader should fail configuration")
        } catch {
            guard case .failed = runtime.status else {
                preconditionFailure("failed configuration must publish failed status")
            }
        }

        // Reconfigure after failure and prove a real CVPixelBuffer can enter the
        // asynchronous Metal path without a steady-state blocking wait.
        try runtime.configure(first)
        let input = try makePixelBuffer(width: 8, height: 8)
        let completed = DispatchSemaphore(value: 0)
        var output: CVPixelBuffer?
        let submission = runtime.process(pixelBuffer: input) { result in
            output = result
            completed.signal()
        }
        precondition(submission == .submitted)
        precondition(
            completed.wait(timeout: .now() + 5) == .success,
            "Metal command buffer should complete asynchronously"
        )
        precondition(output != nil)
        precondition(CVPixelBufferGetWidth(output!) == 8)
        precondition(CVPixelBufferGetHeight(output!) == 8)

        runtime.disable()
        precondition(runtime.status == .disabled)
        precondition(
            runtime.process(pixelBuffer: input) { _ in
                preconditionFailure("disabled runtime must not schedule GPU work")
            } == .bypassed
        )

        try testReferencePreservesSubHalfValues(device, root)
        try testPrecisionIsPartOfConfigurationAndNumericallyBounded(
            device: device,
            root: root
        )
        try testPixelCenterPhaseAndBilinearResidual(device: device, root: root)
        try testNoStageOutputOnSharedVideoSurface(device: device, root: root)
        try testLiveCompilesOnlyActivePasses(device: device, root: root)
        try testRapidReconfigurationAndPoolReuse(
            device: device,
            shaderPath: shaderURL.path
        )
        try testRuntimeLifetimeUntilGPUCompletion(
            device: device,
            shaderPath: shaderURL.path
        )

        print("Anime4KMetalRuntimeTests: PASS")
    }

    private static func testSlotLedgerAcrossReconfiguration() throws {
        var ledger = Anime4KMetalSlotLedger(capacity: 2)
        let first = ledger.reserve()
        let second = ledger.reserve()
        precondition(first != nil && second != nil)
        precondition(ledger.reserve() == nil, "in-flight capacity must be bounded")
        precondition(ledger.inflightCount == 2)
        precondition(ledger.availableCount == 0)

        // A new configuration must not make old GPU-owned slots available.
        ledger.advanceEpoch()
        precondition(ledger.reserve() == nil)
        precondition(ledger.inflightCount == 2)

        ledger.release(first!)
        precondition(ledger.inflightCount == 1)
        precondition(ledger.availableCount == 1)
        let newEpochLease = ledger.reserve()
        precondition(newEpochLease != nil)
        precondition(newEpochLease!.epoch == ledger.epoch)

        // A duplicate/stale completion cannot duplicate the same slot.
        ledger.release(first!)
        precondition(ledger.inflightCount == 2)
        precondition(ledger.availableCount == 0)

        ledger.release(second!)
        ledger.release(newEpochLease!)
        precondition(ledger.inflightCount == 0)
        precondition(ledger.availableCount == 2)
    }

    private static func testReferencePreservesSubHalfValues(_ device: MTLDevice, _ root: URL) throws {
        let path = root.appendingPathComponent("reference-storage.glsl")
        try """
        //!DESC Reference-storage-seed
        //!HOOK MAIN
        //!BIND MAIN
        //!SAVE fine
        vec4 hook() {
            return vec4(0.5001220703125);
        }
        //!DESC Reference-storage-read
        //!HOOK MAIN
        //!BIND fine
        vec4 hook() {
            return vec4((fine_tex(fine_pos).r - 0.5) * 1024.0);
        }
        """.write(to: path, atomically: true, encoding: .utf8)
        let runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1)
        let input = try makePixelBuffer(width: 8, height: 8)
        for precision in Anime4KMetalPrecisionPolicy.allCases {
            try runtime.configure(.init(shaderPaths: [path.path], pipelineHash: "storage",
                sourceWidth: 8, sourceHeight: 8, outputWidth: 8, outputHeight: 8, precision: precision))
            let output = try processAndWait(runtime: runtime, input: input)
            let first = pixelBytes(output)[0]
            precondition(first == (precision == .fp32 ? 32 : 0), "reference scratch silently rounded: \(first)")
        }
    }

    private static func testPrecisionIsPartOfConfigurationAndNumericallyBounded(
        device: MTLDevice,
        root: URL
    ) throws {
        let shaderURL = root.appendingPathComponent("precision.glsl")
        try """
        //!DESC Anime4K-Runtime-Precision
        //!HOOK MAIN
        //!BIND MAIN
        vec4 hook() {
            vec4 color = MAIN_tex(MAIN_pos);
            return color * vec4(0.731, 0.617, 0.853, 1.0)
                + vec4(0.017, 0.029, 0.011, 0.0);
        }
        """.write(to: shaderURL, atomically: true, encoding: .utf8)

        let runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1)
        let input = try makePixelBuffer(width: 16, height: 16)
        fillGradient(input)

        let fp32 = Anime4KMetalRuntimeConfiguration(
            shaderPaths: [shaderURL.path],
            pipelineHash: "precision",
            sourceWidth: 16,
            sourceHeight: 16,
            outputWidth: 16,
            outputHeight: 16,
            precision: .fp32
        )
        try runtime.configure(fp32)
        let fp32Output = try processAndWait(runtime: runtime, input: input)
        let fp32Bytes = pixelBytes(fp32Output)
        precondition(runtime.compileGeneration == 1)

        let mixed = Anime4KMetalRuntimeConfiguration(
            shaderPaths: [shaderURL.path],
            pipelineHash: "precision",
            sourceWidth: 16,
            sourceHeight: 16,
            outputWidth: 16,
            outputHeight: 16,
            precision: .mixedFP16
        )
        try runtime.configure(mixed)
        let mixedOutput = try processAndWait(runtime: runtime, input: input)
        let mixedBytes = pixelBytes(mixedOutput)
        precondition(
            runtime.compileGeneration == 2,
            "precision must participate in the compiled pipeline cache key"
        )
        precondition(fp32Bytes.count == mixedBytes.count)

        var maxDelta = 0
        for index in fp32Bytes.indices {
            maxDelta = max(
                maxDelta,
                abs(Int(fp32Bytes[index]) - Int(mixedBytes[index]))
            )
        }
        precondition(
            maxDelta <= 2,
            "mixed FP16 drift exceeded the 2/255 BGRA acceptance bound: \(maxDelta)"
        )
    }

    // At 2x, Anime4K's depth-to-space stage takes the lane from the
    // fractional source coordinate, then adds a linearly sampled MAIN.
    // Check the two operations independently, including both image borders.
    private static func testPixelCenterPhaseAndBilinearResidual(
        device: MTLDevice, root: URL
    ) throws {
        let url = root.appendingPathComponent("sampling.glsl")
        try """
        //!DESC Sampling-Phase-And-Residual
        //!HOOK MAIN
        //!BIND MAIN
        //!WIDTH MAIN.w 2 *
        //!HEIGHT MAIN.h 2 *
        vec4 hook() {
            vec2 phase = fract(MAIN_pos * MAIN_size);
            return vec4(phase.x, MAIN_tex(MAIN_pos).g, phase.y, 1.0);
        }
        """.write(to: url, atomically: true, encoding: .utf8)

        let runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1)
        for (w, h) in [(7, 5), (1, 5), (7, 1)] {
            let width = 2 * w, height = 2 * h
            let input = try makePixelBuffer(width: w, height: h)
            fillGradient(input)
            for precision in Anime4KMetalPrecisionPolicy.allCases {
                try runtime.configure(Anime4KMetalRuntimeConfiguration(
                    shaderPaths: [url.path], pipelineHash: "sampling",
                    sourceWidth: w, sourceHeight: h, outputWidth: width, outputHeight: height,
                    precision: precision
                ))
                let output = try processAndWait(runtime: runtime, input: input)
                precondition(CVPixelBufferGetWidth(output) == width && CVPixelBufferGetHeight(output) == height)
                let bytes = pixelBytes(output)
                for y in 0..<height {
                    for x in 0..<width {
                        // Green input is the affine ramp 5*x + 17*y. Clamp
                        // continuous texel coordinates before interpolation.
                        let sx = min(Double(w - 1), max(0, Double(x) / 2 - 0.25))
                        let sy = min(Double(h - 1), max(0, Double(y) / 2 - 0.25))
                        let green = Int((5 * sx + 17 * sy).rounded())
                        let offset = 4 * (y * width + x)
                        precondition(
                            abs(Int(bytes[offset]) - (y.isMultiple(of: 2) ? 64 : 191)) <= 1 &&
                            abs(Int(bytes[offset + 1]) - green) <= 1 &&
                            abs(Int(bytes[offset + 2]) - (x.isMultiple(of: 2) ? 64 : 191)) <= 1 &&
                            bytes[offset + 3] == 255,
                            "2x sampling mismatch at (\(x),\(y)), \(w)x\(h), \(precision)"
                        )
                    }
                }
            }
        }
    }

    private static func testNoStageOutputOnSharedVideoSurface(
        device: MTLDevice, root: URL
    ) throws {
        let runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 1)
        let input = try makePixelBuffer(width: 7, height: 5)
        fillGradient(input)
        let original = pixelBytes(input)
        for (index, directive) in ["//!WHEN OUTPUT.w MAIN.w >", "//!SAVE AUX"].enumerated() {
            let url = root.appendingPathComponent("no-stage-output-\(index).glsl")
            try """
            //!DESC No-Stage-Output
            //!HOOK MAIN
            //!BIND MAIN
            \(directive)
            vec4 hook() {
                return vec4(1.0, 0.0, 0.0, 1.0);
            }
            """.write(to: url, atomically: true, encoding: .utf8)
            try runtime.configure(Anime4KMetalRuntimeConfiguration(
                shaderPaths: [url.path], pipelineHash: "no-stage-output-\(index)",
                sourceWidth: 7, sourceHeight: 5, outputWidth: 7, outputHeight: 5
            ))
            let before = runtime.telemetry
            // media_kit passes the same IOSurface as input and output. A no-op
            // must return ownership immediately, not sample/write it in place.
            let submission = runtime.process(pixelBuffer: input, destinationPixelBuffer: input) { _ in
                preconditionFailure("bypassed frame is published directly by media_kit")
            }
            precondition(submission == .bypassed && runtime.status == .ready)
            precondition(pixelBytes(input) == original)
            precondition(runtime.telemetry.processedFrames == before.processedFrames)
            precondition(runtime.telemetry.lateOrDroppedFrames == before.lateOrDroppedFrames)

            // A *different* surface still needs original pixels copied into it.
            // Also proves the single in-flight lease was released by the bypass.
            let copied = try processAndWait(runtime: runtime, input: input)
            precondition(copied !== input && pixelBytes(copied) == original)
        }
    }

    private static func testLiveCompilesOnlyActivePasses(
        device: MTLDevice, root: URL
    ) throws {
        let path = root.appendingPathComponent("live-when.glsl")
        try """
        //!DESC Active-main
        //!HOOK MAIN
        //!BIND MAIN
        vec4 hook() {
            return MAIN_tex(MAIN_pos);
        }
        //!DESC Only-when-enlarging
        //!HOOK MAIN
        //!BIND MAIN
        //!WHEN OUTPUT.w MAIN.w / 1.2 > OUTPUT.h MAIN.h / 1.2 > *
        vec4 hook() {
            return vec4(0.0, 0.0, 1.0, 1.0);
        }
        """.write(to: path, atomically: true, encoding: .utf8)
        let runtime = try Anime4KMetalRuntime(
            device: device, maxInflightFrames: 1, liveWorkingSetLimit: 1024 * 1024
        )
        let width = 7, height = 5
        func configuration(_ multiplier: Int) -> Anime4KMetalRuntimeConfiguration {
            Anime4KMetalRuntimeConfiguration(shaderPaths: [path.path], pipelineHash: "live-when",
                sourceWidth: width, sourceHeight: height,
                outputWidth: width * multiplier, outputHeight: height * multiplier)
        }
        let input = try makePixelBuffer(width: width, height: height)
        fillGradient(input)
        let original = pixelBytes(input)
        try runtime.configure(configuration(1))
        precondition(runtime.materializedPipelineCount == 1, "cold native-size plan compiled an inactive shader")
        let identity = try processAndWait(runtime: runtime, input: input)
        precondition(pixelBytes(identity) == original)

        let unconfiguredGrid = try makePixelBuffer(width: width + 1, height: height)
        precondition(runtime.process(pixelBuffer: unconfiguredGrid) { _ in
            preconditionFailure("unexpected decoded grid must not submit or invoke completion")
        } == .bypassed)
        precondition(runtime.status == .ready && runtime.materializedPipelineCount == 1)

        try runtime.configure(configuration(2))
        precondition(runtime.materializedPipelineCount == 2, "resize did not compile the newly active shader")
        let enlarged = try processAndWait(runtime: runtime, input: input)
        precondition(CVPixelBufferGetWidth(enlarged) == 2 * width)
        precondition(Array(pixelBytes(enlarged).prefix(4)) == [255, 0, 0, 255])
        precondition(runtime.compileGeneration == 1, "a geometry update must keep the same cached program")
        try runtime.configure(configuration(1))
        precondition(runtime.materializedPipelineCount == 2, "do not recompile the same branches on each resize")
        let restored = try processAndWait(runtime: runtime, input: input)
        precondition(pixelBytes(restored) == original)
    }

    private static func testRapidReconfigurationAndPoolReuse(
        device: MTLDevice,
        shaderPath: String
    ) throws {
        let runtime = try Anime4KMetalRuntime(device: device, maxInflightFrames: 2)
        let dimensions = [
            (8, 8),
            (16, 12),
            (32, 18),
            (24, 24),
            (12, 20),
            (8, 8),
        ]
        var expectedGeneration = 0

        for cycle in 0..<18 {
            let dimension = dimensions[cycle % dimensions.count]
            let width = dimension.0
            let height = dimension.1
            let configuration = Anime4KMetalRuntimeConfiguration(
                shaderPaths: [shaderPath],
                pipelineHash: "stress-\(cycle)",
                sourceWidth: width,
                sourceHeight: height,
                outputWidth: width,
                outputHeight: height
            )

            try runtime.configure(configuration)
            expectedGeneration += 1
            precondition(
                runtime.compileGeneration == expectedGeneration,
                "rapid resize must install exactly one new configuration generation"
            )

            // Reapplying the exact same configuration must reuse the compiled
            // pipeline/output pool instead of rebuilding it again.
            try runtime.configure(configuration)
            precondition(
                runtime.compileGeneration == expectedGeneration,
                "identical resize/configuration must reuse compiled resources"
            )

            let input = try makePixelBuffer(width: width, height: height)
            let output = try processAndWait(runtime: runtime, input: input)
            precondition(CVPixelBufferGetWidth(output) == width)
            precondition(CVPixelBufferGetHeight(output) == height)
            precondition(runtime.status == .ready)
        }
    }

    private static func testRuntimeLifetimeUntilGPUCompletion(
        device: MTLDevice,
        shaderPath: String
    ) throws {
        var runtime: Anime4KMetalRuntime? = try Anime4KMetalRuntime(
            device: device,
            maxInflightFrames: 1
        )
        let configuration = Anime4KMetalRuntimeConfiguration(
            shaderPaths: [shaderPath],
            pipelineHash: "lifetime",
            sourceWidth: 2048,
            sourceHeight: 2048,
            outputWidth: 2048,
            outputHeight: 2048
        )
        try runtime!.configure(configuration)
        let input = try makePixelBuffer(width: 2048, height: 2048)
        let completed = DispatchSemaphore(value: 0)
        let submission = runtime!.process(pixelBuffer: input) { result in
            precondition(CVPixelBufferGetWidth(result) == 2048)
            completed.signal()
        }
        precondition(submission == .submitted)

        // The bridge may drop its last strong reference on disable/reconfigure.
        // The command-buffer completion must still keep the runtime and input /
        // output IOSurfaces alive long enough to deliver publication callback.
        runtime = nil
        precondition(
            completed.wait(timeout: .now() + 10) == .success,
            "in-flight Metal work must deliver completion after owner release"
        )
    }

    private static func processAndWait(
        runtime: Anime4KMetalRuntime,
        input: CVPixelBuffer
    ) throws -> CVPixelBuffer {
        let completed = DispatchSemaphore(value: 0)
        var output: CVPixelBuffer?
        let submission = runtime.process(pixelBuffer: input) { result in
            output = result
            completed.signal()
        }
        precondition(submission == .submitted)
        precondition(completed.wait(timeout: .now() + 5) == .success)
        guard let output else { throw RuntimeTestError.missingOutput }
        return output
    }

    private static func fillGradient(_ pixelBuffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let offset = x * 4
                row[offset] = UInt8((x * 13 + y * 7) % 256)
                row[offset + 1] = UInt8((x * 5 + y * 17) % 256)
                row[offset + 2] = UInt8((x * 19 + y * 3) % 256)
                row[offset + 3] = 255
            }
        }
    }

    private static func pixelBytes(_ pixelBuffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return [] }
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let stride = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let rowBytes = CVPixelBufferGetWidth(pixelBuffer) * 4
        // Padding is not written by the shader and is not part of its image.
        var result: [UInt8] = []
        result.reserveCapacity(height * rowBytes)
        for y in 0..<height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
            result.append(contentsOf: UnsafeBufferPointer(start: row, count: rowBytes))
        }
        return result
    }

    /// Unlike display acceptance, these checks need no Apple display profile:
    /// they verify the bytes' interpretation, ownership and per-frame admission.
    private static func testColorCarrierContract() throws {
        let input = try makePixelBuffer(width: 8, height: 8)
        let output = try makePixelBuffer(width: 16, height: 16)
        precondition(Anime4KVideoColor.accepts(input))
        for tr in [kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
                   kCVImageBufferTransferFunction_ITU_R_2100_HLG,
                   "unknown-transfer" as CFString] {
            CVBufferSetAttachment(input, kCVImageBufferTransferFunctionKey, tr, .shouldPropagate)
            precondition(!Anime4KVideoColor.accepts(input), "never run an SDR CNN on a tagged HDR/unknown image")
        }
        // The next source image would arrive with its own attachments. Reuse
        // this fixture only after clearing the previous propagation dictionary.
        CVBufferRemoveAttachment(input, kCVImageBufferTransferFunctionKey)
        CVBufferSetAttachment(input, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldNotPropagate)
        CVBufferSetAttachment(input, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(input, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        // Simulate recycling a destination after a gamma-profiled source.
        CVBufferSetAttachment(output, kCVImageBufferGammaLevelKey, NSNumber(value: 2.2), .shouldPropagate)
        CVBufferSetAttachment(output, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        precondition(Anime4KVideoColor.accepts(input))
        Anime4KVideoColor.copyAppearance(from: input, to: output)
        var mode = CVAttachmentMode.shouldPropagate
        let copied = CVBufferGetAttachment(output, kCVImageBufferTransferFunctionKey, &mode)
        precondition(copied != nil && CFEqual(copied!.takeUnretainedValue(), kCVImageBufferTransferFunction_ITU_R_709_2))
        precondition(mode == .shouldNotPropagate)
        precondition(CVBufferGetAttachment(output, kCVImageBufferGammaLevelKey, nil) == nil)
        precondition(CVBufferGetAttachment(output, kCVImageBufferYCbCrMatrixKey, nil) == nil)
        precondition(CVBufferGetAttachment(input, kCVImageBufferYCbCrMatrixKey, nil) != nil)
        // Untagged source after a tagged one: no stale metadata survives.
        CVBufferRemoveAllAttachments(input)
        Anime4KVideoColor.copyAppearance(from: input, to: output)
        for key in Anime4KVideoColor.outputKeys {
            precondition(CVBufferGetAttachment(output, key, nil) == nil)
        }
    }

    private static func makePixelBuffer(
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        let result = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes,
            &pixelBuffer
        )
        guard result == kCVReturnSuccess, let pixelBuffer else {
            throw RuntimeTestError.pixelBufferCreation(result)
        }
        return pixelBuffer
    }
}

enum RuntimeTestError: Error {
    case pixelBufferCreation(CVReturn)
    case missingOutput
}

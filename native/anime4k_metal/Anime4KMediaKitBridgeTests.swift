import CoreVideo
import Foundation
import Metal

@main
struct Anime4KMediaKitBridgeTests {
    static func main() throws {
        testPublicationLedgerBoundsEndToEndOwnershipPerPlayer()
        testFrameGenerationDeduplicatesPerPlayer()
        try testDecodedGridAndPhysicalOutputRemainIndependent()
        print("Anime4KMediaKitBridgeTests: PASS")
    }

    private static func testPublicationLedgerBoundsEndToEndOwnershipPerPlayer() {
        var ledger = Anime4KMetalPublicationLedger(capacity: 2)
        let firstPlayer: UInt = 101
        let secondPlayer: UInt = 202

        precondition(ledger.reserve(for: firstPlayer))
        precondition(ledger.reserve(for: firstPlayer))
        precondition(!ledger.reserve(for: firstPlayer))
        precondition(ledger.inflightCount(for: firstPlayer) == 2)
        precondition(ledger.reserve(for: secondPlayer))
        precondition(ledger.inflightCount(for: secondPlayer) == 1)
        ledger.release(for: firstPlayer)
        precondition(ledger.inflightCount(for: firstPlayer) == 1)
        precondition(ledger.reserve(for: firstPlayer))
        ledger.release(for: firstPlayer)
        ledger.release(for: firstPlayer)
        ledger.release(for: firstPlayer)
        precondition(ledger.inflightCount(for: firstPlayer) == 0)
        ledger.release(for: secondPlayer)
        precondition(ledger.inflightCount(for: secondPlayer) == 0)
    }

    private static func testFrameGenerationDeduplicatesPerPlayer() {
        var ledger = Anime4KFrameGenerationLedger()
        let firstPlayer: UInt = 101
        let secondPlayer: UInt = 202
        precondition(ledger.claim(frameGeneration: 1, for: firstPlayer))
        precondition(!ledger.claim(frameGeneration: 1, for: firstPlayer))
        precondition(ledger.claim(frameGeneration: 2, for: firstPlayer))
        precondition(ledger.claim(frameGeneration: 1, for: secondPlayer))
        precondition(!ledger.claim(frameGeneration: 1, for: secondPlayer))
        ledger.reset(for: firstPlayer)
        precondition(ledger.claim(frameGeneration: 1, for: firstPlayer))
    }

    private static func testDecodedGridAndPhysicalOutputRemainIndependent() throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            preconditionFailure("Apple CI must expose a Metal device")
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "anime4k-media-kit-dimensions-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let shaderURL = root.appendingPathComponent("identity.glsl")
        try """
        //!DESC Anime4K-Bridge-Identity
        //!HOOK MAIN
        //!BIND MAIN
        vec4 hook() {
            return MAIN_tex(MAIN_pos);
        }
        """.write(to: shaderURL, atomically: true, encoding: .utf8)

        let handle = OpaquePointer(bitPattern: UInt(0xA411))!
        let bridge = Anime4KMediaKitBridge.shared
        let owner = NSObject()
        let otherOwner = NSObject()
        var redrawRequests = 0
        bridge.registerRedrawObserver(handle: handle, owner: ObjectIdentifier(owner)) {
            // Access inside the callback also proves the bridge released its lock.
            _ = bridge.runtimeStatus(handle: handle)
            redrawRequests += 1
        }
        defer {
            bridge.unregisterRedrawObserver(handle: handle, owner: ObjectIdentifier(owner))
            bridge.disable(handle: handle)
        }

        func configuration(_ hash: String, sourceWidth: Int = 16, sourceHeight: Int = 9) -> Anime4KMetalRuntimeConfiguration {
            Anime4KMetalRuntimeConfiguration(
                shaderPaths: [shaderURL.path],
                pipelineHash: hash,
                sourceWidth: sourceWidth,
                sourceHeight: sourceHeight,
                outputWidth: 32,
                outputHeight: 18
            )
        }

        bridge.unregisterRedrawObserver(handle: handle, owner: ObjectIdentifier(otherOwner))
        try bridge.configure(handle: handle, configuration: configuration("bridge-dimensions"))
        precondition(redrawRequests == 1, "enable requests a redraw")
        try bridge.configure(handle: handle, configuration: configuration("bridge-dimensions"))
        precondition(redrawRequests == 1, "unchanged configuration does not request another draw")
        try bridge.configure(handle: handle, configuration: configuration("changed-mode"))
        precondition(redrawRequests == 2, "mode change requests a redraw")

        let frame = try makePixelBuffer(width: 16, height: 9)
        CVBufferSetAttachment(frame, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(frame, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(frame, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        // Old code silently retargeted the model to this wrong surface. No
        // GL fence or publication is allowed when source geometry disagrees.
        let mismatched = try makePixelBuffer(width: 32, height: 18)
        var wrongFence = false
        precondition(!bridge.process(handle: handle, pixelBuffer: mismatched,
            waitForProducer: { wrongFence = true },
            completion: { _ in preconditionFailure("stale grid published") }))
        precondition(!wrongFence)
        let completed = DispatchSemaphore(value: 0)
        var waited = false
        precondition(
            bridge.process(handle: handle, pixelBuffer: frame, waitForProducer: { waited = true }) { output in
                precondition(output !== frame)
                precondition(CVPixelBufferGetWidth(output) == 32)
                precondition(CVPixelBufferGetHeight(output) == 18)
                completed.signal()
            }
        )
        precondition(completed.wait(timeout: .now() + 5) == .success)

        precondition(waited)

        guard let active = bridge.activeConfiguration(handle: handle) else {
            preconditionFailure("configured bridge must expose active dimensions")
        }
        precondition(active.sourceWidth == 16)
        precondition(active.sourceHeight == 9)
        precondition(active.outputWidth == 32)
        precondition(active.outputHeight == 18)
        precondition(bridge.runtimeStatus(handle: handle) == .ready)
        precondition(redrawRequests == 2, "admission and publication do not request another draw")
        precondition(CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_32BGRA)
        precondition(
            (CVBufferCopyAttachment(frame, kCVImageBufferColorPrimariesKey, nil) as? String) ==
                (kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
        )
        precondition(
            (CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String) ==
                (kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        )
        precondition(
            (CVBufferCopyAttachment(frame, kCVImageBufferYCbCrMatrixKey, nil) as? String) ==
                (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)
        )
        // Source grid changes at constant viewport (e.g. ABR). A delayed
        // old frame cannot leak across the configuration; identity retains
        // the input rather than allocating another presentation surface.
        try bridge.configure(handle: handle, configuration: configuration("changed-mode", sourceWidth: 32, sourceHeight: 18))
        precondition(redrawRequests == 3)
        precondition(!bridge.process(handle: handle, pixelBuffer: frame,
            waitForProducer: { preconditionFailure("fenced a retired source") },
            completion: { _ in preconditionFailure("retired source published") }))
        let switched = DispatchSemaphore(value: 0)
        precondition(bridge.process(handle: handle, pixelBuffer: mismatched, waitForProducer: {}) { output in
            precondition(output === mismatched)
            switched.signal()
        })
        precondition(switched.wait(timeout: .now() + 5) == .success)
        bridge.disable(handle: handle)
        precondition(redrawRequests == 4, "disable requests the unfiltered redraw")
        bridge.disable(handle: handle)
        precondition(redrawRequests == 4, "repeated disable is a no-op")
        bridge.unregisterRedrawObserver(handle: handle, owner: ObjectIdentifier(owner))
        try bridge.configure(handle: handle, configuration: configuration("observer-removed"))
        precondition(redrawRequests == 4, "disposed output does not receive redraws")
    }

    private static func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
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
            throw Anime4KMediaKitBridgeTestError.pixelBufferCreation(result)
        }
        return pixelBuffer
    }
}

enum Anime4KMediaKitBridgeTestError: Error {
    case pixelBufferCreation(CVReturn)
}

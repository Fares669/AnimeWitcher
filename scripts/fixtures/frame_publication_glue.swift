import Foundation
#if canImport(CoreGraphics)
// Darwin exposes CGSize through Foundation, but its equality requires CoreGraphics.
import CoreGraphics
#endif

// Test-only substitutes for the platform schedulers and rendering APIs. The
// actual media_kit queue decisions, handoffs, protocol and wrappers follow.
private var events: [String] = []
private var nextFlags: UInt64 = 0
private var frameInfo = mpv_render_frame_info()
private var allowGeneration = true
private var completeGpu: (() -> Void)?

private final class FakeQueue {
    private var jobs: [() -> Void] = []
    private(set) var hasDelayed = false
    func enqueue(_ job: @escaping () -> Void) { jobs.append(job) }
    func async(_ job: @escaping () -> Void) { enqueue(job) }
    func sync(_ job: () -> Void) { job() }
    func asyncAfter(deadline: DispatchTime, execute job: @escaping () -> Void) {
        hasDelayed = true
        enqueue(job)
    }
    func drain() {
        hasDelayed = false
        while !jobs.isEmpty { jobs.removeFirst()() }
    }
}

private enum DispatchQueue { static let main = FakeQueue() }
public protocol FlutterTexture {
    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>?
}
public final class CVPixelBuffer {}

private struct Flag { let rawValue: UInt64 }
private let MPV_RENDER_UPDATE_FRAME = Flag(rawValue: 1)
private let MPV_RENDER_FRAME_INFO_PRESENT = Flag(rawValue: 1)
private let MPV_RENDER_FRAME_INFO_REDRAW = Flag(rawValue: 2)
private let MPV_RENDER_FRAME_INFO_REPEAT = Flag(rawValue: 4)
private let MPV_RENDER_PARAM_NEXT_FRAME_INFO = 1
private let MPV_RENDER_PARAM_SKIP_RENDERING = 2
private let MPV_RENDER_PARAM_OPENGL_FBO = 3
private let MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME = 4
private let MPV_RENDER_PARAM_INVALID = 0
private struct mpv_render_frame_info { var flags: UInt64 = 0; var target_time: Int64 = 0 }
private struct mpv_render_param { var type: Int = 0; var data: UnsafeMutableRawPointer? = nil }
private struct mpv_opengl_fbo { let fbo, w, h, internal_format: Int32 }
private func mpv_render_context_update(_ context: OpaquePointer?) -> UInt64 { nextFlags }
private func mpv_render_context_get_info(_ context: OpaquePointer?, _ param: mpv_render_param) -> Int32 {
    precondition(param.type == MPV_RENDER_PARAM_NEXT_FRAME_INFO)
    param.data!.assumingMemoryBound(to: mpv_render_frame_info.self).pointee = frameInfo
    return 0
}
private func mpv_get_time_us(_ handle: OpaquePointer) -> Int64 { 100 }
private func mpv_render_context_render(_ context: OpaquePointer?, _ params: inout [mpv_render_param]) {
    if let skip = params.first(where: { $0.type == MPV_RENDER_PARAM_SKIP_RENDERING }) {
        precondition(skip.data!.assumingMemoryBound(to: CInt.self).pointee == 1)
        precondition(!params.contains(where: { $0.type == MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME }))
        events.append("skip")
    } else if let block = params.first(where: { $0.type == MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME }) {
        precondition(block.data!.assumingMemoryBound(to: CInt.self).pointee == 0)
        events.append("render-ahead")
    } else { events.append("render-stock") }
}

private enum EAGLContext { static func setCurrent(_ context: Int?) {} }
private func CGLSetCurrentContext(_ context: Int?) {}
private enum OpenGLESHelpers { static func checkError(_ label: String) {} }
private enum OpenGLHelpers { static func checkError(_ label: String) {} }
private let GL_FRAMEBUFFER = 0
private typealias GLenum = UInt32
private func glBindFramebuffer(_ kind: GLenum, _ name: UInt32) {}
private func glFlush() {}
private func glFinish() { events.append("fence") }

private final class Anime4KFrameDedupRegistry {
    static let shared = Anime4KFrameDedupRegistry()
    func claim(frameGeneration: UInt64, for handle: UInt) -> Bool { allowGeneration }
    func recordSkippedDuplicate(for handle: UInt) { events.append("repeat") }
}
private final class Anime4KMediaKitBridge {
    enum Status { case ready, unavailable }
    static let shared = Anime4KMediaKitBridge()
    var status = Status.unavailable
    var admit = true
    var sameOutput = false
    func runtimeStatus(handle: OpaquePointer) -> Status { status }
    func process(handle: OpaquePointer, pixelBuffer: CVPixelBuffer, waitForProducer: () -> Void,
                 completion: @escaping (CVPixelBuffer) -> Void) -> Bool {
        guard status == .ready, admit else { return false }
        waitForProducer()
        events.append("classic")
        completeGpu = { completion(self.sameOutput ? pixelBuffer : CVPixelBuffer()) }
        return true
    }
}
// INSERT_RING
// INSERT_PROTOCOL
// INSERT_SAFE

private struct TextureSlot {
    let frameBuffer: UInt32
    let pixelBuffer = CVPixelBuffer()
}
private final class TextureHW: NSObject, ResizableTextureProtocol {
    private let handle = OpaquePointer(bitPattern: 7)!
    private let context: Int? = 0
    private let renderContext: OpaquePointer? = nil
    let textureContexts = SwappableObjectManager(objects: (1...3).map { TextureSlot(frameBuffer: $0) })
    func resize(_ size: CGSize) { fatalError("fixture must keep constant geometry") }
    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? { nil }
// INSERT_RENDER
}

private final class Registry {
    func textureFrameAvailable(_ id: Int64) { events.append("notify") }
}
private final class VideoOutput {
    private let handle = OpaquePointer(bitPattern: 7)!
    private var disposed = false
    private var currentSize = CGSize(width: 8, height: 8)
    private let texture: ResizableTextureProtocol
    private let registry = Registry()
    private let textureId: Int64 = 2
    let worker = FakeQueue()
    private(set) var anime4kRenderInFlight = false
    private var anime4kRenderPending = false
    private var anime4kForcedRedrawPending = false
    init(_ child: TextureHW) { texture = SafeResizableTexture(child) }
    func request(force: Bool = false) { _updateCallback(forceAnime4kRedraw: force) }
    private func videoSize(preferVideoGrid: Bool) -> CGSize { currentSize }
    private func textureUpdateCallback(_ id: Int64, _ size: CGSize) { fatalError("unexpected resize") }
// INSERT_UPDATE
}

@main private enum VerifyFramePublication {
    static func finishGpu() {
        let completion = completeGpu!
        completeGpu = nil
        completion()
    }
    static func main() {
        let bridge = Anime4KMediaKitBridge.shared
        let texture = TextureHW()
        let output = VideoOutput(texture)
        bridge.status = .ready
        nextFlags = 0
        output.request()
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(!output.anime4kRenderInFlight && events.isEmpty)

        nextFlags = MPV_RENDER_UPDATE_FRAME.rawValue
        frameInfo.flags = MPV_RENDER_FRAME_INFO_PRESENT.rawValue | MPV_RENDER_FRAME_INFO_REPEAT.rawValue
        output.request()
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(!output.anime4kRenderInFlight && events == ["skip", "repeat"])

        events = []
        nextFlags = 0
        frameInfo.target_time = 120
        output.request(force: true)
        precondition(output.anime4kRenderInFlight && events == ["render-ahead", "fence", "classic"])
        finishGpu()
        precondition(!DispatchQueue.main.hasDelayed)
        precondition(texture.textureContexts.published?.output != nil)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(!output.anime4kRenderInFlight && events.last == "notify")
        events = []

        nextFlags = MPV_RENDER_UPDATE_FRAME.rawValue
        frameInfo.flags = MPV_RENDER_FRAME_INFO_PRESENT.rawValue
        allowGeneration = false
        output.request()
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(!output.anime4kRenderInFlight && events == ["skip"])
        events = []
        allowGeneration = true
        // A genuine new frame must not notify before mpv's target clock.
        output.request()
        finishGpu()
        output.worker.drain()
        precondition(DispatchQueue.main.hasDelayed && output.anime4kRenderInFlight && !events.contains("notify"))
        // Turning Off while a Metal publication is waiting must replay a
        // forced redraw after it releases the worker; a later ordinary update
        // may not erase the pending redraw's forced flag.
        bridge.status = .unavailable
        nextFlags = 0
        output.request(force: true)
        output.request()
        DispatchQueue.main.drain()
        output.worker.drain()
        DispatchQueue.main.drain()
        output.worker.drain()
        precondition(!output.anime4kRenderInFlight)
        precondition(events == ["render-ahead", "fence", "classic", "notify", "render-stock", "notify"])

        events = []
        bridge.status = .ready
        bridge.admit = false
        output.request(force: true)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(events == ["render-ahead", "notify"])
        precondition(texture.textureContexts.published?.output == nil)

        events = []
        bridge.admit = true
        bridge.sameOutput = true
        output.request(force: true)
        finishGpu()
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(events == ["render-ahead", "fence", "classic", "notify"])
        precondition(texture.textureContexts.published?.output == nil)

        let empty = TextureHW()
        empty.textureContexts.reinit(objects: [], skipCheckArgs: true)
        let noBuffer = VideoOutput(empty)
        events = []
        noBuffer.request(force: true)
        noBuffer.worker.drain()
        DispatchQueue.main.drain()
        precondition(events.isEmpty && !noBuffer.anime4kRenderInFlight)
        print("PASS generated Swift: Anime4K no-op, duplicate, redraw, timing, same-grid/raw fallback and paired ring publication")
    }
}

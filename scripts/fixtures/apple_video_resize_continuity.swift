import Foundation

// Deterministic witness for the generated Swift, not a Metal/CoreVideo test.
public final class CVPixelBuffer {
    let identity: Int
    init(_ identity: Int) { self.identity = identity }
}

public protocol FlutterTexture {
    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>?
}

public protocol ResizableTextureProtocol: FlutterTexture {
    func resize(_ size: CGSize)
    func render(_ size: CGSize)
    func render(_ size: CGSize, completion: @escaping () -> Void)
    func render(_ size: CGSize, forceRedraw: Bool, completion: @escaping (Bool) -> Void)
}

// INSERT_SAFE

private var events: [String] = []
private var paused = true
private let MPV_FORMAT_FLAG = 1

private func mpv_get_property(
    _ handle: OpaquePointer, _ name: String, _ format: Int,
    _ flag: UnsafeMutablePointer<CInt>
) -> Int {
    precondition(name == "pause")
    flag.pointee = paused ? 1 : 0
    return 0
}

private final class FakeQueue {
    private var work: [() -> Void] = []
    func enqueue(_ block: @escaping () -> Void) { work.append(block) }
    func async(_ block: @escaping () -> Void) { enqueue(block) }
    func sync(_ block: () -> Void) { block() }
    func drain() {
        while !work.isEmpty { work.removeFirst()() }
    }
}

private enum DispatchQueue { static let main = FakeQueue() }

private final class Anime4KMediaKitBridge {
    enum Status { case ready, unavailable }
    static let shared = Anime4KMediaKitBridge()
    func runtimeStatus(handle: OpaquePointer) -> Status { .unavailable }
}

private final class Registry {
    func textureFrameAvailable(_ id: Int64) { events.append("frame") }
}

private final class FakeNativeTexture: ResizableTextureProtocol {
    var frame: CVPixelBuffer? = CVPixelBuffer(1)
    var pending: ((Bool) -> Void)?
    var forces: [Bool] = []
    func resize(_ size: CGSize) { frame = nil } // The real plugin resets the ring.
    func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
        frame.map { Unmanaged.passRetained($0) }
    }
    func render(_ size: CGSize) { events.append("ordinary-render") }
    func render(_ size: CGSize, completion: @escaping () -> Void) {
        render(size)
        completion()
    }
    func render(_ size: CGSize, forceRedraw: Bool, completion: @escaping (Bool) -> Void) {
        precondition(pending == nil)
        forces.append(forceRedraw)
        pending = completion
    }
    func finish(identity: Int?, reportedSuccess: Bool) {
        let reply = pending!
        pending = nil
        frame = identity.map(CVPixelBuffer.init)
        reply(reportedSuccess)
    }
}

private final class VideoOutput {
    private let handle = OpaquePointer(bitPattern: 7)!
    private let texture: ResizableTextureProtocol
    private let registry = Registry()
    private var textureId: Int64 = 2
    private var disposed = false
    private var width: Int64? = 640
    private var height: Int64? = 360
    private var hasPresentationSize = false
    private var currentSize = CGSize(width: 640, height: 360)
    private var publishedSize = CGSize(width: 640, height: 360)
    private var anime4kRenderInFlight = false
    private var anime4kRenderPending = false
    private var anime4kForcedRedrawPending = false
    let worker = FakeQueue()

    init(_ child: FakeNativeTexture) { texture = SafeResizableTexture(child) }
    func sample() -> Int? { texture.copyPixelBuffer()?.takeRetainedValue().identity }
    func request() { _updateCallback() }
    func retire() {
        textureId = -1
        disposed = true
    }

    private func textureUpdateCallback(_ id: Int64, _ size: CGSize) {
        events.append("\(Int(size.width))x\(Int(size.height))")
    }

    private func videoSize(preferVideoGrid: Bool) -> CGSize {
        CGSize(width: Double(width!), height: Double(height!))
    }

    // INSERT_SET_SIZE
    // INSERT_UPDATE
}

@main private enum VerifyAppleResize {
    static func main() {
        let native = FakeNativeTexture()
        let output = VideoOutput(native)
        weak var initialFrame = native.frame
        precondition(output.sample() == 1)

        // Expanding a paused player: the resize runs immediately, but its
        // old frame stays readable and geometry is not announced early.
        output.setSize(width: 1280, height: 720, presentation: true)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(native.frame == nil && output.sample() == 1)
        precondition(native.forces == [true] && events.isEmpty)

        // An optimistic SW completion without a real buffer is not a frame.
        native.finish(identity: nil, reportedSuccess: true)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(initialFrame != nil && output.sample() == 1 && events.isEmpty)

        output.request()
        precondition(output.sample() == 1)
        native.finish(identity: 2, reportedSuccess: true)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(initialFrame == nil && output.sample() == 2)
        precondition(events == ["1280x720", "frame"])

        // Shrinking while playing: one replacement begins on the next
        // normal update. A rapid third resize must wait for that render.
        paused = false
        events = []
        output.setSize(width: 640, height: 360, presentation: true)
        output.worker.drain()
        precondition(native.pending == nil)
        output.request()
        precondition(output.sample() == 2)
        output.setSize(width: 960, height: 540, presentation: true)
        output.worker.drain()
        output.request()
        precondition(output.sample() == 2 && events.isEmpty)
        native.finish(identity: 3, reportedSuccess: true)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(output.sample() == 3 && events == ["640x360", "frame"])
        native.finish(identity: 4, reportedSuccess: true)
        output.worker.drain()
        DispatchQueue.main.drain()
        precondition(output.sample() == 4 && Array(events.suffix(2)) == ["960x540", "frame"])
        // The last GPU completion can arrive while a route is being retired.
        events = []
        output.setSize(width: 1280, height: 720, presentation: true)
        output.worker.drain()
        output.request()
        native.finish(identity: 5, reportedSuccess: true)
        output.retire()
        DispatchQueue.main.drain()
        output.worker.drain()
        precondition(events.isEmpty)
        print("PASS generated Swift: live buffer retained until successful resize and route retirement")
    }
}

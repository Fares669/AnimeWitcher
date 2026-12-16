# frozen_string_literal: true

# Execute the actual patched sizing method + ring (not a Dart/Python replica)
# without an mpv or GPU device. Only the live video parameter provider is stubbed.
def verify_generated_source_grid(swiftc:, video:, ring:, work:)
  # videoSize is the last method of the locked VideoOutput type. Anchor both
  # braces; don't silently test a made-up replacement after a plugin update.
  geometry = video[/^ *private func videoSize\(preferVideoGrid: Bool\) -> CGSize \{.*?^  \}$/m]
  resize = video[/^  public func setSize\(width: Int64\?, height: Int64\?, presentation: Bool = false\) \{.*?^  \}$/m]
  raise 'missing generated VideoOutput geometry or explicit presentation sizing' unless geometry && resize
  compatibility = <<~'SWIFT'
    import Foundation
    #if canImport(CoreVideo)
    import CoreVideo
    private func testOutput() -> CVPixelBuffer {
      var result: CVPixelBuffer?
      precondition(CVPixelBufferCreate(nil, 8, 8, kCVPixelFormatType_32BGRA, nil, &result) == kCVReturnSuccess)
      return result!
    }
    #else
    public final class CVPixelBuffer {}
    private func testOutput() -> CVPixelBuffer { CVPixelBuffer() }
    #endif

    private enum MPVHelpers {
      static var video: (dw: Int64, dh: Int64, rotate: Int) = (1280, 720, 0)
      static var reads = 0
      static func getVideoOutParams(_ handle: Int) -> (dw: Int64, dh: Int64, rotate: Int) {
        reads += 1
        return video
      }
    }
    private final class TestWorker {
      private var queue: [() -> Void] = []
      func enqueue(_ block: @escaping () -> Void) { queue.append(block) }
      func drain() {
        let pending = queue
        queue.removeAll()
        pending.forEach { $0() }
      }
    }
    private final class OutputSizing {
      var width: Int64?
      var height: Int64?
      var hasPresentationSize = false
      let worker = TestWorker()
      let handle = 7
      func size(metal: Bool) -> CGSize { videoSize(preferVideoGrid: metal) }
    }
  SWIFT
  checks = <<~'SWIFT'
    @main private enum VerifySourceGrid {
      static func main() {
        let surface = OutputSizing()
        // Cold start: stock MediaKit's source size still works before the app
        // has a target. After the app claims a matching target, a late source
        // resize must not change the FBO (A→B and arbitrary enqueue ordering).
        surface.setSize(width: 1920, height: 1080)
        surface.worker.drain()
        precondition(surface.size(metal: false) == CGSize(width: 1920, height: 1080))
        surface.setSize(width: 1920, height: 1080, presentation: true)
        surface.setSize(width: 854, height: 480)
        surface.worker.drain()
        precondition(surface.size(metal: false) == CGSize(width: 1920, height: 1080) && MPVHelpers.reads == 0)
        // The FBO must stay at the decoded grid even when the owner requested
        // a different physical output. ABR uses new dimensions; no stale cache.
        precondition(surface.size(metal: true) == CGSize(width: 1280, height: 720) && MPVHelpers.reads == 1)
        MPVHelpers.video = (1920, 1080, 0)
        precondition(surface.size(metal: true) == CGSize(width: 1920, height: 1080) && MPVHelpers.reads == 2)
        MPVHelpers.video = (3840, 2160, 0)
        precondition(surface.size(metal: true) == CGSize(width: 3840, height: 2160) && MPVHelpers.reads == 3)
        MPVHelpers.video = (0, 0, 0)
        precondition(surface.size(metal: true) == .zero)
        precondition(surface.size(metal: false) == CGSize(width: 1920, height: 1080))
        // An intentional physical viewport resize remains authoritative even
        // with source changes queued on either side. An invalid target is ignored.
        surface.setSize(width: 1280, height: 720)
        surface.setSize(width: 1179, height: 663, presentation: true)
        surface.setSize(width: 640, height: 360)
        surface.setSize(width: 0, height: 0, presentation: true)
        surface.worker.drain()
        precondition(surface.size(metal: false) == CGSize(width: 1179, height: 663))
        MPVHelpers.video = (1280, 720, 90)
        precondition(surface.size(metal: true) == CGSize(width: 720, height: 1280))
        precondition(surface.size(metal: false) == CGSize(width: 1179, height: 663))
        let ring = SwappableObjectManager(objects: [1, 2, 3])
        let first = testOutput(), second = testOutput()
        precondition(ring.published == nil)
        let a = ring.nextAvailable()!
        ring.pushAsReady(a, output: first)
        let retained = ring.published!
        precondition(retained.source == a && retained.output === first)
        let b = ring.nextAvailable()!
        ring.pushAsReady(b, output: second)
        precondition(ring.published!.source == b && ring.published!.output === second)
        precondition(retained.source == a && retained.output === first)
        let raw = ring.nextAvailable()!
        ring.pushAsReady(raw)
        precondition(ring.published!.source == raw && ring.published!.output == nil)
        ring.reinit(objects: [4, 5, 6])
        precondition(ring.published == nil)
        print("PASS generated Swift: fixed Off target, native source grid, ABR and paired publication")
      }
    }
  SWIFT
  src = File.join(work, 'SourceGridWitness.swift')
  bin = File.join(work, 'source-grid-witness')
  actual = ring.sub("import CoreVideo\n", '') # native import supplied conditionally above
  File.write(src, compatibility + "\nprivate extension OutputSizing {\n" + geometry + "\n" + resize.sub("public func", "func") + "\n}\n" + actual + "\n" + checks)
  abort 'could not compile generated geometry/publication witness' unless system(swiftc, '-parse-as-library', src, '-o', bin)
  abort 'generated geometry/publication witness failed' unless system(bin)
end

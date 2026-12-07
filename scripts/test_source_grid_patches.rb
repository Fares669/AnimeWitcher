# frozen_string_literal: true

# Execute the actual patched sizing method + ring (not a Dart/Python replica)
# without an mpv or GPU device. Only the live video parameter provider is stubbed.
def verify_generated_source_grid(swiftc:, video:, ring:, work:)
  # videoSize is the last method of the locked VideoOutput type. Anchor both
  # braces; don't silently test a made-up replacement after a plugin update.
  geometry = video[/^ *private func videoSize\(preferVideoGrid: Bool\) -> CGSize \{.*?^  \}$/m]
  raise 'missing generated VideoOutput geometry' unless geometry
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
      static var video = (dw: 1280, dh: 720, rotate: 0)
      static var reads = 0
      static func getVideoOutParams(_ handle: Int) -> (dw: Int, dh: Int, rotate: Int) {
        reads += 1
        return video
      }
    }
    private final class OutputSizing {
      var width: Int? = 1920
      var height: Int? = 1080
      let handle = 7
      func size(metal: Bool) -> CGSize { videoSize(preferVideoGrid: metal) }
    }
  SWIFT
  checks = <<~'SWIFT'
    @main private enum VerifySourceGrid {
      static func main() {
        let surface = OutputSizing()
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
  File.write(src, compatibility + "\nprivate extension OutputSizing {\n" + geometry + "\n}\n" + actual + "\n" + checks)
  abort 'could not compile generated geometry/publication witness' unless system(swiftc, '-parse-as-library', src, '-o', bin)
  abort 'generated geometry/publication witness failed' unless system(bin)
end

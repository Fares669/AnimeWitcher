# frozen_string_literal: true

require_relative 'anime4k_paused_redraw_patch'
require_relative 'anime4k_frame_publication_patch'

# Apply after paused redraw, to the locked media_kit_video 2.0.1 package.
# mpv renders one decoded-size BGRA IOSurface. Metal publishes an independent
# fitted output only when needed. The GL producer and GPU consumer are ordered.
def patch_anime4k_source_grid(plugin_root:, platform:)
  directory = anime4k_media_kit_plugin_dir(plugin_root: plugin_root, platform: platform)
  files = %w[TextureHW.swift common/VideoOutput.swift common/SwappableObjectManager.swift]
  texture, video, ring = files.map { |f| File.read(File.join(directory, f)) }
  unless [texture, video].all? { |s| s.include?(ANIME4K_PAUSED_REDRAW_MARKER) }
    raise 'source-grid patch must follow the Anime4K paused-redraw patch'
  end
  if [texture, video].any? { |s| s.include?('AnimeWitcherCuNNyMetalV') } ||
     !Dir.glob(File.join(directory, 'anime4k', 'CuNNy*.swift')).empty?
    raise 'media_kit_video contains legacy Hybrid source; refresh the locked media_kit_video 2.0.1 pub cache before rebuilding'
  end
  marker = 'AnimeWitcherSourceGridV1'
  count = [texture, video, ring].count { |s| s.include?(marker) }
  return anime4k_install_frame_publication(directory) if count == 3
  raise 'partial source-grid patch; restore locked media_kit_video' unless count.zero?

  # Do not let a fixed-size display override change the neural input lattice.
  # Use mpv's live *video* dimensions rather than stale configuration when the
  # decoder changes format. Dart admits only square, unrotated decoded grids.
  # In normal playback videoSize retains the stock fast path.
  # Reuse the readiness check VideoOutput already needs. No additional
  # lock or video-out-params query in steady-state Off playback.
  video = anime4k_replace_source_once(video, '    let size = videoSize', <<~'SWIFT'.gsub(/^/, '    ').chomp)
    let classicReady = Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready
    let size = videoSize(preferVideoGrid: classicReady)
  SWIFT
  video = anime4k_replace_source_once(video, 'if forceAnime4kRedraw || Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {',
    'if forceAnime4kRedraw || classicReady {')
  video = anime4k_replace_source_once(video, 'private var videoSize: CGSize {', 'private func videoSize(preferVideoGrid: Bool) -> CGSize {')
  video = anime4k_replace_source_once(video, '        // fixed size', <<~'SWIFT'.gsub(/^/, '        ').rstrip)
    // AnimeWitcherSourceGridV1
    if preferVideoGrid {
      let params = MPVHelpers.getVideoOutParams(handle)
      let swap = params.rotate == 90 || params.rotate == 270
      return CGSize(width: Double(swap ? params.dh : params.dw),
                    height: Double(swap ? params.dw : params.dh))
    }
    // fixed size
  SWIFT

  # Return source and output under the ring's *existing* lock. A global latest
  # output can otherwise mismatch the source when Flutter retains an older
  # publication during a resize/reconfigure. Only one resized output is retained.
  ring = "import CoreVideo\n\n// #{marker}\n" + ring
  ring = anime4k_replace_source_once(ring, '  private var _current: T?', <<~'SWIFT'.gsub(/^/, '  ').rstrip)
    private var _current: T?
    private var currentMetalOutput: CVPixelBuffer?
    public var published: (source: T, output: CVPixelBuffer?)? {
      lock.lock()
      defer { lock.unlock() }
      guard let source = _current else { return nil }
      return (source, currentMetalOutput)
    }
  SWIFT
  ring = anime4k_replace_source_once(ring, '    _current = nil', "    _current = nil\n    currentMetalOutput = nil")
  ring = anime4k_replace_source_once(ring, 'public func pushAsReady(_ object: T)', 'public func pushAsReady(_ object: T, output: CVPixelBuffer? = nil)')
  ring = anime4k_replace_source_once(ring, '    ready.append(object)', "    currentMetalOutput = output\n    ready.append(object)")

  texture = anime4k_replace_source_once(texture, <<~'SWIFT'.gsub(/^(?=\S| )/, '    ').chomp, <<~'SWIFT'.gsub(/^/, '    ').chomp)
    let textureContext = textureContexts.current
    if textureContext == nil {
      return nil
    }

    return Unmanaged.passRetained(textureContext!.pixelBuffer)
  SWIFT
    // AnimeWitcherSourceGridV1
    guard let frame = textureContexts.published else { return nil }
    return Unmanaged.passRetained(frame.output ?? frame.source.pixelBuffer)
  SWIFT
  texture = anime4k_replace_source_once(texture, '      completion: { [weak self] in', <<~'SWIFT'.gsub(/^/, '      ').chomp)
    waitForProducer: { glFinish() },
    completion: { [weak self] output in
  SWIFT
  texture = anime4k_replace_source_once(texture, '          strongSelf.textureContexts.pushAsReady(textureContext!)', <<~'SWIFT'.gsub(/^/, '          ').chomp)
    let enhanced = output === textureContext!.pixelBuffer ? nil : output
    strongSelf.textureContexts.pushAsReady(textureContext!, output: enhanced)
  SWIFT
  [texture, video, ring].zip(files).each { |src, f| File.write(File.join(directory, f), src) }
  anime4k_install_frame_publication(directory)
end

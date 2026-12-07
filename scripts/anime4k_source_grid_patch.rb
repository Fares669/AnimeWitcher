# frozen_string_literal: true

# Apply last, including over a previously patched media_kit_video 2.0.1.
# mpv renders one decoded-size BGRA IOSurface. Metal publishes an independent
# fitted output only when needed. The GL producer and GPU consumer are ordered.
def anime4k_install_source_grid(directory)
  files = %w[TextureHW.swift common/VideoOutput.swift common/SwappableObjectManager.swift]
  texture, video, ring = files.map { |f| File.read(File.join(directory, f)) }
  marker = 'AnimeWitcherSourceGridV1'
  count = [texture, video, ring].count { |s| s.include?(marker) }
  return if count == 3
  raise 'partial source-grid patch; restore locked media_kit_video' unless count.zero?

  # Do not let a fixed-size display override change the neural input lattice.
  # Use mpv's live *video* dimensions rather than stale configuration when the
  # decoder changes format. Dart admits only square, unrotated decoded grids.
  # In normal playback videoSize retains the stock fast path.
  # Reuse the two readiness checks VideoOutput already needs. No additional
  # lock or video-out-params query in steady-state Off playback.
  video = cunny_replace(video, '    let cunnyReady = CuNNyMetalRegistry.shared.surface(UInt(bitPattern: handle))?.active != nil', '')
  video = cunny_replace(video, '    let size = videoSize', <<~'SWIFT'.gsub(/^/, '    ').chomp)
    let cunnyReady = CuNNyMetalRegistry.shared.surface(UInt(bitPattern: handle))?.active != nil
    let classicReady = Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready
    let size = videoSize(preferVideoGrid: classicReady || cunnyReady)
  SWIFT
  video = cunny_replace(video, 'if forceAnime4kRedraw || cunnyReady || Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {',
    'if forceAnime4kRedraw || cunnyReady || classicReady {')
  video = cunny_replace(video, 'private var videoSize: CGSize {', 'private func videoSize(preferVideoGrid: Bool) -> CGSize {')
  video = cunny_replace(video, '        // fixed size', <<~'SWIFT'.gsub(/^/, '        ').rstrip)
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
  ring = cunny_replace(ring, '  private var _current: T?', <<~'SWIFT'.gsub(/^/, '  ').rstrip)
    private var _current: T?
    private var currentMetalOutput: CVPixelBuffer?
    public var published: (source: T, output: CVPixelBuffer?)? {
      lock.lock()
      defer { lock.unlock() }
      guard let source = _current else { return nil }
      return (source, currentMetalOutput)
    }
  SWIFT
  ring = cunny_replace(ring, '    _current = nil', "    _current = nil\n    currentMetalOutput = nil")
  ring = cunny_replace(ring, 'public func pushAsReady(_ object: T)', 'public func pushAsReady(_ object: T, output: CVPixelBuffer? = nil)')
  ring = cunny_replace(ring, '    ready.append(object)', "    currentMetalOutput = output\n    ready.append(object)")

  texture = cunny_replace(texture, <<~'SWIFT'.gsub(/^(?=\S| )/, '    ').chomp, <<~'SWIFT'.gsub(/^/, '    ').chomp)
    let textureContext = textureContexts.current
    if textureContext == nil {
      return nil
    }

    let original = textureContext!.pixelBuffer
    return Unmanaged.passRetained(cunnySurface.enhanced(for: original) ?? original)
  SWIFT
    // AnimeWitcherSourceGridV1
    guard let frame = textureContexts.published else { return nil }
    let original = frame.source.pixelBuffer
    return Unmanaged.passRetained(frame.output ?? cunnySurface.enhanced(for: original) ?? original)
  SWIFT
  texture = cunny_replace(texture, 'let publish: (@escaping () -> Void) -> Void = { [weak self] installEnhanced in',
    'let publish: (CVPixelBuffer?, @escaping () -> Void) -> Void = { [weak self] enhanced, installEnhanced in')
  texture = cunny_replace(texture, 'strongSelf.textureContexts.pushAsReady(textureContext!)', 'strongSelf.textureContexts.pushAsReady(textureContext!, output: enhanced)')
  texture = cunny_replace(texture, 'publish { self?.cunnySurface.publish(output, for: source, plan: plan) }',
    'publish(nil) { self?.cunnySurface.publish(output, for: source, plan: plan) }')
  texture = cunny_replace(texture, 'publish { [weak self] in self?.cunnySurface.publish(nil, for: source, plan: plan) }',
    'publish(nil) { [weak self] in self?.cunnySurface.publish(nil, for: source, plan: plan) }')
  texture = cunny_replace(texture, '      completion: { publish({}) }', <<~'SWIFT'.gsub(/^/, '      ').chomp)
    waitForProducer: { glFinish() },
    completion: { output in
      publish(output === textureContext!.pixelBuffer ? nil : output, {})
    }
  SWIFT
  [texture, video, ring].zip(files).each { |src, f| File.write(File.join(directory, f), src) }
end

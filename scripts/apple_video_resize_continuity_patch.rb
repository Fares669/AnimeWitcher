# frozen_string_literal: true

require_relative 'apple_video_presentation_size_patch'
require_relative 'anime4k_mpv_pacing_patch'

# A Flutter Texture can still be sampled while MediaKit replaces its IOSurfaces.
# Retain exactly one already published buffer until a real replacement arrives.
# Apply after the pinned frame-result and presentation-ownership patches.
def patch_apple_video_resize_continuity(plugin_root:, platform:)
  directory = anime4k_media_kit_plugin_dir(plugin_root: plugin_root, platform: platform)
  files = %w[common/SafeResizableTexture.swift common/VideoOutput.swift]
  safe, video = files.map { |name| File.read(File.join(directory, name)) }
  marker = 'AnimeWitcherVideoResizeContinuityV1'
  count = [safe, video].count { |s| s.include?(marker) }
  return if count == files.length
  raise 'partial Apple video resize continuity patch' unless count.zero?
  unless [safe, video].all? { |s| s.include?('AnimeWitcherPublishedFrameResultV1') } &&
         video.include?('AnimeWitcherPresentationSizeV1')
    raise 'Apple video resize continuity must follow frame publication and presentation sizing'
  end

  replace = method(:anime4k_replace_source_once)

  safe = replace.call(safe, '  private let child: ResizableTextureProtocol', <<~'SWIFT'.gsub(/^/, '  ').chomp)
    private let child: ResizableTextureProtocol
    // AnimeWitcherVideoResizeContinuityV1. Never hold this lock over a GL
    // resize or render: Flutter's raster thread may read the held frame.
    private let resizeFrameLock = NSLock()
    private var resizeFrame: CVPixelBuffer?
    private var awaitingResizeFrame = false
  SWIFT
  safe = replace.call(safe, '      return child.resize(size)', <<~'SWIFT'.gsub(/^/, '      ').chomp)
    resizeFrameLock.lock()
    awaitingResizeFrame = true
    if let frame = child.copyPixelBuffer() {
      resizeFrame = frame.takeRetainedValue()
    }
    resizeFrameLock.unlock()
    child.resize(size)
  SWIFT
  safe = replace.call(safe, <<~'SWIFT'.gsub(/^/, '  ').chomp, <<~'SWIFT'.gsub(/^/, '  ').chomp)
    public func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
      return child.copyPixelBuffer()
    }
  SWIFT
    public func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
      if let frame = child.copyPixelBuffer() { return frame }
      resizeFrameLock.lock()
      defer { resizeFrameLock.unlock() }
      if let frame = resizeFrame {
        return Unmanaged.passRetained(frame)
      }
      // A replacement may have been published and cleared the hold between
      // our first read and taking the lock. Never return an obsolete nil.
      return child.copyPixelBuffer()
    }

    private func confirmResizePublication(_ published: Bool) -> Bool {
      guard published else { return false }
      resizeFrameLock.lock()
      defer { resizeFrameLock.unlock() }
      // The software protocol's default completion may report success
      // even when nothing was drawn. Check only while replacing a drawable.
      guard awaitingResizeFrame else { return true }
      guard let frame = child.copyPixelBuffer() else { return false }
      frame.release()
      awaitingResizeFrame = false
      resizeFrame = nil
      return true
    }
  SWIFT
  safe = replace.call(safe, '      child.render(size, forceRedraw: forceRedraw, completion: completion)', <<~'SWIFT'.gsub(/^/, '      ').chomp)
    child.render(size, forceRedraw: forceRedraw) { [weak self] published in
      completion(self?.confirmResizePublication(published) ?? false)
    }
  SWIFT

  video = replace.call(video, '  private var currentSize: CGSize = CGSize.zero', <<~'SWIFT'.gsub(/^/, '  ').chomp)
    private var currentSize: CGSize = CGSize.zero
    // AnimeWitcherVideoResizeContinuityV1: allocated and visible sizes are
    // distinct, and the worker announces only sizes with a published frame.
    private var publishedSize: CGSize = CGSize.zero
  SWIFT
  video = replace.call(video, <<~'SWIFT'.gsub(/^/, '      ').chomp, <<~'SWIFT'.gsub(/^/, '      ').chomp)
    self.width = width
    self.height = height
  SWIFT
    let changed = self.width != width || self.height != height
    self.width = width
    self.height = height
    // A paused episode will not have another normal render callback. Use
    // the same retained-frame redraw already used by the shader controls.
    if presentation, changed, self.publishedSize != .zero, !self.disposed {
      var paused: CInt = 0
      if mpv_get_property(self.handle, "pause", MPV_FORMAT_FLAG, &paused) >= 0,
         paused != 0 {
        self._updateCallback(forceAnime4kRedraw: true)
      }
    }
  SWIFT
  video = anime4k_pacing_replace_pattern_once(video, /^    if currentSize != size \{\n.*?^    \}$/m,
                                             'delay video-size notification until frame publication') do
    <<~'SWIFT'.gsub(/^/, '    ').chomp
      if currentSize != size {
        currentSize = size
        texture.resize(size)
      }
      let announcesSize = publishedSize != size
    SWIFT
  end
  video = replace.call(video, '    if forceAnime4kRedraw || classicReady {', '    if forceAnime4kRedraw || classicReady || announcesSize {')
  video = replace.call(video, '      texture.render(size, forceRedraw: forceAnime4kRedraw) { [weak self] published in', <<~'SWIFT'.gsub(/^/, '      ').chomp)
    let redraw = forceAnime4kRedraw || (announcesSize && publishedSize != .zero)
    texture.render(size, forceRedraw: redraw) { [weak self] published in
  SWIFT
  video = replace.call(video, <<~'SWIFT'.gsub(/^/, '          ').chomp, <<~'SWIFT'.gsub(/^/, '          ').chomp)
    DispatchQueue.main.async {
      that.registry.textureFrameAvailable(that.textureId)
    }
  SWIFT
    DispatchQueue.main.async {
      let id = that.textureId
      guard id >= 0 else { return }
      if announcesSize { that.textureUpdateCallback(id, size) }
      that.registry.textureFrameAvailable(id)
    }
  SWIFT
  video = replace.call(video, '          that.anime4kRenderInFlight = false', <<~'SWIFT'.gsub(/^/, '          ').chomp)
    if published { that.publishedSize = size }
    that.anime4kRenderInFlight = false
  SWIFT

  files.zip([safe, video]).each { |name, source| File.write(File.join(directory, name), source) }
end

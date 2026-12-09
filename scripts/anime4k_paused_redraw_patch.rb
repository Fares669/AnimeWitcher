# frozen_string_literal: true

require_relative 'anime4k_mpv_pacing_patch'

ANIME4K_PAUSED_REDRAW_MARKER = 'AnimeWitcherAnime4KPausedRedraw'

# Compose on top of the existing Metal and pacing patches, including already
# patched dependency caches. Fail rather than leaving half of the ABI installed.
def patch_anime4k_paused_redraw(plugin_root:, platform:)
  directory = anime4k_media_kit_plugin_dir(plugin_root: plugin_root, platform: platform)
  paths = ANIME4K_MEDIA_KIT_REQUIRED_FILES.map { |path| File.join(directory, path) }
  texture, protocol, safe, video = paths.map { |path| File.read(path) }
  marked = [texture, protocol, safe, video].count { |s| s.include?(ANIME4K_PAUSED_REDRAW_MARKER) }
  return if marked == paths.length
  raise Anime4KMpvPacingPatchError, 'partial Anime4K paused redraw patch' unless marked.zero?
  unless texture.include?(ANIME4K_MPV_PACING_MARKER)
    raise Anime4KMpvPacingPatchError, 'Anime4K paused redraw must follow render pacing'
  end

  replace = lambda do |source, old, new, label|
    # The upstream patch indents blank lines inside Swift replacements.
    pattern = old.lines.map { |line| line == "\n" ? '[ \t]*\n' : Regexp.escape(line) }.join
    anime4k_pacing_replace_pattern_once(source, Regexp.new(pattern), label) { new }
  end

  texture = replace.call(texture, <<~'SWIFT'.gsub(/^/, '  '), <<~'SWIFT'.gsub(/^/, '  '), 'TextureHW completion')
    public func render(
      _ size: CGSize,
      completion: @escaping () -> Void
    ) {
    SWIFT
    public func render(
      _ size: CGSize,
      completion: @escaping () -> Void
    ) {
      render(size, forceRedraw: false, completion: completion)
    }

    // AnimeWitcherAnime4KPausedRedraw
    public func render(
      _ size: CGSize,
      forceRedraw: Bool,
      completion: @escaping () -> Void
    ) {
    SWIFT
  # libmpv can render its retained video frame when UPDATE_FRAME is unset.
  # Only an explicit settings redraw may bypass the frame/repeat gate.
  texture = replace.call(texture,
    'guard anime4kUpdateFlags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else {',
    'guard forceRedraw || anime4kUpdateFlags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else {',
    'TextureHW update flags')
  texture = replace.call(texture, 'if anime4kFrameInfoResult >= 0 && anime4kHasFrame &&',
    'if !forceRedraw && anime4kFrameInfoResult >= 0 && anime4kHasFrame &&',
    'TextureHW frame repeat')
  texture = replace.call(texture, 'if anime4kFrameInfoResult >= 0 {',
    'if !forceRedraw && anime4kFrameInfoResult >= 0 {',
    'TextureHW target time')

  protocol = replace.call(protocol,
    "  func render(_ size: CGSize, completion: @escaping () -> Void)\n}",
    "  func render(_ size: CGSize, completion: @escaping () -> Void)\n" \
    "  // AnimeWitcherAnime4KPausedRedraw\n" \
    "  func render(_ size: CGSize, forceRedraw: Bool, completion: @escaping () -> Void)\n}",
    'texture protocol')
  protocol = replace.call(protocol, "public extension ResizableTextureProtocol {\n", <<~'SWIFT', 'texture default')
    public extension ResizableTextureProtocol {
      func render(_ size: CGSize, forceRedraw: Bool, completion: @escaping () -> Void) {
        render(size, completion: completion)
      }

  SWIFT

  safe = replace.call(safe, "// AnimeWitcherAnime4KCompletionForwarding\n", <<~SWIFT.gsub(/^(?=\S| )/, '  '), 'safe texture forwarding')
    // AnimeWitcherAnime4KPausedRedraw
    public func render(_ size: CGSize, forceRedraw: Bool, completion: @escaping () -> Void) {
      locked {
        child.render(size, forceRedraw: forceRedraw, completion: completion)
      }
    }

    // AnimeWitcherAnime4KCompletionForwarding
  SWIFT

  video = replace.call(video, "  private var anime4kRenderPending: Bool = false\n", <<~SWIFT.gsub(/^(?=\S| )/, '  '), 'pending state')
    private var anime4kRenderPending: Bool = false
    // AnimeWitcherAnime4KPausedRedraw
    private var anime4kForcedRedrawPending = false
  SWIFT
  video = replace.call(video, "  deinit {\n    worker.cancel()", <<~SWIFT.chomp.gsub(/^(?=\S| )/, '  '), 'observer removal')
    deinit {
      Anime4KMediaKitBridge.shared.unregisterRedrawObserver(
        handle: handle,
        owner: ObjectIdentifier(self)
      )
      worker.cancel()
  SWIFT
  video = replace.call(video, "      that.registerTextureId()\n    }\n  }\n", <<~SWIFT.gsub(/^(?=\S| )/, '  '), 'observer registration')
        that.registerTextureId()
      }

      if enableHardwareAcceleration {
        Anime4KMediaKitBridge.shared.registerRedrawObserver(
          handle: handle,
          owner: ObjectIdentifier(self)
        ) { [weak self] in
          self?.worker.enqueue { [weak self] in
            guard let self = self, !self.disposed else { return }
            // Only a paused player needs a forced redraw. Normal playback will
            // apply the new configuration on its next ordinary video frame.
            var paused: CInt = 0
            guard mpv_get_property(self.handle, "pause", MPV_FORMAT_FLAG, &paused) >= 0,
                  paused != 0 else { return }
            self._updateCallback(forceAnime4kRedraw: true)
          }
        }
      }
    }
  SWIFT
  video = replace.call(video, "  private func _updateCallback() {\n", <<~SWIFT.gsub(/^(?=\S| )/, '  '), 'worker redraw ordering')
    private func _updateCallback(forceAnime4kRedraw: Bool = false) {
      if disposed { return }
      // Even if Metal was disabled, finish its old publication before
      // reusing an IOSurface or publishing the newly unfiltered frame.
      if anime4kRenderInFlight {
        anime4kRenderPending = true
        anime4kForcedRedrawPending = anime4kForcedRedrawPending || forceAnime4kRedraw
        return
      }
  SWIFT
  video = replace.call(video, <<~SWIFT.gsub(/^(?=\S| )/, '    '), <<~SWIFT.gsub(/^(?=\S| )/, '    '), 'worker render dispatch')
    if Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {
      if anime4kRenderInFlight {
        anime4kRenderPending = true
        return
      }

      anime4kRenderInFlight = true
      texture.render(size) { [weak self] in
  SWIFT
    if forceAnime4kRedraw || Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {
      anime4kRenderInFlight = true
      texture.render(size, forceRedraw: forceAnime4kRedraw) { [weak self] in
  SWIFT
  video = replace.call(video, <<~SWIFT.gsub(/^(?=\S| )/, '          '), <<~SWIFT.gsub(/^(?=\S| )/, '          '), 'worker pending redraw replay')
    if that.anime4kRenderPending {
      that.anime4kRenderPending = false
      that._updateCallback()
    }
  SWIFT
    if that.anime4kRenderPending {
      let forceRedraw = that.anime4kForcedRedrawPending
      that.anime4kRenderPending = false
      that.anime4kForcedRedrawPending = false
      that._updateCallback(forceAnime4kRedraw: forceRedraw)
    }
  SWIFT

  paths.zip([texture, protocol, safe, video]).each { |path, source| File.write(path, source) }
end

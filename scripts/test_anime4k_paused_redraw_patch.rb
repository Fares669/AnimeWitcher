# frozen_string_literal: true

require_relative 'test_anime4k_mpv_pacing_patch'
require_relative 'anime4k_paused_redraw_patch'

Dir.mktmpdir('anime4k-paused-redraw') do |root|
  package_root, native = build_package_fixture(root)
  %i[ios macos].each do |platform|
    plugin = source_plugin_dir(package_root, platform)
    video = File.join(plugin, 'common', 'VideoOutput.swift')
    # Extend the compact fixture with the upstream VideoOutput lifecycle anchors.
    source = File.read(video).sub(
      '  private func _updateCallback() {',
      <<~SWIFT.gsub(/^(?=\S| )/, '  ')
        private func _init() {
          let enableHardwareAcceleration = true
          DispatchQueue.main.sync { [weak self] in
            guard let that = self else { return }
            that.registerTextureId()
          }
        }

        deinit {
          worker.cancel()
        }

        private func _updateCallback() {
      SWIFT
    ).sub("  private func _updateCallback() {\n\n", "  private func _updateCallback() {\n")
    File.write(video, source)

    patch_anime4k_media_kit_video(plugin_root: package_root, native_dir: native, platform: platform)
    patch_anime4k_mpv_render_pacing(plugin_root: package_root, platform: platform)
    patch_anime4k_paused_redraw(plugin_root: package_root, platform: platform)

    paths = ANIME4K_MEDIA_KIT_REQUIRED_FILES.map { |path| File.join(plugin, path) }
    first = paths.to_h { |path| [path, File.read(path)] }
    texture, protocol, safe, output = first.values
    assert(first.values.all? { |file| file.scan(ANIME4K_PAUSED_REDRAW_MARKER).length == 1 }, 'every ABI layer must be patched')
    assert(texture.include?('guard forceRedraw || anime4kUpdateFlags'), 'a parked frame must not need a new update flag')
    assert(texture.include?('if !forceRedraw && anime4kFrameInfoResult >= 0 && anime4kHasFrame'), 'ordinary repeat dedup remains active')
    assert(texture.include?('if !forceRedraw && anime4kFrameInfoResult >= 0 {'), 'forced redraws have no playback deadline')
    assert(protocol.include?('forceRedraw: Bool') && safe.include?('child.render(size, forceRedraw: forceRedraw'), 'force must reach the player texture')
    assert(output.include?('mpv_get_property(self.handle, "pause", MPV_FORMAT_FLAG'), 'only the paused player needs a forced redraw')
    assert(output.include?('unregisterRedrawObserver'), 'disposed outputs must detach')
    assert(output.include?('if forceAnime4kRedraw || Anime4KMediaKitBridge'), 'disabled Metal still needs to redraw the original')
    assert(output.include?('anime4kForcedRedrawPending = anime4kForcedRedrawPending || forceAnime4kRedraw'), 'an ordinary update must not erase a pending forced redraw')
    assert(output.include?('that._updateCallback(forceAnime4kRedraw: forceRedraw)'), 'the pending force must be replayed')
    patch_anime4k_paused_redraw(plugin_root: package_root, platform: platform)
    assert(first.all? { |path, text| File.read(path) == text }, 'patch must be idempotent on a cached plugin')

    File.write(paths[1], protocol.sub(ANIME4K_PAUSED_REDRAW_MARKER, 'removed marker'))
    begin
      patch_anime4k_paused_redraw(plugin_root: package_root, platform: platform)
      raise 'partial patch must be rejected'
    rescue Anime4KMpvPacingPatchError => error
      assert(error.message.include?('partial'), 'must detect partial cache state')
    end
  end
end

puts 'Anime4KPausedRedrawPatchTests: PASS'

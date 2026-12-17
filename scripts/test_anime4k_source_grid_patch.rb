# frozen_string_literal: true

require 'tmpdir'
require_relative 'anime4k_source_grid_patch'
require_relative 'apple_video_presentation_size_patch'
require_relative 'test_source_grid_patches'
require_relative 'test_frame_publication_patches'
require_relative 'test_apple_video_resize_continuity_patch'

package = ARGV.fetch(0) { abort 'usage: ruby scripts/test_anime4k_source_grid_patch.rb /path/to/locked/media_kit_video-2.0.1' }
native = File.expand_path('../native/anime4k_metal', __dir__)

Dir.mktmpdir('anime4k-source-grid') do |copy|
  %i[ios macos].each do |platform|
    from = anime4k_media_kit_plugin_dir(plugin_root: package, platform: platform)
    to = File.join(copy, platform.to_s, 'Classes', 'plugin')
    paths = ANIME4K_MEDIA_KIT_REQUIRED_FILES + [
      'common/SwappableObjectManager.swift',
      'common/MediaKitVideoPlugin.swift',
      'common/VideoOutputManager.swift',
    ]
    paths.each do |name|
      FileUtils.mkdir_p(File.dirname(File.join(to, name)))
      FileUtils.cp(File.join(from, name), File.join(to, name))
    end
    options = { plugin_root: copy, platform: platform }
    patch_anime4k_media_kit_video(**options, native_dir: native)
    patch_anime4k_mpv_render_pacing(**options)
    patch_anime4k_paused_redraw(**options)
    patch_anime4k_source_grid(**options)
    patch_apple_video_presentation_size(**options)
    sources = paths.map { |file| File.read(File.join(to, file)) }
    tex, protocol, safe, video, ring, plugin, manager = sources
    swiftc = ENV.fetch('AW_SOURCE_GRID_SWIFTC', RUBY_PLATFORM.include?('darwin') ? 'swiftc' : '')
    unless swiftc.empty?
      verify_generated_source_grid(swiftc: swiftc, video: video, ring: ring, work: copy)
      verify_generated_frame_publication(swiftc: swiftc, texture: tex, protocol: protocol, safe: safe,
                                        video: video, ring: ring, work: copy)
    end
    raise 'presentation ownership flag not forwarded' unless
      plugin.include?('presentation: args?["animeWitcherPresentationSize"] as? Bool ?? false') &&
      manager.include?('presentation: presentation') &&
      video.include?('else if self.hasPresentationSize')
    raise 'decoder FBO must precede any fixed display override' unless video.index('AnimeWitcherSourceGridV1') < video.index('// fixed size')
    raise 'resized frame must be published under one lock' unless ring.include?('return (source, currentMetalOutput)') &&
      tex.include?('pushAsReady(textureContext!, output: enhanced)') && tex.include?('frame.output ?? frame.source.pixelBuffer')
    raise 'Classic Metal must wait for the GL producer' unless tex.include?('waitForProducer: { glFinish() }')
    raise 'deduplication/target presentation lost' unless tex.include?('MPV_RENDER_FRAME_INFO_REPEAT') && tex.include?('mpv_get_time_us') && tex.include?('anime4kDelayUs')
    raise 'resize can invalidate in-flight surface' unless video.index('if anime4kRenderInFlight') < video.index('let size = videoSize')
    raise 'paused redraw not sent to texture' unless video.include?('texture.render(size, forceRedraw: forceAnime4kRedraw)') &&
      tex.include?('guard forceRedraw || anime4kUpdateFlags')
    raise 'software/simulator may claim a Classic Metal surface' unless
      video.include?('VideoOutput.isSimulator ? false : enableHardwareAcceleration') &&
      video.match?(/if enableHardwareAcceleration \{\n\s+Anime4KMediaKitBridge\.shared\.registerRedrawObserver/)
    raise 'forced redraw can be dropped during rendering' unless video.include?('if forceAnime4kRedraw || classicReady') &&
      video.include?('anime4kForcedRedrawPending = anime4kForcedRedrawPending || forceAnime4kRedraw') &&
      video.include?('that._updateCallback(forceAnime4kRedraw: forceRedraw)')
    raise 'legacy upscaler unexpectedly present' if sources.any? { |s| s.match?(/cunny|hybrid/i) }
    patch_anime4k_paused_redraw(**options)
    patch_anime4k_source_grid(**options)
    patch_apple_video_presentation_size(**options)
    raise 'not idempotent' unless sources == paths.map { |n| File.read(File.join(to, n)) }

    # An already mutated legacy dependency cache must not compile stale Swift.
    legacy_source = File.join(to, 'anime4k', 'CuNNyMetalRuntime.swift')
    File.write(legacy_source, '// stale dependency-cache Swift source')
    begin
      patch_anime4k_source_grid(**options)
      raise 'legacy Hybrid Swift accepted from the cache'
    rescue RuntimeError => e
      raise unless e.message.include?('legacy Hybrid source')
    ensure
      File.delete(legacy_source)
    end
    verify_apple_video_resize_continuity(
      options, platform: platform, swiftc: swiftc, work: copy
    )
    puts "PASS #{platform}: real locked source; Classic render ownership, output and idempotence"
  end
end

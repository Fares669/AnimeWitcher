# frozen_string_literal: true

require 'tmpdir'
require_relative 'cunny_media_kit_patch'
require_relative 'anime4k_mpv_pacing_patch'
require_relative 'test_source_grid_patches'

package = ARGV.fetch(0) { abort 'usage: ruby scripts/test_cunny_media_kit_patch.rb /path/to/locked/media_kit_video-2.0.1' }
native = File.expand_path('../native/anime4k_metal', __dir__)

Dir.mktmpdir('cunny-patch') do |copy|
  %i[ios macos].each do |platform|
    from = anime4k_media_kit_plugin_dir(plugin_root: package, platform: platform)
    to = File.join(copy, platform.to_s, 'Classes', 'plugin')
    (ANIME4K_MEDIA_KIT_REQUIRED_FILES + ['common/SwappableObjectManager.swift']).each do |name|
      FileUtils.mkdir_p(File.dirname(File.join(to, name)))
      FileUtils.cp(File.join(from, name), File.join(to, name))
    end
    opts = { plugin_root: copy, platform: platform }
    patch_anime4k_media_kit_video(**opts, native_dir: native)
    patch_anime4k_mpv_render_pacing(**opts)
    patch_anime4k_paused_redraw(**opts)
    install_cunny_metal(**opts, native_dir: native)
    paths = %w[TextureHW.swift common/VideoOutput.swift common/SwappableObjectManager.swift]
    sources = paths.map { |file| File.read(File.join(to, file)) }
    tex, video, ring = sources
    swiftc = ENV.fetch('AW_SOURCE_GRID_SWIFTC', RUBY_PLATFORM.include?('darwin') ? 'swiftc' : '')
    verify_generated_source_grid(swiftc: swiftc, video: video, ring: ring, work: copy) unless swiftc.empty?
    raise 'decoder FBO must precede any fixed display override' unless video.index('AnimeWitcherSourceGridV1') < video.index('// fixed size')
    raise 'frame and resized output must be published under one lock' unless ring.include?('return (source, currentMetalOutput)') &&
      ring.include?('currentMetalOutput = output') && tex.include?('pushAsReady(textureContext!, output: enhanced)')
    raise 'classic Metal must wait for the GL producer' unless tex.include?('waitForProducer: { glFinish() }')
    raise 'CuNNy not bound to hardware texture' unless tex.include?('attach(cunnySurface, handle)') && tex.include?('detach(cunnySurface, handle)')
    raise 'CuNNy must not take over plain synchronous render' unless tex.include?('allowCuNNy: false')
    raise 'deduplication/target presentation lost' unless tex.include?('MPV_RENDER_FRAME_INFO_REPEAT') && tex.include?('mpv_get_time_us') && tex.include?('anime4kDelayUs')
    raise 'source IOSurface not synchronized before compute' unless tex.index('glFinish()') < tex.index('try plan.submit')
    raise 'Metal/Flutter publication order changed' unless tex.index('installEnhanced()') < tex.index('strongSelf.textureContexts.pushAsReady')
    raise 'CuNNy results detached from source buffer' unless tex.include?('cunnySurface.enhanced(for: original) ?? original')
    raise 'resize can invalidate in-flight surface' unless video.index('if anime4kRenderInFlight') < video.index('let size = videoSize')
    raise 'paused redraw not sent to texture' unless video.include?('texture.render(size, forceRedraw: forceAnime4kRedraw)') &&
      tex.include?('forceRedraw: forceRedraw, allowCuNNy: true') &&
      tex.include?('guard forceRedraw || anime4kUpdateFlags') &&
      tex.include?('requestCurrentFrameRedraw(handle: handle)')
    raise 'forced redraw can be dropped during CuNNy rendering' unless video.include?('if forceAnime4kRedraw || cunnyReady') &&
      video.include?('anime4kForcedRedrawPending = anime4kForcedRedrawPending || forceAnime4kRedraw') &&
      video.include?('that._updateCallback(forceAnime4kRedraw: forceRedraw)')
    raise 'Anime4K fallback removed' unless tex.include?('Anime4KMediaKitBridge.shared.process(')
    raise 'missing sources' unless CUNNY_METAL_SOURCES.all? { |name| File.exist?(File.join(to, 'anime4k', "#{name}.swift")) }
    patch_anime4k_paused_redraw(**opts)
    install_cunny_metal(**opts, native_dir: native)
    raise 'not idempotent' unless sources == paths.map { |n| File.read(File.join(to, n)) }
    puts "PASS #{platform}: real locked source; render ownership, output and idempotence"
  end
end

# Both Flutter capabilities must remain exported from the final Apple binary;
# older libraries must not be mistaken for a Hybrid implementation.
config = Struct.new(:build_settings).new({})
target = Struct.new(:name, :build_configurations).new('media_kit_video', [config])
2.times { retain_cunny_metal_symbols(target) }
flags = config.build_settings.fetch('OTHER_LDFLAGS')
%w[hybrid_version hybrid_surface].each do |suffix|
  flag = "-Wl,-u,_animewitcher_cunny_metal_#{suffix}"
  raise "missing or duplicated #{flag}" unless flags.count(flag) == 1
end
puts 'PASS Hybrid capability/linker symbol retention'

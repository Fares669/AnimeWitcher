# frozen_string_literal: true

require_relative 'anime4k_paused_redraw_patch'
require_relative 'anime4k_source_grid_patch'

# Extend the *already patched* 2.0.1 package; never replace the Anime4K
# implementation, its frame ownership, or mpv's target-time pacing.
CUNNY_METAL_SOURCES = %w[CuNNyMetalModel CuNNyMetalKernels CuNNyMetalHybridTables CuNNyMetalHybrid CuNNyMetalRuntime
                         CuNNyMetalAdmission CuNNyMetalBridge CuNNyMetalPreview].freeze
CUNNY_METAL_ABI = %w[configure disable status preview hybrid_version hybrid_surface].freeze

def cunny_replace(source, needle, replacement)
  raise 'CuNNy: media_kit render path changed; update the patch' unless source.scan(needle).length == 1

  source.sub(needle) { replacement }
end

def install_cunny_metal(plugin_root:, native_dir:, platform:)
  directory = anime4k_media_kit_plugin_dir(plugin_root: plugin_root, platform: platform)
  texture_file = File.join(directory, 'TextureHW.swift')
  video_file = File.join(directory, 'common', 'VideoOutput.swift')
  tex = File.read(texture_file)
  video = File.read(video_file)
  files = [tex, video]
  if files.any? { |s| s.include?('AnimeWitcherCuNNyMetalV1') }
    raise 'CuNNy: obsolete renderer patch; restore locked media_kit_video package and retry'
  end
  unless files.all? { |s| s.include?(ANIME4K_PAUSED_REDRAW_MARKER) }
    raise 'CuNNy: paused redraw patch must be installed first'
  end
  if files.count { |s| s.include?('AnimeWitcherCuNNyMetalV2') } == 1
    raise 'CuNNy: partial renderer patch; restore locked media_kit_video package and retry'
  end
  unless tex.include?('AnimeWitcherCuNNyMetalV2')
    tex = cunny_replace(tex, '  private let handle: OpaquePointer', <<~'SWIFT'.lines.map { |s| "  #{s}" }.join.rstrip)
      // AnimeWitcherCuNNyMetalV2
      private let cunnySurface = CuNNyMetalSurface()
      private let handle: OpaquePointer
    SWIFT
    tex = cunny_replace(tex, '    self.initMPV()', <<~'SWIFT'.lines.map { |s| "    #{s}" }.join.rstrip)
      self.initMPV()
      CuNNyMetalRegistry.shared.attach(cunnySurface, handle) { [handle = self.handle] in
        Anime4KMediaKitBridge.shared.requestCurrentFrameRedraw(handle: handle)
      }
    SWIFT
    tex = cunny_replace(tex, '  deinit {', "  deinit {\n    CuNNyMetalRegistry.shared.detach(cunnySurface, handle)")
    tex = cunny_replace(tex, '    return Unmanaged.passRetained(textureContext!.pixelBuffer)', <<~'SWIFT'.lines.map { |s| "    #{s}" }.join.rstrip)
      let original = textureContext!.pixelBuffer
      return Unmanaged.passRetained(cunnySurface.enhanced(for: original) ?? original)
    SWIFT
    tex = cunny_replace(tex, "    render(size, completion: {})", "    render(size, forceRedraw: false, allowCuNNy: false, completion: {})")
    # Keep mpv's duplicate-frame/redraw logic, FIFO publication and A/V clock
    # alive for both engines. Only one owner gets an input frame.
    tex = cunny_replace(tex, "    let anime4kMetalReady =\n", <<~'SWIFT'.lines.map { |s| "  #{s}" }.join)
        render(size, forceRedraw: forceRedraw, allowCuNNy: true, completion: completion)
      }
      private func render(
        _ size: CGSize,
        forceRedraw: Bool,
        allowCuNNy: Bool,
        completion: @escaping () -> Void
      ) {
        let cunnyPlan = allowCuNNy ? cunnySurface.active : nil
        let anime4kMetalReady = cunnyPlan != nil ||
    SWIFT

    start = '    if Anime4KMediaKitBridge.shared.process('
    stop = "\n    textureContexts.pushAsReady(textureContext!)"
    i = tex.index(start)
    j = i && tex.index(stop, i)
    raise 'CuNNy: missing target-time publication' unless i && j && tex.scan(start).length == 1
    body = tex[i...j]
    completion_body = body[/completion: \{ \[weak self\] in\n(.*?)\n      \}\n    \) \{\n      return\n    \}/m, 1]
    raise 'CuNNy: unsupported publication' unless completion_body && completion_body.include?('let anime4kDelayUs')
    completion_body = cunny_replace(completion_body, '          strongSelf.textureContexts.pushAsReady(textureContext!)',
                                    "          installEnhanced()\n          strongSelf.textureContexts.pushAsReady(textureContext!)")
    tex[i...j] = "    let publish: (@escaping () -> Void) -> Void = { [weak self] installEnhanced in\n" +
                 completion_body + "\n    }\n" + <<~'SWIFT'.lines.map { |s| "    #{s}" }.join
      if let plan = cunnyPlan {
        let source = textureContext!.pixelBuffer
        // GL and Metal do not share a command queue. glFlush alone doesn't
        // complete IOSurface writes. This fence runs on VideoOutput's worker;
        // the Flutter platform/UI/raster thread never waits for a Metal frame.
        glFinish()
        do {
          if try plan.submit(source, completion: { [weak self] output in
            if output == nil { self?.cunnySurface.fail(plan) }
            publish { self?.cunnySurface.publish(output, for: source, plan: plan) }
          }) {
            return
          }
        } catch { cunnySurface.fail(plan) }
        // Saturated, unsupported or reconfigured: raw pixels, no second CNN.
        publish { [weak self] in self?.cunnySurface.publish(nil, for: source, plan: plan) }
        return
      }
      if Anime4KMediaKitBridge.shared.process(
        handle: handle, pixelBuffer: textureContext!.pixelBuffer,
        completion: { publish({}) }
      ) { return }
    SWIFT
    # The paused-redraw implementation already coalesces all async jobs,
    # including a forced redraw queued while a CuNNy command buffer is active.
    video = cunny_replace(video,
      '    if forceAnime4kRedraw || Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {',
      <<~'SWIFT'.lines.map { |s| "    #{s}" }.join.rstrip)
      // AnimeWitcherCuNNyMetalV2
      let cunnyReady = CuNNyMetalRegistry.shared.surface(UInt(bitPattern: handle))?.active != nil
      if forceAnime4kRedraw || cunnyReady || Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {
    SWIFT
    File.write(texture_file, tex)
    File.write(video_file, video)
  end

  anime4k_install_source_grid(directory)

  dst = File.join(directory, 'anime4k')
  CUNNY_METAL_SOURCES.each do |name|
    FileUtils.cp(File.join(native_dir, "#{name}.swift"), File.join(dst, "#{name}.swift"))
  end
end

def retain_cunny_metal_symbols(target)
  return unless target.name == 'media_kit_video'

  target.build_configurations.each do |c|
    f = Array(c.build_settings['OTHER_LDFLAGS'] || '$(inherited)').dup
    CUNNY_METAL_ABI.each do |name|
      flag = "-Wl,-u,_animewitcher_cunny_metal_#{name}"
      f << flag unless f.include?(flag)
    end
    c.build_settings['OTHER_LDFLAGS'] = f
  end
end

# frozen_string_literal: true

require 'fileutils'

class Anime4KMediaKitPatchError < StandardError; end

def anime4k_replace_source_once(source, needle, replacement)
  unless source.scan(needle).length == 1
    raise Anime4KMediaKitPatchError, 'media_kit Anime4K source changed; update the patch'
  end

  source.sub(needle) { replacement }
end

ANIME4K_MEDIA_KIT_SUPPORT_FILES = %w[
  Anime4KMetalShader.swift
  Anime4KMetalTelemetry.swift
  Anime4KMetalLanczos.swift
  Anime4KMetalRuntime.swift
  Anime4KMediaKitBridge.swift
].freeze

ANIME4K_MEDIA_KIT_REQUIRED_FILES = [
  'TextureHW.swift',
  File.join('common', 'ResizableTextureProtocol.swift'),
  File.join('common', 'SafeResizableTexture.swift'),
  File.join('common', 'VideoOutput.swift')
].freeze

def anime4k_flutter_plugin_root(project_dir:, platform:)
  relative = case platform
             when :ios
               File.join('.symlinks', 'plugins', 'media_kit_video')
             when :macos
               File.join('Flutter', 'ephemeral', '.symlinks', 'plugins', 'media_kit_video')
             else
               raise Anime4KMediaKitPatchError,
                     "unsupported Apple media_kit platform: #{platform}"
             end
  File.expand_path(relative, project_dir)
end

def anime4k_complete_plugin_dir?(directory)
  ANIME4K_MEDIA_KIT_REQUIRED_FILES.all? do |relative|
    File.file?(File.join(directory, relative))
  end
end

def anime4k_media_kit_plugin_dir(plugin_root:, platform:)
  unless %i[ios macos].include?(platform)
    raise Anime4KMediaKitPatchError,
          "unsupported Apple media_kit platform: #{platform}"
  end

  platform_name = platform.to_s

  # pub.dev's media_kit_video 2.0.1 archive is what Flutter/CocoaPods actually
  # installs. Its native sources live under <platform>/Classes/plugin. Keep the
  # repository checkout layout as a second exact candidate so local/path/git
  # dependency builds remain supported without loosening source-drift checks.
  exact_candidates = [
    File.join(plugin_root, platform_name, 'Classes', 'plugin'),
    File.join(
      plugin_root,
      platform_name,
      'media_kit_video',
      'Sources',
      'media_kit_video',
      'plugin'
    )
  ]
  exact_candidates.each do |candidate|
    return candidate if anime4k_complete_plugin_dir?(candidate)
  end

  # Packaging layouts can move while keeping the same upstream files. Fallback
  # discovery is deliberately scoped BELOW the requested platform directory.
  # Do not inspect the absolute path segments: the iOS Flutter project itself
  # is named `ios`, which previously caused macOS/Classes/plugin to be accepted
  # as an iOS candidate too.
  platform_root = File.join(File.expand_path(plugin_root), platform_name)
  candidates = Dir.glob(File.join(platform_root, '**', 'TextureHW.swift')).filter_map do |texture|
    directory = File.dirname(texture)
    next unless anime4k_complete_plugin_dir?(directory)

    directory
  end.uniq

  return candidates.first if candidates.length == 1

  discovered = candidates.empty? ? 'none' : candidates.join(', ')
  expected = exact_candidates.join(' or ')
  raise Anime4KMediaKitPatchError,
        "media_kit #{platform} plugin source directory unresolved under " \
        "#{plugin_root}; complete candidates: #{discovered}; " \
        "expected: #{expected}"
end

def anime4k_sync_support_files(plugin_dir:, native_dir:)
  destination = File.join(plugin_dir, 'anime4k')
  FileUtils.mkdir_p(destination)

  ANIME4K_MEDIA_KIT_SUPPORT_FILES.each do |name|
    source = File.join(native_dir, name)
    unless File.file?(source)
      raise Anime4KMediaKitPatchError,
            "Anime4K native support file missing: #{source}"
    end
    FileUtils.cp(source, File.join(destination, name))
  end
end

def patch_anime4k_media_kit_video(plugin_root:, native_dir:, platform:)
  plugin_dir = anime4k_media_kit_plugin_dir(
    plugin_root: plugin_root,
    platform: platform
  )

  files = {
    texture: File.join(plugin_dir, 'TextureHW.swift'),
    protocol: File.join(plugin_dir, 'common', 'ResizableTextureProtocol.swift'),
    safe: File.join(plugin_dir, 'common', 'SafeResizableTexture.swift'),
    video: File.join(plugin_dir, 'common', 'VideoOutput.swift')
  }
  sources = files.transform_values { |path| File.read(path) }

  markers = {
    texture: 'AnimeWitcherAnime4KMetalRenderHook',
    protocol: 'AnimeWitcherAnime4KCompletionProtocol',
    safe: 'AnimeWitcherAnime4KCompletionForwarding',
    video: 'AnimeWitcherAnime4KCompletionPublication'
  }
  marker_state = {}
  markers.each { |key, marker| marker_state[key] = sources[key].include?(marker) }
  marked = marker_state.values.count(true)
  if marked.positive? && marked != markers.length
    raise Anime4KMediaKitPatchError,
          'media_kit Anime4K patch is partially applied; clean Pods and retry'
  end
  if marked == markers.length
    anime4k_sync_support_files(plugin_dir: plugin_dir, native_dir: native_dir)
    return
  end

  texture_signature = "  public func render(_ size: CGSize) {\n"
  unless sources[:texture].scan(texture_signature).length == 1
    raise Anime4KMediaKitPatchError,
          'media_kit TextureHW render marker changed'
  end
  texture_tail = "    glFlush()\n\n    textureContexts.pushAsReady(textureContext!)\n"
  unless sources[:texture].scan(texture_tail).length == 1
    raise Anime4KMediaKitPatchError,
          'media_kit TextureHW publish marker changed'
  end

  protocol_needle = "  func render(_ size: CGSize)\n}"
  unless sources[:protocol].scan(protocol_needle).length == 1
    raise Anime4KMediaKitPatchError,
          'media_kit ResizableTextureProtocol marker changed'
  end

  safe_match = sources[:safe].match(/  public func render\(_ size: CGSize\) \{\n.*?^  \}\n/m)
  unless safe_match && safe_match[0].include?('child.render(size)') &&
         safe_match[0].include?('locked')
    raise Anime4KMediaKitPatchError,
          'media_kit SafeResizableTexture render marker changed'
  end

  video_needle = <<~'SWIFT'.lines.map { |line| "    #{line}" }.join
    texture.render(size)
    DispatchQueue.main.sync { [weak self] in
      guard let that = self else { return }
      // Textures must be marked as available from the main thread
      that.registry.textureFrameAvailable(that.textureId)
    }
  SWIFT
  unless sources[:video].scan(video_needle).length == 1
    raise Anime4KMediaKitPatchError,
          'media_kit VideoOutput publication marker changed'
  end

  video_state_needle = "  private var disposed: Bool = false\n"
  unless sources[:video].scan(video_state_needle).length == 1
    raise Anime4KMediaKitPatchError,
          'media_kit VideoOutput state marker changed'
  end

  context_enter = platform == :ios ? 'EAGLContext.setCurrent(context)' : 'CGLSetCurrentContext(context)'
  context_exit = platform == :ios ? 'EAGLContext.setCurrent(nil)' : 'CGLSetCurrentContext(nil)'

  texture = sources[:texture].sub(
    texture_signature,
    <<~SWIFT.lines.map { |line| "  #{line}" }.join
      private var anime4kFrameGeneration: UInt64 = 0

      public func render(_ size: CGSize) {
        render(size, completion: {})
      }

      public func render(
        _ size: CGSize,
        completion: @escaping () -> Void
      ) {
        if Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {
          #{context_enter}
          let anime4kUpdateFlags = mpv_render_context_update(renderContext)
          guard anime4kUpdateFlags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else {
            #{context_exit}
            completion()
            return
          }

          var anime4kFrameInfo = mpv_render_frame_info()
          let anime4kFrameInfoResult = withUnsafeMutablePointer(to: &anime4kFrameInfo) { pointer in
            let parameter = mpv_render_param(
              type: MPV_RENDER_PARAM_NEXT_FRAME_INFO,
              data: UnsafeMutableRawPointer(pointer)
            )
            return mpv_render_context_get_info(renderContext, parameter)
          }
          let anime4kHasFrame = anime4kFrameInfo.flags &
            UInt64(MPV_RENDER_FRAME_INFO_PRESENT.rawValue) != 0
          let anime4kIsRepeat = anime4kFrameInfo.flags &
            UInt64(MPV_RENDER_FRAME_INFO_REPEAT.rawValue) != 0
          let anime4kIsRedraw = anime4kFrameInfo.flags &
            UInt64(MPV_RENDER_FRAME_INFO_REDRAW.rawValue) != 0
          let anime4kRuntimeKey = UInt(bitPattern: Int(bitPattern: handle))

          if anime4kFrameInfoResult >= 0 && anime4kHasFrame &&
              anime4kIsRepeat && !anime4kIsRedraw {
            var anime4kSkipRendering: CInt = 1
            withUnsafeMutablePointer(to: &anime4kSkipRendering) { pointer in
              var parameters = [
                mpv_render_param(
                  type: MPV_RENDER_PARAM_SKIP_RENDERING,
                  data: UnsafeMutableRawPointer(pointer)
                ),
                mpv_render_param(),
              ]
              mpv_render_context_render(renderContext, &parameters)
            }
            Anime4KFrameDedupRegistry.shared.recordSkippedDuplicate(
              for: anime4kRuntimeKey
            )
            #{context_exit}
            completion()
            return
          }

          anime4kFrameGeneration &+= 1
          if !Anime4KFrameDedupRegistry.shared.claim(
            frameGeneration: anime4kFrameGeneration,
            for: anime4kRuntimeKey
          ) {
            var anime4kSkipRendering: CInt = 1
            withUnsafeMutablePointer(to: &anime4kSkipRendering) { pointer in
              var parameters = [
                mpv_render_param(
                  type: MPV_RENDER_PARAM_SKIP_RENDERING,
                  data: UnsafeMutableRawPointer(pointer)
                ),
                mpv_render_param(),
              ]
              mpv_render_context_render(renderContext, &parameters)
            }
            #{context_exit}
            completion()
            return
          }
          #{context_exit}
        }
    SWIFT
  )
  texture = texture.sub(
    "    if textureContext == nil {\n      return\n    }\n",
    "    if textureContext == nil {\n      completion()\n      return\n    }\n"
  )
  texture = texture.sub(
    texture_tail,
    <<~'SWIFT'.lines.map { |line| "    #{line}" }.join
      glFlush()

      // AnimeWitcherAnime4KMetalRenderHook
      if Anime4KMediaKitBridge.shared.process(
        handle: handle,
        pixelBuffer: textureContext!.pixelBuffer,
        completion: { [weak self] in
          guard let strongSelf = self else {
            completion()
            return
          }
          strongSelf.textureContexts.pushAsReady(textureContext!)
          completion()
        }
      ) {
        return
      }

      textureContexts.pushAsReady(textureContext!)
      completion()
    SWIFT
  )

  protocol_source = sources[:protocol].sub(
    protocol_needle,
    <<~'SWIFT'.chomp
      func render(_ size: CGSize)
      // AnimeWitcherAnime4KCompletionProtocol
      func render(_ size: CGSize, completion: @escaping () -> Void)
    }

    public extension ResizableTextureProtocol {
      func render(_ size: CGSize, completion: @escaping () -> Void) {
        render(size)
        completion()
      }
    }
    SWIFT
  )

  safe_source = sources[:safe].sub(
    safe_match[0],
    safe_match[0] + <<~'SWIFT'

      // AnimeWitcherAnime4KCompletionForwarding
      public func render(_ size: CGSize, completion: @escaping () -> Void) {
        return locked {
          return child.render(size, completion: completion)
        }
      }
    SWIFT
  )

  video_source = sources[:video].sub(
    video_state_needle,
    <<~'SWIFT'.lines.map { |line| "  #{line}" }.join
      private var disposed: Bool = false
      private var anime4kRenderInFlight: Bool = false
      private var anime4kRenderPending: Bool = false
    SWIFT
  )
  video_source = video_source.sub(
    video_needle,
    <<~'SWIFT'.lines.map { |line| "    #{line}" }.join
      // AnimeWitcherAnime4KCompletionPublication
      if Anime4KMediaKitBridge.shared.runtimeStatus(handle: handle) == .ready {
        if anime4kRenderInFlight {
          anime4kRenderPending = true
          return
        }

        anime4kRenderInFlight = true
        texture.render(size) { [weak self] in
          guard let that = self else { return }

          DispatchQueue.main.async {
            that.registry.textureFrameAvailable(that.textureId)
          }

          that.worker.enqueue { [weak self] in
            guard let that = self else { return }
            that.anime4kRenderInFlight = false
            if that.anime4kRenderPending {
              that.anime4kRenderPending = false
              that._updateCallback()
            }
          }
        }
        return
      }

      texture.render(size)
      DispatchQueue.main.sync { [weak self] in
        guard let that = self else { return }
        // Textures must be marked as available from the main thread
        that.registry.textureFrameAvailable(that.textureId)
      }
    SWIFT
  )

  anime4k_sync_support_files(plugin_dir: plugin_dir, native_dir: native_dir)
  File.write(files[:texture], texture)
  File.write(files[:protocol], protocol_source)
  File.write(files[:safe], safe_source)
  File.write(files[:video], video_source)
end

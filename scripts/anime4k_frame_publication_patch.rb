# frozen_string_literal: true

# Apply after source-grid.
# A skipped mpv update must release the worker without waking Flutter's raster
# thread. Only an actual handoff to the texture ring is a new presentation.
def anime4k_install_frame_publication(directory)
  files = %w[TextureHW.swift common/ResizableTextureProtocol.swift common/SafeResizableTexture.swift common/VideoOutput.swift]
  texture, protocol, safe, video = files.map { |f| File.read(File.join(directory, f)) }
  marker = 'AnimeWitcherPublishedFrameResultV1'
  count = [texture, protocol, safe, video].count { |s| s.include?(marker) }
  return if count == files.length
  raise 'partial frame-publication patch; restore locked media_kit_video' unless count.zero?

  texture = anime4k_replace_source_once(texture, 'render(size, forceRedraw: false, completion: completion)',
                          'render(size, forceRedraw: false) { _ in completion() }')
  # Change only the force-aware render overloads. The plain render API still
  # accepts its original completion, and callers may ignore the result.
  texture = anime4k_pacing_replace_pattern_once(texture, /^  \/\/ AnimeWitcherAnime4KPausedRedraw\n.*?(?=^  static private func getProcAddress)/m,
                                               'TextureHW publication result') do |match|
    body = match[0]
    raise 'unexpected TextureHW completion signatures' unless body.scan('completion: @escaping () -> Void').length == 1
    raise 'unexpected TextureHW completion sites' unless body.scan('completion()').length == 7

    body = body.sub('// AnimeWitcherAnime4KPausedRedraw', "// AnimeWitcherAnime4KPausedRedraw\n  // #{marker}")
    body = body.gsub('completion: @escaping () -> Void', 'completion: @escaping (Bool) -> Void')
    body = body.gsub('completion()', 'completion(false)')
    body = anime4k_replace_source_once(body, "strongSelf.textureContexts.pushAsReady(textureContext!, output: enhanced)\n          completion(false)",
                         "strongSelf.textureContexts.pushAsReady(textureContext!, output: enhanced)\n          completion(true)")
    anime4k_replace_source_once(body, "\n    textureContexts.pushAsReady(textureContext!)\n    completion(false)",
                  "\n    textureContexts.pushAsReady(textureContext!)\n    completion(true)")
  end

  signature = 'func render(_ size: CGSize, forceRedraw: Bool, completion: @escaping () -> Void)'
  result_signature = signature.sub('() -> Void', '(Bool) -> Void')
  protocol = anime4k_replace_source_once(protocol, "  #{signature}\n", "  // #{marker}: true only if a frame was published.\n  #{result_signature}\n")
  protocol = anime4k_replace_source_once(protocol, "  #{signature} {\n    render(size, completion: completion)\n  }",
                           "  #{result_signature} {\n    render(size, completion: { completion(true) })\n  }")
  safe = anime4k_replace_source_once(safe, "  public #{signature} {", "  // #{marker}\n  public #{result_signature} {")
  video = anime4k_replace_source_once(video, 'texture.render(size, forceRedraw: forceAnime4kRedraw) { [weak self] in',
                        'texture.render(size, forceRedraw: forceAnime4kRedraw) { [weak self] published in')
  video = anime4k_pacing_replace_pattern_once(video, /^        DispatchQueue\.main\.async \{\n          that\.registry\.textureFrameAvailable\(that\.textureId\)\n        \}$/,
                                             'VideoOutput publish notification') do |match|
    "        // #{marker}\n        if published {\n#{match[0].lines.map { |line| "  #{line}" }.join}\n        }"
  end

  [texture, protocol, safe, video].zip(files).each { |src, f| File.write(File.join(directory, f), src) }
end

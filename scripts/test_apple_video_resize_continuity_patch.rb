# frozen_string_literal: true

require_relative 'apple_video_resize_continuity_patch'

def verify_apple_video_resize_continuity(options, platform:, swiftc:, work:)
  patch_apple_video_resize_continuity(**options)
  directory = anime4k_media_kit_plugin_dir(**options)
  safe_path = File.join(directory, 'common/SafeResizableTexture.swift')
  video_path = File.join(directory, 'common/VideoOutput.swift')
  safe, video = [safe_path, video_path].map { |file| File.read(file) }
  patch_apple_video_resize_continuity(**options)
  raise 'Apple resize patch is not idempotent' unless [safe, video] == [safe_path, video_path].map { |f| File.read(f) }

  replacements = {
    'SAFE' => safe[/^public class SafeResizableTexture:.*\z/m],
    'UPDATE' => video[/^  private func _updateCallback\(forceAnime4kRedraw:.*?(?=^[ \t]+private func videoSize)/m],
    'SET_SIZE' => video[/^  public func setSize\(width:.*?^  \}/m],
  }
  update = replacements.fetch('UPDATE')
  raise 'surface resize advertised before actual publication' unless
    update.index('texture.resize(size)') < update.index('texture.render(size, forceRedraw: redraw)') &&
    update.index('if published {') < update.index('that.textureUpdateCallback(id, size)') &&
    update.scan('textureUpdateCallback').length == 1 && update.include?('guard id >= 0 else { return }')
  raise 'worker updates advertised size before a frame' unless update.include?('if published { that.publishedSize = size }')
  raise 'no native fallback across resize' unless safe.include?('return Unmanaged.passRetained(frame)') &&
    safe.include?('resizeFrame = frame.takeRetainedValue()') &&
    safe.index('resizeFrame = frame.takeRetainedValue()') < safe.index('child.resize(size)')
  raise 'software can acknowledge an empty replacement' unless safe.include?('guard let frame = child.copyPixelBuffer() else { return false }')
  raise 'paused resize cannot present without another source frame' unless
    replacements.fetch('SET_SIZE').include?('self._updateCallback(forceAnime4kRedraw: true)')

  unless swiftc.empty?
    fixture = File.read(File.join(__dir__, 'fixtures', 'apple_video_resize_continuity.swift'))
    replacements.each do |name, source|
      raise "missing generated video resize #{name}" unless source
      fixture = fixture.sub("// INSERT_#{name}") { source }
    end
    src = File.join(work, "AppleResizeContinuity-#{platform}.swift")
    bin = File.join(work, "apple-resize-witness-#{platform}")
    File.write(src, fixture)
    abort 'could not compile generated Apple resize witness' unless system(swiftc, '-parse-as-library', src, '-o', bin)
    abort 'generated Apple resize witness failed' unless system(bin)
  end

  puts "PASS #{platform}: locked resize handoff, paused redraw and idempotence#{swiftc.empty? ? ' (Swift runtime witness unavailable)' : ''}"
end

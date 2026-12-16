# frozen_string_literal: true

require_relative 'anime4k_media_kit_patch'

# Add an explicit intent to the locked MediaKit channel. Source metadata still
# sizes an unclaimed output, but it cannot override an app-owned physical target.
def patch_apple_video_presentation_size(plugin_root:, platform:)
  directory = anime4k_media_kit_plugin_dir(plugin_root: plugin_root, platform: platform)
  files = %w[common/MediaKitVideoPlugin.swift common/VideoOutputManager.swift common/VideoOutput.swift]
  plugin, manager, output = files.map { |f| File.read(File.join(directory, f)) }
  marker = 'AnimeWitcherPresentationSizeV1'
  count = [plugin, manager, output].count { |s| s.include?(marker) }
  return if count == files.length
  raise 'partial Apple presentation-size patch' unless count.zero?

  plugin = anime4k_replace_source_once(plugin, <<~'SWIFT'.gsub(/^/, '    ').chomp, <<~'SWIFT'.gsub(/^/, '    ').chomp)
    self.videoOutputManager.setSize(
      handle: handle!,
      width: width,
      height: height
    )
  SWIFT
    // AnimeWitcherPresentationSizeV1
    self.videoOutputManager.setSize(
      handle: handle!,
      width: width,
      height: height,
      presentation: args?["animeWitcherPresentationSize"] as? Bool ?? false
    )
  SWIFT
  manager = anime4k_replace_source_once(
    manager, '    height: Int64?',
    "    height: Int64?,\n    presentation: Bool = false // #{marker}"
  )
  manager = anime4k_replace_source_once(manager, <<~'SWIFT'.gsub(/^/, '    ').chomp, <<~'SWIFT'.gsub(/^/, '    ').chomp)
    videoOutput!.setSize(
      width: width,
      height: height
    )
  SWIFT
    videoOutput!.setSize(
      width: width,
      height: height,
      presentation: presentation
    )
  SWIFT
  output = anime4k_replace_source_once(output, '  private var height: Int64?', <<~'SWIFT'.gsub(/^/, '  ').chomp)
    private var height: Int64?
    // AnimeWitcherPresentationSizeV1: owned and mutated on the existing worker.
    private var hasPresentationSize = false
  SWIFT
  output = anime4k_replace_source_once(output, <<~'SWIFT'.gsub(/^/, '  ').chomp, <<~'SWIFT'.gsub(/^/, '  ').chomp)
    public func setSize(width: Int64?, height: Int64?) {
      worker.enqueue {
        self.width = width
        self.height = height
      }
    }
  SWIFT
    public func setSize(width: Int64?, height: Int64?, presentation: Bool = false) {
      worker.enqueue {
        if presentation {
          guard let width = width, let height = height, width > 0, height > 0 else { return }
          self.hasPresentationSize = true
        } else if self.hasPresentationSize {
          return
        }
        self.width = width
        self.height = height
      }
    }
  SWIFT
  files.zip([plugin, manager, output]).each { |name, source| File.write(File.join(directory, name), source) }
end

# frozen_string_literal: true

require 'fileutils'

# Flutter has already declared its pod path through .symlinks/plugins. Keep that
# path stable for CocoaPods, but give the existing app-specific Swift patches a
# fresh build-only copy to edit instead of mutating the checked-in dependency.
def stage_background_downloader_ios_build_copy(ios_root)
  plugin_link = File.join(ios_root, '.symlinks/plugins/background_downloader')
  source = File.realpath(File.join(ios_root, '../packages/background_downloader'))
  raise 'Unexpected background_downloader CocoaPods source' unless File.symlink?(plugin_link) &&
    File.realpath(plugin_link) == source

  generated = File.join(ios_root, '.symlinks/generated/background_downloader')
  # Flutter's pod helper recreates .symlinks before calling this method.
  raise 'Unexpected existing background_downloader build copy' if File.exist?(generated) || File.symlink?(generated)

  FileUtils.mkdir_p(generated)
  FileUtils.cp_r(File.join(source, 'ios'), generated)
  FileUtils.cp(File.join(source, 'pubspec.yaml'), generated)
  FileUtils.cp(File.join(source, 'LICENSE'), generated)
  File.unlink(plugin_link)
  File.symlink(File.join('..', 'generated', 'background_downloader'), plugin_link)
  File.realpath(plugin_link)
end

# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'
require_relative '../ios/downloader_chunk_updates_patch'
require_relative '../ios/downloader_compatibility_version'
require_relative '../ios/downloader_continued_session_patch'
require_relative '../ios/downloader_resume_patch'

# Usage: ruby scripts/test_downloader_ios_patch_compatibility.rb <unmodified pub.dev package root>
upstream = ARGV.fetch(0)
swift_subdir = 'ios/background_downloader/Sources/background_downloader'
marker = 'AnimeWitcherBackgroundDownloaderChunkUpdate'

def assert(condition, message)
  raise message unless condition
end

Dir.mktmpdir('animewitcher-downloader-contract-') do |tmp|
  FileUtils.cp_r(File.join(upstream, '.'), tmp)
  dir = File.join(tmp, swift_subdir)
  patch = lambda do
    write_downloader_compatibility_version(tmp)
    patch_background_downloader_continued_session(tmp)
    patch_background_downloader_resumable_failures(dir)
    patch_background_downloader_chunk_updates(dir)
  end
  snapshot = -> { Dir[File.join(dir, '*.swift')].sort.map { |path| Digest::SHA256.file(path).hexdigest } }

  patch.call
  first = snapshot.call
  patch.call
  assert(snapshot.call == first, 'all native patches must be idempotent')
  assert(File.read(File.join(dir, 'AnimeWitcherCompatibility.swift')).include?('"9.8.1"'),
         'actual downloader version was not propagated to the native compatibility symbol')
  assert(File.read(File.join(dir, 'ParallelDownloader.swift')).scan(marker).size == 2,
         'both status and progress notifications must remain installed')
  assert(File.read(File.join(dir, 'TransferDispatcher.swift')).include?('session(forTaskId: task.taskId)'),
         'lease-bound session selection was not installed')
  assert(File.read(File.join(dir, 'TransferDispatcher.swift')).include?('AnimeWitcherDownloadSessions.allTasks()'),
         'coordinator inventory must see lease-bound tasks')
  delegate = File.read(File.join(dir, 'UrlSessionDelegate.swift'))
  assert(delegate.scan('AnimeWitcherDownloadSessions.allTasks()').size == 3,
         'delegate inventory must see lease-bound tasks')
  assert(delegate.include?('notifySessionTaskCompleted(sessionTaskKey: sessionTaskKey)'),
         'delegate cancellation event must be session-qualified')
  assert(File.read(File.join(dir, 'ActiveTransferRegistry.swift')).include?('[AnimeWitcherSessionTaskKey: [() -> Void]]()'),
         'cancellation waiters must be isolated by native session')
  assert(File.read(File.join(dir, 'TaskCoordinator+Lifecycle.swift')).include?('state: .failedResumable,'),
         'package continues to own resumable failures')

  # An upstream drift must be reported before a partial patch is written.
  file = File.join(dir, 'ParallelDownloader.swift')
  pristine = File.read(File.join(upstream, swift_subdir, 'ParallelDownloader.swift'))
  drifted = pristine.sub('if let newStatusUpdate = newStatusUpdate', 'if let newStatusUpdate = newStatusChanged')
  assert(pristine != drifted, 'test did not perturb the intended anchor')
  File.write(file, drifted)
  begin
    patch_background_downloader_chunk_updates(dir)
    raise 'drifted package silently accepted'
  rescue RuntimeError => e
    assert(e.message.include?('telemetry marker changed'), e.message)
    assert(File.read(file) == drifted, 'drifted package was partially patched')
  end
end

puts 'background_downloader iOS 9.8.1 patch contract passed'

# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'tmpdir'
require_relative '../ios/downloader_build_copy'
require_relative '../ios/downloader_chunk_updates_patch'
require_relative '../ios/downloader_compatibility_version'
require_relative '../ios/downloader_continued_session_patch'
require_relative '../ios/downloader_range_resume_patch'
require_relative '../ios/downloader_resume_patch'

# Usage: ruby scripts/test_downloader_ios_patch_compatibility.rb <unmodified pub.dev package root>
upstream = ARGV.fetch(0)
swift_subdir = 'ios/background_downloader/Sources/background_downloader'
marker = 'AnimeWitcherBackgroundDownloaderChunkUpdate'

def assert(condition, message)
  raise message unless condition
end

# Model Flutter's generated symlink twice. Build-time patching must neither
# alter the checked-in vendor nor leave a path that CocoaPods cannot resolve.
Dir.mktmpdir('animewitcher-downloader-build-copy-') do |tmp|
  # macOS temp paths may use /var although realpath returns /private/var.
  # Exercise the same lexical/canonical difference on every test runner.
  physical_root = File.join(tmp, 'checkout')
  FileUtils.mkdir_p(physical_root)
  root = File.join(tmp, 'checkout-alias')
  File.symlink(physical_root, root)
  vendor = File.join(root, 'packages/background_downloader')
  ios_root = File.join(root, 'ios')
  FileUtils.mkdir_p(vendor)
  FileUtils.cp_r(File.join(upstream, '.'), vendor)
  vendor_snapshot = lambda do
    Dir.glob(File.join(vendor, 'ios', '**', '*'), File::FNM_DOTMATCH)
      .select { |path| File.file?(path) }
      .sort
      .map { |path| [path, Digest::SHA256.file(path).hexdigest] }
  end
  original_snapshot = vendor_snapshot.call
  2.times do
    symlinks = File.join(ios_root, '.symlinks')
    FileUtils.rm_rf(symlinks) # Flutter's pinned podhelper does this on each installation.
    parent = File.join(symlinks, 'plugins')
    FileUtils.mkdir_p(parent)
    link = File.join(parent, 'background_downloader')
    File.symlink(vendor, link)
    build_copy = stage_background_downloader_ios_build_copy(ios_root)
    expected_copy = File.join(File.realpath(symlinks), 'generated', 'background_downloader')
    assert(build_copy == expected_copy && File.realpath(link) == expected_copy,
           'CocoaPods must resolve its declared pod path to generated sources')
    write_downloader_compatibility_version(build_copy)
    patch_background_downloader_continued_session(build_copy)
    patch_background_downloader_range_resume(build_copy)
    patch_background_downloader_chunk_updates(File.join(build_copy, swift_subdir))
    patch_background_downloader_resumable_failures(File.join(build_copy, swift_subdir))
    assert(vendor_snapshot.call == original_snapshot,
           'pod patch mutated the pinned package checkout')
    assert(!File.exist?(File.join(vendor, swift_subdir, 'AnimeWitcherCompatibility.swift')),
           'generated compatibility metadata leaked into vendor')
    assert(!File.exist?(File.join(vendor, swift_subdir, 'AnimeWitcherRangeResumeFence.swift')),
           'generated range resume fence leaked into vendor')
    assert(!File.exist?(File.join(vendor, swift_subdir, 'AnimeWitcherRangeResumeProvenance.swift')),
           'generated range resume provenance leaked into vendor')
  end
end

Dir.mktmpdir('animewitcher-downloader-contract-') do |tmp|
  FileUtils.cp_r(File.join(upstream, '.'), tmp)
  dir = File.join(tmp, swift_subdir)
  patch = lambda do
    write_downloader_compatibility_version(tmp)
    patch_background_downloader_continued_session(tmp)
    patch_background_downloader_range_resume(tmp)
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
  assert(delegate.scan('responseHeaders: retryHeaders.isEmpty ? nil : retryHeaders').size == 1,
         'failure status observer must receive bounded retry metadata exactly once')
  assert(File.read(File.join(dir, 'ActiveTransferRegistry.swift')).include?('[AnimeWitcherSessionTaskKey: [() -> Void]]()'),
         'cancellation waiters must be isolated by native session')
  assert(File.read(File.join(dir, 'TaskCoordinator+Lifecycle.swift')).include?('state: .failedResumable,'),
         'package continues to own resumable failures')
  assert(File.read(File.join(dir, 'BDPlugin.swift')).scan('case "resumeAnimeWitcherRangeCheckpoint":').size == 1,
         'range checkpoint resume method route was not installed')
  assert(File.read(File.join(dir, 'TaskCoordinator.swift')).scan('func resumeAnimeWitcherRange(').size == 1,
         'range checkpoint coordinator method was not installed')
  assert(File.read(File.join(dir, 'TaskStore.swift')).scan('func compareAndReplaceRangeRow(').size == 1,
         'range checkpoint compare-and-replace method was not installed')
  assert(File.exist?(File.join(dir, 'AnimeWitcherRangeResumeFence.swift')),
         'range checkpoint fence helper was not installed')
  helper = File.join(dir, 'AnimeWitcherRangeResumeProvenance.swift')
  proof_source = File.read(File.expand_path('../ios/downloader_range_resume_provenance.swift', __dir__))
  assert(File.read(helper) == proof_source &&
          proof_source.scan('static func animeWitcherValidatedResumedRange(').size == 1,
         'exact resumed-transport proof must be present when CocoaPods enumerates sources')
  assert(File.read(File.join(dir, 'TaskCoordinator.swift')).scan('taskStore.consumeRangeResume(').size == 2,
         'ownership/provenance exchange and rollback must both be installed once')
  assert(File.read(File.join(dir, 'NativeStore.swift')).scan('CREATE TABLE IF NOT EXISTS aw_range_resume_proofs').size == 1,
         'private additive proof storage must install once')
  controls = File.read(File.join(dir, 'TaskCoordinator+Controls.swift'))
  assert(controls.scan('taskStore.fenceRangePause(').size == 1 &&
          controls.scan('taskStore.settleRangePause(').size == 1,
         'concrete pause fence and its settled proof must each install once')
  assert(File.read(File.join(dir, 'TransferDispatcher.swift')).scan('AnimeWitcherRangeResumeProvenance.didCreate(').size == 1 &&
          delegate.scan('AnimeWitcherRangeResumeProvenance.observeOffset(').size == 1 &&
          delegate.scan('AnimeWitcherRangeResumeProvenance.revokeForRedirect(').size == 1,
         'concrete native dispatch, resume-offset and redirect proof hooks must each install once')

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

  # A changed native failure branch must never be patched approximately.
  file = File.join(dir, 'UrlSessionDelegate.swift')
  pristine = File.read(File.join(upstream, swift_subdir, 'UrlSessionDelegate.swift'))
  drifted = pristine.sub('if !(200...206).contains(response.statusCode) {', 'if !(200...299).contains(response.statusCode) {')
  assert(pristine != drifted, 'test did not perturb the HTTP failure branch')
  File.write(file, drifted)
  begin
    patch_background_downloader_resumable_failures(dir)
    raise 'drifted failure branch silently accepted'
  rescue RuntimeError => e
    assert(e.message.include?('HTTP failure retry forwarding changed'), e.message)
    assert(File.read(file) == drifted, 'drifted delegate was partially patched')
  end

  # A drifted range-resume coordinator seam must never be partially patched.
  file = File.join(dir, 'TaskCoordinator.swift')
  pristine = File.read(File.join(upstream, swift_subdir, 'TaskCoordinator.swift'))
  drifted = pristine.sub('func configureHoldingQueue(', 'func configureHoldingQueueRenamed(')
  assert(pristine != drifted, 'test did not perturb the range resume seam')
  File.write(file, drifted)
  begin
    patch_background_downloader_range_resume(tmp)
    raise 'drifted range resume seam silently accepted'
  rescue RuntimeError => e
    assert(e.message.include?('range resume checkpoint seam changed'), e.message)
    assert(File.read(file) == drifted, 'drifted coordinator was partially patched')
  end
end

# This is a late seam: earlier candidate replacements must all remain in
# memory if the actual offset callback cannot be wired exactly.
Dir.mktmpdir('animewitcher-downloader-provenance-drift-') do |tmp|
  FileUtils.cp_r(File.join(upstream, '.'), tmp)
  dir = File.join(tmp, swift_subdir)
  delegate = File.join(dir, 'UrlSessionDelegate.swift')
  original = File.read(delegate)
  drifted = original.sub('didWriteData bytesWritten:', 'didWriteDataChanged bytesWritten:')
  assert(original != drifted, 'test did not perturb the native offset-adjacent delegate anchor')
  File.write(delegate, drifted)
  snapshot = -> { Dir[File.join(dir, '*.swift')].sort.to_h { |path| [path, Digest::SHA256.file(path).hexdigest] } }
  genuine_before = snapshot.call
  begin
    patch_background_downloader_range_resume(tmp)
    raise 'drifted transport provenance seam silently accepted'
  rescue RuntimeError => e
    assert(e.message.include?('UrlSessionDelegate.swift range resume checkpoint seam changed'), e.message)
    assert(snapshot.call == genuine_before, 'drifted provenance seam wrote a partial patch')
  end
end

puts 'background_downloader iOS 9.8.1 patch contract passed'

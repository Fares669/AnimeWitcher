# frozen_string_literal: true

# 9.8.1 keeps resume data in native SQLite and its coordinator owns retries.
# Do not intercept errors to simulate a Dart-owned paused state, which would
# bypass generation fencing/retry policy. Keep a fail-closed source contract.
def patch_background_downloader_resumable_failures(plugin_dir)
  delegate = File.read(File.join(plugin_dir, 'UrlSessionDelegate.swift'))
  lifecycle = File.read(File.join(plugin_dir, 'TaskCoordinator+Lifecycle.swift'))
  controls = File.read(File.join(plugin_dir, 'TaskCoordinator+Controls.swift'))
  expected = [
    [delegate, 'let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data', 1],
    [lifecycle, 'let keepResumable = status == .failed && existingResumeJson != nil', 1],
    [lifecycle, 'state: .failedResumable,', 1],
    [controls, 'func getResumeData(taskId: String) -> ResumeData?', 1],
    [controls, 'if getResumeData(taskId: taskId) != nil {', 1]
  ]
  unless expected.all? { |source, marker, count| source.scan(marker).length == count }
    raise 'background_downloader native resume contract changed; re-audit the pinned version'
  end
end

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
  patch_background_downloader_http_retry_metadata(plugin_dir)
end

# Patch only the exact pinned HTTP failure branch in the disposable CocoaPods
# build copy; the vendored iOS source and its integrity hash remain upstream.
def patch_background_downloader_http_retry_metadata(plugin_dir)
  path = File.join(plugin_dir, 'UrlSessionDelegate.swift')
  source = File.read(path)
  original = <<'SWIFT'
        if !(200...206).contains(response.statusCode) {
            os_log("TaskId %@ returned response code %d", log: log, type: .info, task.taskId, response.statusCode)
            let responseBody = readFile(url: location, maxBytes: UrlSessionDelegate.maxErrorBodyBytes)
            let exception = TaskException(
                type: .httpResponse,
                httpResponseCode: response.statusCode,
                description: responseBody?.isEmpty == false ? responseBody! : HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
            TaskCoordinator.shared.completeTransferSync(
                task: task,
                generation: gen,
                status: .failed,
                taskException: exception,
                notificationConfigJson: notificationConfigJson
            )
            return
        }
SWIFT
  patched = <<'SWIFT'
        if !(200...206).contains(response.statusCode) {
            os_log("TaskId %@ returned response code %d", log: log, type: .info, task.taskId, response.statusCode)
            let responseBody = readFile(url: location, maxBytes: UrlSessionDelegate.maxErrorBodyBytes)
            let exception = TaskException(
                type: .httpResponse,
                httpResponseCode: response.statusCode,
                description: responseBody?.isEmpty == false ? responseBody! : HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
            // Failed status messages omit headers on the Flutter wire. Preserve
            // only the bounded retry scheduling metadata for the synchronous
            // native status observer, not cookies or other response headers.
            let retryableHTTPStatus = response.statusCode == 408 ||
                response.statusCode == 425 || response.statusCode == 429 ||
                (500...599).contains(response.statusCode)
            var retryHeaders: [AnyHashable: Any] = [:]
            if retryableHTTPStatus,
               let retryAfter = response.value(forHTTPHeaderField: "Retry-After"),
               !retryAfter.isEmpty, retryAfter.utf8.count <= 128 {
                retryHeaders["Retry-After"] = retryAfter
                if let date = response.value(forHTTPHeaderField: "Date"),
                   !date.isEmpty, date.utf8.count <= 128 {
                    retryHeaders["Date"] = date
                }
            }
            TaskCoordinator.shared.completeTransferSync(
                task: task,
                generation: gen,
                status: .failed,
                taskException: exception,
                responseHeaders: retryHeaders.isEmpty ? nil : retryHeaders,
                responseStatusCode: response.statusCode,
                notificationConfigJson: notificationConfigJson
            )
            return
        }
SWIFT
  return if source.scan(patched).length == 1 && !source.include?(original)

  unless source.scan(original).length == 1 && !source.include?('var retryHeaders: [AnyHashable: Any] = [:]')
    raise 'background_downloader HTTP failure retry forwarding changed; re-audit the pinned version'
  end
  File.write(path, source.sub(original, patched))
end

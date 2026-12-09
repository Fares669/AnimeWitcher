# frozen_string_literal: true

# background_downloader 9.6.8 moved the chunk lookup under stateLock. Keep the
# lookup inside the package lock and emit notifications only after releasing it.
def patch_background_downloader_chunk_updates(plugin_dir)
  path = File.join(plugin_dir, 'ParallelDownloader.swift')
  source = File.read(path)
  marker = 'AnimeWitcherBackgroundDownloaderChunkUpdate'
  marker_count = source.scan(marker).length
  return if marker_count == 2

  raise 'background_downloader chunk telemetry patch partially installed' unless marker_count.zero?

  replacement = lambda do |needle, text|
    unless source.scan(needle).length == 1
      raise 'background_downloader chunk telemetry marker changed; re-audit the pinned version'
    end

    source.sub!(needle, text)
  end

  status_lookup = <<~'SWIFT'.lines.map { |line| "    #{line}" }.join.chomp
    func chunkStatusUpdate(chunkTaskId: String, status: TaskStatus, taskException: TaskException?, responseBody: String?) {
        let shouldRetry: (chunk: Chunk, waitTimeSeconds: Int)? = stateLock.withLock {
            guard !isFinished, let chunk = chunks.first(where: { $0.task.taskId == chunkTaskId }) else {
                return nil
            }
  SWIFT
  replacement.call(status_lookup, status_lookup
    .sub('        let shouldRetry:', "        var animeWitcherObservedChunk = false\n        let shouldRetry:") +
    "\n            animeWitcherObservedChunk = true")

  status_notification = <<~'SWIFT'.lines.map { |line| "        #{line}" }.join
    if animeWitcherObservedChunk {
        NotificationCenter.default.post(
            name: Notification.Name("AnimeWitcherBackgroundDownloaderChunkUpdate"),
            object: nil,
            userInfo: [
                "parentTaskId": parentTask.taskId,
                "chunkTaskId": chunkTaskId,
                "status": status.rawValue
            ]
        )
    }
  SWIFT
  status_delivery = '        if let retry = shouldRetry {'
  replacement.call(status_delivery, status_notification + status_delivery)

  progress_lookup = <<~'SWIFT'.lines.map { |line| "    #{line}" }.join.chomp
    func chunkProgressUpdate(chunkTaskId: String, progress: Double) {
        let update: (parentProgress: Double, contentLength: Int64)? = stateLock.withLock {
            guard !isFinished, let chunk = chunks.first(where: { $0.task.taskId == chunkTaskId }) else {
                return nil // chunk is not part of this parent task
            }
  SWIFT
  replacement.call(progress_lookup, progress_lookup
    .sub('        let update:', "        var animeWitcherObservedChunk = false\n        let update:") +
    "\n            animeWitcherObservedChunk = true")

  progress_notification = <<~'SWIFT'.lines.map { |line| "        #{line}" }.join
    if animeWitcherObservedChunk && progress >= 0 && progress <= 1 {
        NotificationCenter.default.post(
            name: Notification.Name("AnimeWitcherBackgroundDownloaderChunkUpdate"),
            object: nil,
            userInfo: [
                "parentTaskId": parentTask.taskId,
                "chunkTaskId": chunkTaskId,
                "progress": progress
            ]
        )
    }
  SWIFT
  progress_delivery = "        if let update = update {\n            let totalBytesDone = Int64(update.parentProgress"
  replacement.call(progress_delivery, progress_notification + progress_delivery)

  File.write(path, source)
end

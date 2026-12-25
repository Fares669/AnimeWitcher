package com.bbflight.background_downloader

import android.content.Context
import android.system.Os
import android.system.OsConstants
import kotlinx.serialization.decodeFromString

/** A stored blob alone is not a pause: running children still carry the
 * previous run's offset in their input row until their current writer exits. */
internal fun settledAndroidChunkCheckpoint(
    chunk: Chunk,
    row: StoredTaskRow?,
    writerActive: Boolean,
    validateExtent: (String, Long) -> Boolean
): ResumeData? {
    if (writerActive || row == null ||
        row.state !in setOf(TaskState.paused, TaskState.failedResumable) ||
        row.canResume != true || row.taskId != chunk.task.taskId ||
        row.parentTaskId != chunk.task.chunkParentId()
    ) return null
    val request = runCatching { bdJson.decodeFromString<Task>(row.taskJson) }.getOrNull() ?: return null
    val checkpoint = TaskCoordinator.decodeResumeData(row.resumeDataJson) ?: return null
    if (!sameAndroidParallelRequest(request, chunk.task) ||
        !sameAndroidParallelRequest(checkpoint.task, chunk.task)
    ) return null
    val bytes = checkpoint.requiredStartByte
    val pinned = androidChunkMetadata(chunk.task)?.representationETag
    if (bytes > 0L && pinned != null && checkpoint.eTag != pinned) return null
    if (chunk.fromByte < 0L || chunk.toByte < chunk.fromByte || bytes < 0L ||
        bytes > chunk.toByte - chunk.fromByte
    ) return null
    return checkpoint.takeIf {
        if (bytes == 0L && checkpoint.data.isEmpty()) {
            // Checkpoint explicitly created after quiescence and before any
            // payload was received. A fresh range here loses no bytes.
            checkpoint.eTag == null
        } else {
            checkpoint.data.isNotEmpty() && validateExtent(checkpoint.data, bytes)
        }
    }
}

internal fun sameAndroidParallelRequest(actual: Task, expected: Task): Boolean =
    actual.taskId == expected.taskId &&
        actual.taskType == expected.taskType &&
        actual.group == expected.group &&
        actual.metaData == expected.metaData &&
        actual.url == expected.url &&
        actual.urls == expected.urls &&
        actual.httpRequestMethod == expected.httpRequestMethod &&
        actual.post == expected.post &&
        actual.headers == expected.headers &&
        actual.filename == expected.filename &&
        actual.directory == expected.directory &&
        actual.baseDirectory == expected.baseDirectory

internal enum class AndroidChunkPauseDisposition { waiting, ready, recovery }

internal fun androidChunkPauseDisposition(
    chunk: Chunk,
    row: StoredTaskRow?,
    writerActive: Boolean,
    validateExtent: (String, Long) -> Boolean
): AndroidChunkPauseDisposition {
    if (chunk.status == TaskStatus.complete) return AndroidChunkPauseDisposition.ready
    if (writerActive || row?.state in TaskStoreConstants.activeStates) return AndroidChunkPauseDisposition.waiting
    return if (settledAndroidChunkCheckpoint(chunk, row, false, validateExtent) != null)
        AndroidChunkPauseDisposition.ready else AndroidChunkPauseDisposition.recovery
}

internal fun readAndroidChunkPauseDisposition(context: Context, chunk: Chunk): AndroidChunkPauseDisposition {
    val row = TaskStoreProvider.getInstance(context.applicationContext).getTask(chunk.task.taskId)
    return androidChunkPauseDisposition(chunk, row,
        ActiveTransferRegistry.isActive(chunk.task.taskId), ::hasExactAndroidChunkExtent)
}

internal fun readSettledAndroidChunkCheckpoint(context: Context, chunk: Chunk): ResumeData? {
    val row = TaskStoreProvider.getInstance(context.applicationContext).getTask(chunk.task.taskId)
    return settledAndroidChunkCheckpoint(
        chunk, row, ActiveTransferRegistry.isActive(chunk.task.taskId), ::hasExactAndroidChunkExtent
    )
}

internal fun hasExactAndroidChunkExtent(path: String, bytes: Long): Boolean =
    runCatching {
        val stamp = Os.lstat(path)
        OsConstants.S_ISREG(stamp.st_mode) && stamp.st_size == bytes
    }.getOrDefault(false)

internal fun hasSettledAndroidParallelResume(
    context: Context,
    expected: Task,
    checkpoint: ResumeData
): Boolean {
    if (!sameAndroidParallelRequest(checkpoint.task, expected)) return false
    val chunks = runCatching { bdJson.decodeFromString<List<Chunk>>(checkpoint.data) }.getOrNull()
        ?: return false
    if (chunks.isEmpty() || chunks.map { it.task.taskId }.toSet().size != chunks.size) return false
    // Never infer a common representation for legacy completed siblings
    // that lack proof when part of that layout still needs network data.
    val allComplete = chunks.all { it.status == TaskStatus.complete }
    val pinned = chunks.mapNotNull { androidChunkMetadata(it.task)?.let { meta ->
        val tag = strongAndroidRangeETag(meta.representationETag)
        val total = meta.expectedTotalBytes
        if (tag != null && total != null) tag to total else null
    } }
    if ((!allComplete || pinned.isNotEmpty()) &&
        (pinned.size != chunks.size || pinned.toSet().size != 1 ||
            pinned.first().second != chunks.last().toByte + 1L)) return false
    var next = 0L
    for (chunk in chunks) {
        if (chunk.task.chunkParentId() != expected.taskId || chunk.fromByte != next ||
            chunk.toByte < next || chunk.toByte == Long.MAX_VALUE) return false
        next = chunk.toByte + 1L
        val ready = if (chunk.status == TaskStatus.complete) {
            runCatching {
                hasExactAndroidChunkExtent(
                    chunk.task.filePath(context.applicationContext),
                    next - chunk.fromByte
                )
            }.getOrDefault(false)
        } else readSettledAndroidChunkCheckpoint(context, chunk) != null
        if (!ready) return false
    }
    return true
}

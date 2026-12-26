package com.bbflight.background_downloader

import android.content.Context
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import kotlinx.serialization.decodeFromString
import java.io.File

private val settledDiscardStates = setOf(TaskState.paused, TaskState.failedResumable)
private val nativeTempName = Regex("com\\.bbflight\\.background_downloader-?[0-9]+")
private val nativePartName = Regex("com\\.bbflight\\.background_downloader\\.-?[0-9]+")

internal data class AndroidDiscardFileStamp(val device: Long, val inode: Long, val bytes: Long)
internal sealed interface AndroidDiscardFileProbe {
    data object missing : AndroidDiscardFileProbe
    data object unsafe : AndroidDiscardFileProbe
    data class regular(val stamp: AndroidDiscardFileStamp) : AndroidDiscardFileProbe
}
internal sealed interface AndroidSettledDiscard {
    data object notApplicable : AndroidSettledDiscard
    data object blocked : AndroidSettledDiscard
    data class removed(val root: StoredTaskRow?, val children: List<StoredTaskRow>) : AndroidSettledDiscard
}

internal fun exactStoredTask(row: StoredTaskRow): Task? =
    runCatching { bdJson.decodeFromString<Task>(row.taskJson) }.getOrNull()?.takeIf {
        it.taskId == row.taskId && it.group == row.group &&
            it.taskType == row.taskType && it.compositeParentId() == row.parentTaskId
    }

private fun exactChunks(row: StoredTaskRow, task: Task): List<Chunk>? {
    val raw = row.resumeDataJson ?: return emptyList()
    val checkpoint = TaskCoordinator.decodeResumeData(raw) ?: return null
    if (!sameAndroidParallelRequest(checkpoint.task, task)) return null
    return runCatching { bdJson.decodeFromString<List<Chunk>>(checkpoint.data) }.getOrNull()
}

/**
 * Explicit Delete/Restart of a settled Android native checkpoint. Caller holds
 * coordinatorMutex and the native transaction throughout the short validation,
 * inode-checked unlink and row removal. No generic failure/pause calls here.
 */
internal fun discardSettledAndroidCheckpoint(
    store: TaskStore,
    id: String,
    writerActive: (String) -> Boolean,
    resolvePartPath: (Task) -> String?,
    isAllowed: (String) -> Boolean,
    probe: (String) -> AndroidDiscardFileProbe,
    unlink: (String, AndroidDiscardFileStamp) -> Boolean
): AndroidSettledDiscard {
    val root = store.getTask(id)
    if (root != null && (root.parentTaskId != null || root.state !in settledDiscardStates ||
            root.taskType !in setOf("DownloadTask", "ParallelDownloadTask"))) return AndroidSettledDiscard.notApplicable
    val children = if (root == null || root.taskType == "ParallelDownloadTask")
        store.queryTasks(parentTaskId = id, includeChildren = true) else emptyList()
    if (root == null && children.isEmpty()) return AndroidSettledDiscard.notApplicable
    val rows = listOfNotNull(root) + children
    if (writerActive(id) || rows.any { it.state !in settledDiscardStates || writerActive(it.taskId) })
        return AndroidSettledDiscard.blocked

    val tasks = rows.associate { row -> row.taskId to (exactStoredTask(row) ?: return AndroidSettledDiscard.blocked) }
    if (children.any { tasks[it.taskId]?.chunkParentId() != id }) return AndroidSettledDiscard.blocked
    val owned = rows.mapTo(HashSet()) { it.taskId }
    val claims = linkedMapOf<String, Pair<String, AndroidDiscardFileStamp>>()
    val names = mutableMapOf<String, String>()
    fun claim(path: String, owner: String, pattern: Regex, expectedBytes: Long?): Boolean {
        val raw = File(path)
        if (!raw.isAbsolute || path.indexOf('\u0000') >= 0 ||
            path.split('/').any { it == "." || it == ".." } ||
            !pattern.matches(raw.name) || !isAllowed(path)) return false
        val canonical = runCatching { raw.canonicalPath }.getOrNull() ?: return false
        val other = names.putIfAbsent(canonical, owner)
        if (other != null && other != owner) return false
        return when (val file = probe(path)) {
            AndroidDiscardFileProbe.missing -> true
            AndroidDiscardFileProbe.unsafe -> false
            is AndroidDiscardFileProbe.regular -> {
                if (expectedBytes != null && expectedBytes != file.stamp.bytes) false
                else {
                    val prior = claims.putIfAbsent(canonical, path to file.stamp)
                    prior == null || prior.second == file.stamp
                }
            }
        }
    }

    for (row in rows) {
        val task = tasks.getValue(row.taskId)
        if (task.isParallelDownloadTask()) continue
        val saved = row.resumeDataJson?.let {
            val checkpoint = TaskCoordinator.decodeResumeData(it) ?: return AndroidSettledDiscard.blocked
            if (!sameAndroidParallelRequest(checkpoint.task, task)) return AndroidSettledDiscard.blocked
            checkpoint
        }
        val recorded = row.tempFilePath?.takeIf { it.isNotEmpty() }
        val legacy = saved?.data?.takeIf { it.isNotEmpty() }
        if (recorded != null && legacy != null && recorded != legacy) return AndroidSettledDiscard.blocked
        if (recorded != null) {
            // Native generation-owned path may contain extra rejected/uncredited bytes.
            if (!claim(recorded, row.taskId, nativeTempName, null)) return AndroidSettledDiscard.blocked
        } else if (legacy != null) {
            // Old checkpoints lack a separately recorded creation path. Only
            // the exact original request + reserved name + matching saved
            // extent can qualify as an owned legacy prefix.
            if (saved.requiredStartByte < 0L ||
                !claim(legacy, row.taskId, nativeTempName, saved.requiredStartByte)) return AndroidSettledDiscard.blocked
        }
    }

    val manifest = if (root?.taskType == "ParallelDownloadTask")
        exactChunks(root, tasks.getValue(id)) ?: return AndroidSettledDiscard.blocked else emptyList()
    if (manifest.map { it.task.taskId }.toSet().size != manifest.size) return AndroidSettledDiscard.blocked
    for (chunk in manifest) {
        val meta = androidChunkMetadata(chunk.task) ?: return AndroidSettledDiscard.blocked
        if (meta.parentTaskId != id || meta.from != chunk.fromByte || meta.to != chunk.toByte ||
            writerActive(chunk.task.taskId)) return AndroidSettledDiscard.blocked
        val child = tasks[chunk.task.taskId]
        if (child != null && !sameAndroidParallelRequest(child, chunk.task)) return AndroidSettledDiscard.blocked
        owned.add(chunk.task.taskId)
        val path = safeAndroidChunkPath(chunk.task, resolvePartPath) ?: return AndroidSettledDiscard.blocked
        if (!claim(path, chunk.task.taskId, nativePartName, meta.to - meta.from + 1L)) return AndroidSettledDiscard.blocked
    }
    // Detached children remain attributable by their exact native parent row.
    for (row in children) {
        val task = tasks.getValue(row.taskId)
        val meta = androidChunkMetadata(task) ?: return AndroidSettledDiscard.blocked
        val path = safeAndroidChunkPath(task, resolvePartPath) ?: return AndroidSettledDiscard.blocked
        if (!claim(path, row.taskId, nativePartName, meta.to - meta.from + 1L)) return AndroidSettledDiscard.blocked
    }

    fun aliasesOther(path: String?): Boolean = path?.takeIf { it.isNotEmpty() }?.let {
        runCatching { File(it).canonicalPath }.getOrNull() in names
    } == true
    // A named file referenced by another owner is never this task's discard.
    for (row in store.queryTasks(includeChildren = true)) {
        if (row.taskId in owned) continue
        if (aliasesOther(row.tempFilePath)) return AndroidSettledDiscard.blocked
        val task = exactStoredTask(row) ?: continue
        val checkpoint = TaskCoordinator.decodeResumeData(row.resumeDataJson)
        if (!task.isParallelDownloadTask() && aliasesOther(checkpoint?.data)) return AndroidSettledDiscard.blocked
        if (task.chunkParentId() != null && aliasesOther(resolvePartPath(task))) return AndroidSettledDiscard.blocked
        if (task.isParallelDownloadTask() && exactChunks(row, task).orEmpty().any {
                aliasesOther(resolvePartPath(it.task))
            }) return AndroidSettledDiscard.blocked
    }
    if (writerActive(id) || owned.any(writerActive)) return AndroidSettledDiscard.blocked
    for ((path, stamp) in claims.values) {
        if (!unlink(path, stamp)) return AndroidSettledDiscard.blocked
    }
    store.deleteTasksByIds(rows.map { it.taskId }, states = settledDiscardStates)
    return AndroidSettledDiscard.removed(root, children)
}

private fun safeAndroidChunkPath(task: Task, resolve: (Task) -> String?): String? =
    if (task.baseDirectory == BaseDirectory.applicationDocuments && task.directory.isEmpty() &&
        nativePartName.matches(task.filename)) resolve(task) else null

private fun probeNativeAndroidDiscardFile(path: String): AndroidDiscardFileProbe =
    try {
        val stat = Os.lstat(path)
        if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_nlink != 1L) AndroidDiscardFileProbe.unsafe
        else AndroidDiscardFileProbe.regular(AndroidDiscardFileStamp(stat.st_dev, stat.st_ino, stat.st_size))
    } catch (e: ErrnoException) {
        if (e.errno == OsConstants.ENOENT || e.errno == OsConstants.ENOTDIR)
            AndroidDiscardFileProbe.missing else AndroidDiscardFileProbe.unsafe
    } catch (_: Exception) { AndroidDiscardFileProbe.unsafe }

internal fun discardSettledAndroidCheckpoint(
    context: Context, store: TaskStore, id: String
): AndroidSettledDiscard = discardSettledAndroidCheckpoint(
    store, id, ActiveTransferRegistry::isActive,
    { task -> runCatching { task.filePath(context) }.getOrNull() },
    { path -> isAllowedTempFilePath(context, path) },
    ::probeNativeAndroidDiscardFile
) { path, stamp ->
    // No replacement, symlink or hard-link alias can be unlinked after proof.
    when (val current = probeNativeAndroidDiscardFile(path)) {
        AndroidDiscardFileProbe.missing -> true
        is AndroidDiscardFileProbe.regular -> current.stamp == stamp && runCatching { Os.remove(path) }.isSuccess
        AndroidDiscardFileProbe.unsafe -> false
    }
}

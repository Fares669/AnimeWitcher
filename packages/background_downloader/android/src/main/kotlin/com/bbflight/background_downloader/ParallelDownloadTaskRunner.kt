package com.bbflight.background_downloader

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.InternalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.encodeToString
import java.io.File
import java.io.IOException
import java.io.FileDescriptor
import java.net.HttpURLConnection
import kotlin.math.absoluteValue
import kotlin.math.min
import kotlin.random.Random

class ParallelDownloadTaskRunner(context: TaskJobContext) : TaskRunner(context) {

    private var parallelDownloadContentLength = -1L
    private var chunks: List<Chunk> = mutableListOf()
    private var chunksJsonString = ""
    private var parallelTaskStatusUpdateCompleter = CompletableDeferred<TaskStatus>()
    private var lastTaskStatus = TaskStatus.enqueued
    private val stateMutex = Mutex()

    // A conflated signal, not a byte queue: children only record status. Exactly one
    // worker-scoped IO coroutine copies completed, immutable files, in any order.
    private val assemblyUpdates = Channel<Unit>(Channel.CONFLATED)
    @Volatile private var stoppingAssembly = false
    private val publicationGate = Any()
    @Volatile private var checkpointRecoveryError: TaskException? = null
    private fun stopAssembly(): Boolean = synchronized(publicationGate) {
        if (parallelTaskStatusUpdateCompleter.isCompleted) false
        else { stoppingAssembly = true; true }
    }

    override fun determineIfResume(): Boolean {
        chunksJsonString = context.getInputString(keyResumeDataData) ?: ""
        return chunksJsonString.isNotEmpty()
    }

    override suspend fun connectAndProcess(connection: HttpURLConnection): TaskStatus {
        // Register this runner with BDPlugin so it can receive chunk updates
        BDPlugin.parallelDownloadTaskWorkers[task.taskId] = this 
        
        canRunInForeground = true
        runInForeground = notificationConfig?.running != null
        connection.requestMethod = "HEAD"
        try {
            return super.connectAndProcess(connection)
        } finally {
            synchronized(BDPlugin.parallelDownloadTaskWorkers) {
                if (BDPlugin.parallelDownloadTaskWorkers[task.taskId] === this)
                    BDPlugin.parallelDownloadTaskWorkers.remove(task.taskId)
            }
        }
    }

    override suspend fun process(
        connection: HttpURLConnection,
    ): TaskStatus {
        return withContext(Dispatchers.Default) {
            var enqueueJob: Job? = null
            var testerJob: Job? = null
            var assemblyJob: Job? = null
            try {
                assemblyJob = launch(Dispatchers.IO) { assembleCompletedParts() }
                enqueueJob = launch {
                    if (!isResume) {
                        // start the download by creating [Chunk]s and enqueuing chunk tasks
                        if (connection.responseCode in listOf(200, 201, 202, 203, 204, 205, 206)) {
                            // if no filename is set, get from headers or url, update task
                            if (!task.hasFilename()) {
                                task = task.withSuggestedFilenameFromResponseHeaders(
                                    context.appContext,
                                    connection.headerFields,
                                    unique = true
                                )
                                Log.d(
                                    TAG,
                                    "Suggested filename for taskId ${task.taskId}: ${task.filename}"
                                )
                            }
                            extractResponseHeaders(connection.headerFields)
                            responseStatusCode = connection.responseCode
                            extractContentType(connection.headerFields)
                            val createdChunks = stateMutex.withLock {
                                createChunks(task, connection.headerFields).also {
                                    chunks = it
                                }
                            }
                            taskCanResume = task.allowPause
                            processCanResume(task, taskCanResume)
                            var failedChunkId: String? = null
                            for (chunk in createdChunks) {
                                val enqueued = BDPlugin.enqueueChunkTask(
                                    context.appContext,
                                    chunk.task,
                                    null
                                )
                                if (!enqueued) {
                                    failedChunkId = chunk.task.taskId
                                    break
                                }
                            }
                            if (failedChunkId != null) {
                                cancelAllChunkTasks()
                                Log.i(
                                    TAG,
                                    "Failed to enqueue chunk task with id $failedChunkId"
                                )
                                taskException = TaskException(
                                    ExceptionType.general,
                                    description = "Failed to enqueue chunk task with id $failedChunkId"
                                )
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                            }
                        } else {
                            // HTTP response code not OK
                            Log.i(
                                TAG,
                                "Response code ${connection.responseCode} for taskId ${task.taskId}"
                            )
                            val errorContent = responseErrorContent(connection)
                            taskException = TaskException(
                                ExceptionType.httpResponse,
                                httpResponseCode = connection.responseCode,
                                description = if (errorContent?.isNotEmpty() == true) errorContent else connection.responseMessage
                            )
                            if (connection.responseCode == 404) {
                                responseBody = errorContent
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.notFound)
                            } else {
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                            }
                        }
                    } else {
                        // resume: reconstruct [chunks] and enqueue each non-complete chunk natively
                        val decoded = bdJson.decodeFromString<List<Chunk>>(chunksJsonString)
                        stateMutex.withLock {
                            chunks = decoded
                            parallelDownloadContentLength = decoded.fold(0L) { acc, chunk ->
                                acc + chunk.toByte - chunk.fromByte + 1
                            }
                        }
                        taskCanResume = task.allowPause
                        processCanResume(task, taskCanResume)
                        // Capture all exact settled checkpoints before the
                        // first enqueue can turn a row back into a live owner.
                        val resumable = decoded.filter { it.status != TaskStatus.complete }.map {
                            it to readSettledAndroidChunkCheckpoint(context.appContext, it)
                        }
                        if (!hasSettledAndroidParallelResume(
                                context.appContext, task, ResumeData(task, chunksJsonString, -1L, null)
                            ) || resumable.any { it.second == null }) {
                            taskException = androidChunkRecoveryException(
                                "An Android parallel chunk has not safely settled"
                            )
                            parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                            return@launch
                        }
                        // All-complete snapshots have no further child callback.
                        assemblyUpdates.trySend(Unit)
                        for ((chunk, checkpoint) in resumable) {
                            if (!BDPlugin.enqueueChunkTask(context.appContext, chunk.task, checkpoint)) {
                                // A rejected resume must not enqueue from zero
                                // or discard the prior durable checkpoints.
                                ActiveTransferRegistry.markPendingPause(task.taskId, context.generation)
                                break
                            }
                        }
                    }
                }
                testerJob = launch {
                    while (isActive) {
                        // check if task is stopped (canceled), paused or timed out
                        if (context.isTaskStopped) {
                            withContext(NonCancellable) {
                                if (checkpointRecoveryError != null ||
                                    ActiveTransferRegistry.isPauseRequested(task.taskId, context.generation)) {
                                    // OS stopping a parent during pause/recovery
                                    // cannot authorize removal of its children.
                                    stopAssembly()
                                    enqueueJob.join()
                                    pauseAllChunkTasks()
                                    val snapshot = stateMutex.withLock { chunks.toList() }
                                    if (snapshot.isNotEmpty()) TaskCoordinator.putResumeData(
                                        context.appContext, ResumeData(task, bdJson.encodeToString(snapshot), -1L, null),
                                        expectedGeneration = context.generation, requireRunningOwner = context.generation > 0L
                                    )
                                    taskException = androidChunkRecoveryException(
                                        "Parent stopped before pause settlement; existing parts were retained"
                                    )
                                } else cancelAllChunkTasks()
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                            }
                            break
                        }
                        if (ActiveTransferRegistry.isPauseRequested(task.taskId, context.generation)) {
                            if (!stopAssembly()) break
                            // No child can be dispatched after this stop
                            // transaction begins checking durable ownership.
                            enqueueJob.join()
                            pauseAllChunkTasks()
                            val missingGraceUntil = android.os.SystemClock.elapsedRealtime() + 1000L
                            while (isActive && !context.isTaskStopped) {
                                val chunksSnapshot = stateMutex.withLock { chunks.toList() }
                                val dispositions = chunksSnapshot.map {
                                    readAndroidChunkPauseDisposition(context.appContext, it)
                                }
                                val incomplete = dispositions.any { it == AndroidChunkPauseDisposition.waiting }
                                val impossible = dispositions.any { it == AndroidChunkPauseDisposition.recovery }
                                if (chunksSnapshot.isNotEmpty() && !incomplete &&
                                    (!impossible || android.os.SystemClock.elapsedRealtime() >= missingGraceUntil)) {
                                    // A definitive stopped child without usable
                                    // checkpoint is an explicit recovery failure,
                                    // not an endless poll or a false paused ACK.
                                    if (impossible && checkpointRecoveryError == null) {
                                        checkpointRecoveryError = androidChunkRecoveryException(
                                            "A stopped part has no usable resume checkpoint; existing files were retained"
                                        )
                                    }
                                    val chunksJson = bdJson.encodeToString<List<Chunk>>(chunksSnapshot)
                                    val stored = TaskCoordinator.putResumeData(
                                        context.appContext,
                                        ResumeData(task, chunksJson, -1L, null),
                                        expectedGeneration = context.generation,
                                        requireRunningOwner = context.generation > 0L
                                    )
                                    taskException = checkpointRecoveryError
                                    parallelTaskStatusUpdateCompleter.complete(
                                        if (!stored) TaskStatus.canceled
                                        else if (checkpointRecoveryError != null) TaskStatus.failed
                                        else TaskStatus.paused
                                    )
                                    break
                                }
                                // Keep waiting for a real outstanding writer,
                                // but avoid a tight permanent 50 ms polling loop.
                                delay(250)
                            }
                            if (context.isTaskStopped) continue
                            break
                        }
                        delay(200)
                    }
                }
                // wait for all chunks to finish
                return@withContext parallelTaskStatusUpdateCompleter.await()
            } catch (e: Exception) {

                Log.i(TAG, "Exception for taskId ${task.taskId}: $e")
                taskException = TaskException(
                    ExceptionType.general,
                    description = "Exception for taskId ${task.taskId}: $e"
                )
                return@withContext TaskStatus.failed
            } finally {
                stopAssembly()
                assemblyUpdates.close()
                withContext(NonCancellable) {
                    assemblyJob?.cancelAndJoin()
                    enqueueJob?.cancelAndJoin()
                    testerJob?.cancelAndJoin()
                }
            }
        }
    }

    /**
     * Process incoming [status] update for a chunk with [chunkTaskId]
     *
     * If status is failure, may include [taskException] and [responseBody]
     */
    suspend fun chunkStatusUpdate(
        chunkTaskId: String,
        status: TaskStatus,
        taskException: TaskException?,
        responseBody: String?
    ) {
        val newStatusUpdate = stateMutex.withLock {
            val chunk = chunks.firstOrNull { it.task.taskId == chunkTaskId } ?: return
            // A settled child does not regress to running on a delayed notification.
            if (chunk.status == TaskStatus.complete && status != TaskStatus.complete) return
            updateChunkStatus(chunk, status)
        }
        if (status == TaskStatus.complete) assemblyUpdates.trySend(Unit)
        if (newStatusUpdate != null) {
            when (newStatusUpdate) {
                TaskStatus.failed -> {
                    if (taskException.isAndroidChunkRecovery() ||
                        ActiveTransferRegistry.isPauseRequested(task.taskId, context.generation)) {
                        checkpointRecoveryError = if (taskException.isAndroidChunkRecovery()) taskException
                            else androidChunkRecoveryException("A part failed during pause; existing files were retained")
                        stopAssembly()
                        ActiveTransferRegistry.markPendingPause(task.taskId, context.generation)
                    } else {
                        this.taskException = taskException
                        cancelAllChunkTasks()
                        parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                    }
                }

                TaskStatus.notFound -> {
                    if (ActiveTransferRegistry.isPauseRequested(task.taskId, context.generation)) {
                        checkpointRecoveryError = androidChunkRecoveryException("Source disappeared during pause; existing files were retained")
                        stopAssembly()
                        ActiveTransferRegistry.markPendingPause(task.taskId, context.generation)
                    } else {
                        this.taskException = taskException
                        this.responseBody = responseBody
                        cancelAllChunkTasks()
                        parallelTaskStatusUpdateCompleter.complete(TaskStatus.notFound)
                    }
                }

                else -> {
                    // ignore all other status updates
                }
            }
        }
    }


    /**
     * Process incoming [progress] update for a chunk with [chunkTaskId].
     *
     * Recalculates overall task progress (based on the average of the chunk
     * task progress) and sends an update to the Dart side and updates the
     * notification at the appropriate interval
     */
    suspend fun chunkProgressUpdate(chunkTaskId: String, progress: Double) {
        if (progress > 0 && progress < 1) {
            val updateData = stateMutex.withLock {
                val chunk = chunks.firstOrNull { it.task.taskId == chunkTaskId } ?: return@withLock null
                Pair(updateChunkProgress(chunk, progress), parallelDownloadContentLength)
            } ?: return
            val (parentProgress, contentLen) = updateData
            if (shouldSendProgressUpdate(parentProgress, System.currentTimeMillis())) {
                updateProgressAndNotify(parentProgress, contentLen, task)
            }
        }
    }

    /**
     * Update the status for this chunk, and return the status for the parent task
     * as derived from the sum of the child tasks, or null if undefined
     *
     * The updates are received from the NativeDownloader, which intercepts
     * status updates for the chunkGroup
     */
    private fun updateChunkStatus(chunk: Chunk, status: TaskStatus): TaskStatus? {
        chunk.status = status
        val parentStatus = parentTaskStatus()
        if (parentStatus != null && parentStatus != lastTaskStatus) {
            lastTaskStatus = parentStatus
            return parentStatus
        }
        return null
    }

    /**
     * Returns the [TaskStatus] for the parent of this chunk, as derived from
     * the 'sum' of the child tasks, or null if undetermined
     *
     * The updates are received from the NativeDownloader, which intercepts
     * status updates for the chunkGroup
     */
    private fun parentTaskStatus(): TaskStatus? {
        val failed = chunks.firstOrNull { it.status == TaskStatus.failed }
        if (failed != null) {
            return TaskStatus.failed
        }

        val notFound = chunks.firstOrNull { it.status == TaskStatus.notFound }
        if (notFound != null) {
            return TaskStatus.notFound
        }

        val allComplete = chunks.all { it.status == TaskStatus.complete }
        if (allComplete) {
            return TaskStatus.complete
        }
        return null
    }


    /**
     * Updates the chunk's progress and returns the average progress
     *
     * Returns the [progress] for the parent of this chunk, as derived from
     * its children by averaging
     */
    private fun updateChunkProgress(chunk: Chunk, progress: Double): Double {
        chunk.progress = progress
        return chunks.fold(
            0.0
        ) { previousValue, c ->
            previousValue + c.progress
        } / chunks.size
    }

    /**
     * Cancel the tasks associated with each chunk
     */
    suspend fun cancelAllChunkTasks() {
        stopAssembly()
        val chunkTasks = stateMutex.withLock { chunks.map { it.task } }
        val chunkIds = chunkTasks.map { it.taskId }
        BDPlugin.cancelTasksWithIds(context.appContext, chunkIds)
        for (chunkTask in chunkTasks) {
            val chunkResume = TaskCoordinator.getResumeData(context.appContext, chunkTask.taskId)
            if (chunkResume != null && chunkResume.data.isNotEmpty()) {
                runCatching { File(chunkResume.data).delete() }
            }
            TaskCoordinator.deleteResumeData(context.appContext, chunkTask.taskId)
            runCatching { File(chunkTask.filePath(context.appContext)).delete() }
        }
    }

    /**
     * Pause the tasks associated with each non-complete chunk natively
     */
    private suspend fun pauseAllChunkTasks() {
        val chunkTasks = stateMutex.withLock {
            chunks.filter { it.status != TaskStatus.complete }.map { it.task }
        }
        for (chunkTask in chunkTasks) {
            BDPlugin.pauseSingleTask(context.appContext, chunkTask.taskId)
        }
    }

    private fun canAssemble() = !stoppingAssembly && !context.isTaskStopped &&
        !parallelTaskStatusUpdateCompleter.isCompleted &&
        !ActiveTransferRegistry.isPauseRequested(task.taskId, context.generation)

    private fun verifiedOutput(): File {
        val out = File(task.filePath(context.appContext))
        if (task.baseDirectory != BaseDirectory.root) {
            val base = baseDirPath(context.appContext, task.baseDirectory)
                ?: throw IOException("Storage unavailable")
            if (!isFileWithinDirectory(out, File(base))) throw IOException("Destination escapes base directory")
        }
        return out
    }

    /** Serialize only the short generation check/name operation with coordinator controls.
     * Never hold a coordinator or state mutex while copying/syncing files. */
    private suspend fun <T> whileCurrent(block: () -> T): T = TaskCoordinator.coordinatorMutex.withLock {
        val row = TaskStoreProvider.getInstance(context.appContext).getTask(task.taskId)
        if (!canAssemble() || BDPlugin.parallelDownloadTaskWorkers[task.taskId] !== this ||
            row == null || row.state != TaskState.running ||
            (context.generation != 0L && row.generation != context.generation)) {
            throw IOException("Parallel transfer no longer owns publication")
        }
        block()
    }

    private suspend fun assembleCompletedParts() {
        var stage: SettledRangeStage? = null
        var compatibleStore: Boolean? = null
        try {
            for (signal in assemblyUpdates) {
                if (!canAssemble()) continue
                val snapshot = stateMutex.withLock {
                    chunks.map { it to (it.status == TaskStatus.complete) } to parallelDownloadContentLength
                }
                val entries = snapshot.first
                if (entries.isEmpty()) continue
                fun part(chunk: Chunk): SettledRangeStage.Part = SettledRangeStage.Part(
                    File(chunk.task.filePath(context.appContext)), chunk.fromByte, chunk.toByte)
                val out = verifiedOutput()
                val scratch = context.appContext.cacheDir
                if (compatibleStore == null) {
                    // A private cache on another device cannot be exclusively linked here.
                    // Do not pay the speculative copy cost on such external storage.
                    compatibleStore = try {
                        out.parentFile?.mkdirs()
                        Os.stat(scratch.path).st_dev == Os.stat(out.parentFile!!.path).st_dev
                    } catch (_: Exception) { false }
                }
                val allComplete = entries.all { it.second }
                if (compatibleStore != true && !allComplete) continue
                val attempt = stage ?: SettledRangeStage(scratch, entries.map { part(it.first) },
                    snapshot.second).also { stage = it }
                if (compatibleStore == true) {
                    // Layout has been validated gapless; this sum is bounded by the parent length.
                    val nativeRemaining = entries.sumOf { (chunk, settled) ->
                        if (settled) 0L else chunk.toByte - chunk.fromByte + 1
                    }
                    for ((chunk, settled) in entries) {
                        if (settled && canAssemble()) attempt.offer(part(chunk), nativeRemaining, ::canAssemble)
                    }
                }
                if (!canAssemble() || !allComplete) continue
                val staged = try { attempt.finish(::canAssemble) } catch (_: IOException) { null }
                var published = false
                if (staged != null) {
                    try {
                        whileCurrent {
                            synchronized(publicationGate) {
                                if (!canAssemble()) throw IOException("Publication interrupted")
                                Os.link(staged.path, out.path)
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.complete)
                            }
                        }
                        published = true
                    } catch (e: ErrnoException) {
                        // EEXIST includes a dangling final symlink. Never pass collisions
                        // to upstream's replacement-oriented stitcher.
                        if (e.errno == OsConstants.EEXIST) throw IOException("Destination already exists", e)
                        if (e.errno !in setOf(OsConstants.EXDEV, OsConstants.EOPNOTSUPP, OsConstants.EPERM,
                                OsConstants.ENOSYS, OsConstants.ENOENT)) throw e
                    }
                }
                if (!published) {
                    attempt.close() // Frees scratch before the historical ordered end-copy.
                    // Stitch from the ORIGINALS, not the scratch. Atomic exclusive claim
                    // hardens the upstream end-copy against an interleaved destination.
                    stitchChunks(attempt, out)
                }
                // Only commit releases authoritative children, regardless of which path won.
                for ((chunk, _) in entries) runCatching { part(chunk).file.delete() }
                return
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // Pause/stop controls own the status and original checkpoints in this case.
            if (canAssemble()) {
                Log.i(TAG, "Error assembling parallel download: $e")
                taskException = TaskException(ExceptionType.fileSystem, description = "Error assembling chunks: $e")
                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
            }
        } finally {
            stage?.close()
        }
    }

    /** The historical fallback still copies originals in order after the last child.
     * Its destination is visible while copying, not crash-atomic. Never use speculative
     * scratch as its source, overwrite an incumbent, or consume original parts on failure. */
    private suspend fun stitchChunks(originals: SettledRangeStage, out: File) {
        val owned: FileDescriptor = whileCurrent {
            Os.open(out.path, OsConstants.O_CREAT or OsConstants.O_EXCL or OsConstants.O_WRONLY or
                    OsConstants.O_NOFOLLOW, 384) // 0600, OS applies umask. O_EXCL includes symlink collisions.
        }
        var committed = false
        try {
            originals.copyOriginals({ bytes, offset, length ->
                var pos = offset
                val end = offset + length
                while (pos < end) {
                    val n = Os.write(owned, bytes, pos, end - pos)
                    if (n <= 0) throw IOException("Short write in ordinary chunk stitch")
                    pos += n
                }
            }, ::canAssemble)
            Os.fsync(owned)
            whileCurrent {
                synchronized(publicationGate) {
                    if (!canAssemble()) throw IOException("Publication interrupted")
                    committed = parallelTaskStatusUpdateCompleter.complete(TaskStatus.complete)
                }
            }
            if (!committed) throw IOException("Ordinary stitch interrupted")
        } finally {
            if (!committed) {
                // Best-effort cleanup under the app's ownership lock, with the original fd
                // still held. Never delete on a failed exclusive claim or a different inode.
                withContext(NonCancellable) {
                    TaskCoordinator.coordinatorMutex.withLock {
                        runCatching {
                            val actual = Os.lstat(out.path)
                            val original = Os.fstat(owned)
                            if (actual.st_dev == original.st_dev && actual.st_ino == original.st_ino)
                                Os.remove(out.path)
                        }
                    }
                }
            }
            runCatching { Os.close(owned) }
        }
    }


    /**
     * Returns a list of chunk information for this task, and sets
     * [parallelDownloadContentLength] to the total length of the download
     *
     * Throws a IllegalStateException if any information is missing, which should lead
     * to a failure of the ParallelDownloadTask
     */
    private fun createChunks(
        task: Task,
        headers: MutableMap<String, MutableList<String>>
    ): List<Chunk> {
        val requestedChunks = task.urls.size * task.chunks
        if (requestedChunks <= 0) {
            throw IllegalStateException("Number of chunks must be greater than 0")
        }
        try {
            val contentLength = singleAndroidRangeHeader(headers, "Content-Length")?.toLongOrNull() ?: -1L
            val representationETag = strongAndroidRangeETag(singleAndroidRangeHeader(headers, "ETag"))
                ?: throw IllegalStateException("Server does not provide a strong representation validator - cannot chunk download")
            val assertedETag = task.headers.entries.firstOrNull { it.key.equals("If-Match", true) }?.value
            val assertedTotal = task.headers.entries.firstOrNull { it.key.equals("Known-Content-Length", true) }?.value
            if (contentLength <= 0L || (assertedETag != null && assertedETag != representationETag) ||
                (assertedTotal != null && assertedTotal.toLongOrNull() != contentLength)) {
                throw IllegalStateException("Server representation changed - cannot chunk download")
            }
            parallelDownloadContentLength = contentLength
            context.updateEstimatedNetworkBytes(contentLength, 0L)
            // A pinned V2 GET 0-0 already proved real range support;
            // Accept-Ranges is optional and HEAD may omit it.
            if (assertedETag == null &&
                singleAndroidRangeHeader(headers, "Accept-Ranges")?.equals("bytes", true) != true) {
                throw IllegalStateException("Server does not accept ranges - cannot chunk download")
            }
            val actualChunks = min(requestedChunks.toLong(), contentLength).toInt()
            val baseSize = contentLength / actualChunks
            val remainder = contentLength % actualChunks
            var offset = 0L
            return (0 until actualChunks).map { i ->
                val size = baseSize + if (i < remainder) 1L else 0L
                val from = offset
                val to = offset + size - 1L
                offset += size
                Chunk(
                    parentTask = task,
                    url = task.urls[i % task.urls.size],
                    filename = "com.bbflight.background_downloader.${Random.nextInt().absoluteValue}",
                    from = from,
                    to = to,
                    expectedTotalBytes = contentLength,
                    representationETag = representationETag
                )
            }
        } catch (_: NoSuchElementException) {
            throw IllegalStateException("Server does not provide content length - cannot chunk download. If you know the length, set Range or Known-Content-Length header")
        }
    }
}

@Suppress("unused")
@OptIn(InternalSerializationApi::class)
@Serializable
class Chunk private constructor(
    private val parentTaskId: String,
    private val url: String,
    private val filename: String,
    val task: Task,
    val fromByte: Long,
    val toByte: Long,
    var status: TaskStatus = TaskStatus.enqueued,
    var progress: Double = 0.0
) {
    companion object {
        /**
         * Returns [Updates] that is based on the [parentTask]
         */
        fun updatesBasedOnParent(parentTask: Task): Updates {
            return when (parentTask.updates) {
                Updates.none, Updates.status -> Updates.status
                Updates.progress, Updates.statusAndProgress -> Updates.statusAndProgress
            }
        }
    }

    /**
     * Constructor that also creates the [Task] associated with this [Chunk]
     */
    constructor(
        parentTask: Task, url: String, filename: String, from: Long, to: Long,
        expectedTotalBytes: Long? = null, representationETag: String? = null
    ) : this(
        parentTaskId = parentTask.taskId,
        url,
        filename,
        task = Task(
            url = url,
            filename = filename,
            headers = parentTask.headers.filterKeys {
                !it.equals("Range", true) && !it.equals("If-Range", true) &&
                    !it.equals("If-Match", true) && !it.equals("Accept-Encoding", true)
            } + mapOf("Range" to "bytes=$from-$to", "Accept-Encoding" to "identity") +
                if (representationETag != null) mapOf("If-Match" to representationETag) else emptyMap(),
            httpRequestMethod = "GET",
            chunks = 1,
            post = null,
            fileField = "",
            mimeType = "",
            baseDirectory = BaseDirectory.applicationDocuments,
            group = TaskRunner.chunkGroup,
            updates = updatesBasedOnParent(parentTask),
            retries = parentTask.retries,
            retriesRemaining = parentTask.retries,
            requiresWiFi = parentTask.requiresWiFi,
            allowPause = parentTask.allowPause,
            priority = parentTask.priority,
            metaData = bdJson.encodeToString<ChunkTaskMetaData>(
                ChunkTaskMetaData(parentTask.taskId, from, to, expectedTotalBytes, representationETag)
            ),
            taskType = "DownloadTask"
        ),
        from,
        to
    )
}

@Serializable
@OptIn(InternalSerializationApi::class)
/// Holder for metaData for [Task] related to a [Chunk]
data class ChunkTaskMetaData(
    val parentTaskId: String,
    val from: Long,
    val to: Long,
    val expectedTotalBytes: Long? = null,
    val representationETag: String? = null
)

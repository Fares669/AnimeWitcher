package com.bbflight.background_downloader

import kotlinx.serialization.encodeToString
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.security.MessageDigest

class AndroidParallelPauseCheckpointTest {
    private val parent = Task(
        taskId = "aw_v2_android_pause_1",
        url = "http://127.0.0.1/fixture",
        filename = "download.bin",
        headers = emptyMap(),
        baseDirectory = BaseDirectory.applicationDocuments,
        group = "downloads_v2",
        updates = Updates.statusAndProgress,
        chunks = 2,
        allowPause = true,
        taskType = "ParallelDownloadTask"
    )
    private val chunk = Chunk(parent, parent.url, "part.bin", 100L, 119L)

    private fun row(
        state: TaskState,
        marker: ResumeData?,
        task: Task = chunk.task,
        generation: Long = 1L
    ): StoredTaskRow = StoredTaskRow(
        taskId = task.taskId,
        group = task.group,
        host = task.host(),
        taskType = task.taskType,
        parentTaskId = task.chunkParentId(),
        priority = task.priority,
        creationTime = task.creationTime,
        state = state,
        generation = generation,
        taskJson = bdJson.encodeToString(task),
        resumeDataJson = marker?.let { bdJson.encodeToString(it) },
        canResume = marker != null,
        createdAtMs = 0L,
        updatedAtMs = 0L
    )

    private fun check(row: StoredTaskRow?, active: Boolean = false): ResumeData? =
        settledAndroidChunkCheckpoint(chunk, row, active) { path, bytes ->
            File(path).let { it.isFile && it.length() == bytes }
        }

    @After
    fun clear() = ActiveTransferRegistry.clear()

    @Test
    fun repeatedPauseOnlyUsesNewSettledOffsetAndDoesNotRefetchOrTruncate() {
        val original = ByteArray(20) { (it * 31).toByte() }
        val temp = File.createTempFile("android-pause", ".partial")
        try {
            var last: ResumeData? = null
            var consumed = 0
            val requested = mutableListOf<Int>()
            for ((attempt, stopAt) in listOf(4, 9, 13, 17).withIndex()) {
                val generation = attempt * 2L + 1
                val from = (last?.requiredStartByte ?: 0L).toInt()
                requested.add(from)
                assertEquals(consumed, from)
                // This is the real row shape produced by submit(): previous
                // checkpoint stays visible while the new worker runs.
                val running = row(TaskState.running, last, generation = generation)
                assertNull(check(running, active = true))
                assertNull(check(running))
                temp.appendBytes(original.copyOfRange(from, stopAt))
                // Store commit and physical release are independent gates.
                val new = ResumeData(chunk.task, temp.path, stopAt.toLong(), "\"tag\"")
                val paused = row(TaskState.failedResumable, new, generation = generation + 1)
                assertNull(check(paused, active = true))
                assertNull(check(row(TaskState.failedResumable, last)))
                last = check(paused)
                assertEquals(stopAt.toLong(), last?.requiredStartByte)
                assertTrue(original.copyOfRange(0, stopAt).contentEquals(temp.readBytes()))
                consumed = stopAt
            }
            val from = last!!.requiredStartByte.toInt()
            requested.add(from)
            temp.appendBytes(original.copyOfRange(from, original.size))
            assertEquals(listOf(0, 4, 9, 13, 17), requested)
            val hash = MessageDigest.getInstance("SHA-256")
            assertTrue(hash.digest(original).contentEquals(hash.digest(temp.readBytes())))
        } finally {
            temp.delete()
        }
    }

    @Test
    fun onlyExactZeroByteSettledChunkIsFreshResumableAndNoFalseCredit() {
        val zero = ResumeData(chunk.task, "", 0L, null)
        assertNotNull(check(row(TaskState.paused, zero)))
        assertNull(check(row(TaskState.running, zero)))
        assertNull(check(row(TaskState.failedResumable, zero), active = true))
        assertNull(check(row(TaskState.paused, zero.copy(requiredStartByte = 1L))))
        assertNull(check(row(TaskState.paused, zero.copy(eTag = "other"))))
        assertNull(check(row(TaskState.paused, zero.copy(task = chunk.task.copyWith(url = "http://127.0.0.1/other")))))
        assertNull(check(row(TaskState.paused, zero).copy(parentTaskId = "wrong")))
        assertNull(check(row(TaskState.paused, zero).copy(canResume = null)))
    }

    @Test
    fun wrongPayloadGeometryMissingFileAndExclusiveEndpointAreRejected() {
        val temp = File.createTempFile("android-resume", ".partial")
        try {
            temp.writeBytes(ByteArray(7))
            val saved = ResumeData(chunk.task, temp.path, 7L, "\"tag\"")
            assertNotNull(check(row(TaskState.failedResumable, saved)))
            assertNull(check(row(TaskState.failedResumable, saved.copy(requiredStartByte = 6L))))
            assertNull(check(row(TaskState.failedResumable, saved.copy(requiredStartByte = 8L))))
            assertNull(check(row(TaskState.failedResumable, saved.copy(task = chunk.task.copyWith(headers = mapOf("Range" to "bytes=101-120"))))))
            assertNull(check(row(TaskState.failedResumable, saved.copy(task = chunk.task.copyWith(filename = "different")))))
            temp.writeBytes(ByteArray(20))
            assertNull(check(row(TaskState.failedResumable, saved.copy(requiredStartByte = 20L))))
            temp.delete()
            assertNull(check(row(TaskState.failedResumable, saved)))
        } finally {
            temp.delete()
        }
    }

    @Test
    fun exactGenerationInterruptsBlockedHeaderWaitAndOrdinaryRetryPolicyIsUnchanged() {
        val store = InMemoryTaskStore()
        store.upsertTask(row(TaskState.running, null, generation = 2L))
        var oldInterrupted = false
        var currentInterrupted = false
        for (g in listOf(1L, 2L)) {
            ActiveTransferRegistry.register(chunk.task.taskId, g, "localhost", chunk.task.group, false)
            ActiveTransferRegistry.setCancelHook(chunk.task.taskId, g) {
                if (g == 1L) oldInterrupted = true else currentInterrupted = true
            }
        }
        val result = TaskCoordinator.pauseInStore(store, chunk.task.taskId, 10L)
        assertEquals(2L, result.interruptPausedChunkGeneration)
        ActiveTransferRegistry.interruptPausedRun(chunk.task.taskId, 1L)
        ActiveTransferRegistry.interruptPausedRun(chunk.task.taskId, 2L)
        assertFalse(oldInterrupted)
        assertTrue(currentInterrupted)
        ActiveTransferRegistry.clear()

        val zero = ResumeData(chunk.task, "")
        store.upsertTask(row(TaskState.retrying, zero, generation = 4L))
        val pauseRetry = TaskCoordinator.pauseInStore(store, chunk.task.taskId, 10L)
        assertTrue(pauseRetry.result)
        assertEquals(TaskState.paused, store.getTask(chunk.task.taskId)!!.state)
        assertEquals(5L, store.getTask(chunk.task.taskId)!!.generation)
        assertNotNull(check(store.getTask(chunk.task.taskId)))

        val ordinary = chunk.task.copyWith(taskId = "ordinary", group = "ordinary")
        store.upsertTask(row(TaskState.retrying, null, task = ordinary))
        val oldPolicy = TaskCoordinator.pauseInStore(store, ordinary.taskId, 10L)
        assertFalse(oldPolicy.result)
        assertEquals(TaskState.retrying, store.getTask(ordinary.taskId)!!.state)
    }

    @Test
    fun exactPinnedRepresentationPreventsIgnoredRangeAndWrongValidatorBeforeWrite() {
        val pinned = Chunk(parent, parent.url, "part.bin", 100L, 119L, 512L, "\"tag\"")
        val headers = mapOf(
            "Content-Range" to listOf("bytes 107-119/512"),
            "ETag" to listOf("\"tag\""),
            "Content-Length" to listOf("13"),
            "Content-Encoding" to listOf("identity")
        )
        val proof = proveAndroidChunkResponse(pinned.task, 7L, "\"tag\"", 206, headers)
        assertEquals(AndroidChunkResponseProof(20L, 13L, "\"tag\""), proof)
        assertEquals("\"tag\"", pinned.task.headers["If-Match"])
        assertEquals("identity", pinned.task.headers["Accept-Encoding"])
        val partial = File.createTempFile("native-recovery", ".partial")
        try {
            val existing = byteArrayOf(1,2,3,4,5,6,7)
            partial.writeBytes(existing)
            val bad = listOf(
                200 to headers,
                206 to headers.plus("Content-Range" to listOf("bytes 100-119/512")),
                206 to headers.plus("Content-Range" to listOf("bytes 107-118/512")),
                206 to headers.plus("Content-Range" to listOf("bytes 107-119/513")),
                206 to headers.plus("Content-Range" to listOf("bytes 107-119/*")),
                206 to headers.plus("ETag" to listOf("W/\"tag\"")),
                206 to headers.plus("ETag" to listOf("\"new\"")),
                206 to headers.minus("ETag"),
                206 to headers.plus("etag" to listOf("\"tag\"")),
                206 to headers.plus("Content-Encoding" to listOf("gzip")),
                206 to headers.plus("Content-Length" to listOf("20"))
            )
            for ((code, response) in bad) {
                assertNull(proveAndroidChunkResponse(pinned.task, 7L, "\"tag\"", code, response))
                // A refused response cannot open or truncate this old file.
                assertTrue(existing.contentEquals(partial.readBytes()))
            }
            assertNull(proveAndroidChunkResponse(pinned.task, 7L, "W/\"tag\"", 206, headers))
            assertNull(proveAndroidChunkResponse(chunk.task, 7L, "\"tag\"", 206, headers))
            assertNull(proveAndroidChunkResponse(pinned.task, 20L, "\"tag\"", 206, headers))
            val fresh = headers.plus("Content-Range" to listOf("bytes 100-119/512"))
                .plus("Content-Length" to listOf("20"))
            assertNotNull(proveAndroidChunkResponse(pinned.task, 0L, null, 206, fresh))
            assertNull(proveAndroidChunkResponse(pinned.task, 0L, null, 200, fresh))
            assertNotNull(proveAndroidChunkResponse(pinned.task, 7L, "\"tag\"", 206, headers.minus("Content-Length")))
        } finally {
            partial.delete()
        }
    }

    @Test
    fun boundedBodyRejectsOverflowWithoutWritingExtraBytes() {
        val sink = java.io.ByteArrayOutputStream()
        val stream = BoundedAndroidChunkOutput(sink, 5L)
        stream.write(byteArrayOf(1,2,3), 0, 3)
        val failure = runCatching { stream.write(byteArrayOf(4,5,6), 0, 3) }.exceptionOrNull()
        assertTrue(failure is java.io.IOException)
        assertTrue(stream.overflowed)
        assertTrue(byteArrayOf(1,2,3).contentEquals(sink.toByteArray()))
    }

    @Test
    fun impossibleStoppedChildNeverLooksPausedAndActiveChildNeverLooksSettled() {
        val zero = ResumeData(chunk.task, "", 0L, null)
        fun disposition(row: StoredTaskRow?, active: Boolean = false) =
            androidChunkPauseDisposition(chunk, row, active) { _, _ -> false }
        assertEquals(AndroidChunkPauseDisposition.waiting, disposition(row(TaskState.running, zero)))
        assertEquals(AndroidChunkPauseDisposition.waiting, disposition(row(TaskState.retrying, zero)))
        assertEquals(AndroidChunkPauseDisposition.waiting, disposition(null, true))
        assertEquals(AndroidChunkPauseDisposition.waiting, disposition(row(TaskState.paused, zero), true))
        assertEquals(AndroidChunkPauseDisposition.ready, disposition(row(TaskState.failedResumable, zero)))
        assertEquals(AndroidChunkPauseDisposition.recovery, disposition(row(TaskState.paused, null)))
        assertEquals(AndroidChunkPauseDisposition.recovery, disposition(null))
        assertTrue(androidChunkRecoveryException("Invalid response").isAndroidChunkRecovery())
        assertFalse(TaskException(ExceptionType.resume, description = "Other").isAndroidChunkRecovery())
    }


    @Test
    fun ordinaryPositiveCheckpointRequiresExactIdentitySuffixAndNeverResetsOnIgnoredRange() {
        val ordinary = parent.copyWith(taskId = "ordinary", taskType = "DownloadTask", chunks = 1,
            headers = mapOf("Known-Content-Length" to "20"))
        val headers = mapOf(
            "Content-Range" to listOf("bytes 7-19/20"),
            "ETag" to listOf("\"tag\""),
            "Content-Length" to listOf("13")
        )
        val temp = File.createTempFile("ordinary-prefix", ".partial")
        try {
            val existing = ByteArray(7) { it.toByte() }
            temp.writeBytes(existing)
            val expected = AndroidChunkResponseProof(20L, 13L, "\"tag\"")
            assertEquals(expected, proveAndroidOrdinaryResume(ordinary, 7L, "\"tag\"", 206, headers))
            assertNull(proveAndroidOrdinaryResume(ordinary, 7L, "\"tag\"", 200, headers))
            assertNull(proveAndroidOrdinaryResume(ordinary, 7L, null, 206, headers))
            assertNull(proveAndroidOrdinaryResume(ordinary, 7L, "W/\"tag\"", 206, headers))
            assertNull(proveAndroidOrdinaryResume(ordinary, 7L, "\"new\"", 206, headers))
            assertNull(proveAndroidOrdinaryResume(ordinary, 7L, "\"tag\"", 206,
                headers.plus("Content-Range" to listOf("bytes 7-20/21")).plus("Content-Length" to listOf("14"))))
            assertNull(proveAndroidOrdinaryResume(ordinary, 7L, "\"tag\"", 206,
                headers.plus("Content-Range" to listOf("bytes 6-19/20")).plus("Content-Length" to listOf("14"))))
            assertNull(proveAndroidOrdinaryResume(ordinary, 0L, "\"tag\"", 206, headers))
            assertTrue(existing.contentEquals(temp.readBytes()))
            val bounded = BoundedAndroidChunkOutput(java.io.FileOutputStream(temp, true), expected.remaining)
            bounded.use { it.write(ByteArray(13) { i -> (i+7).toByte() }) }
            assertTrue(ByteArray(20) { it.toByte() }.contentEquals(temp.readBytes()))
            val closed = ordinary.copyWith(headers = mapOf("Range" to "bytes=10-29"))
            assertEquals(AndroidChunkResponseProof(20L, 13L, "\"tag\""),
                proveAndroidOrdinaryResume(closed, 7L, "\"tag\"", 206,
                    headers.plus("Content-Range" to listOf("bytes 17-29/50"))))
        } finally {
            temp.delete()
        }
    }


    @Test
    fun ordinaryProofChecksRealHttp200BeforeAppendAndAcceptsExactNativeSuffix() {
        val body = ByteArray(20) { (it * 13).toByte() }
        val seen = mutableListOf<String?>()
        val temp = File.createTempFile("android-http-resume", ".partial")
        try {
            java.net.ServerSocket(0, 2, java.net.InetAddress.getByName("127.0.0.1")).use { server ->
                server.soTimeout = 3000
                val worker = java.util.concurrent.Executors.newSingleThreadExecutor()
                try {
                    val serving = worker.submit(Runnable {
                        repeat(2) {
                            server.accept().use { socket ->
                                socket.soTimeout = 3000
                                val input = socket.getInputStream().bufferedReader(Charsets.US_ASCII)
                                val request = checkNotNull(input.readLine()).split(' ')
                                check(request.size == 3 && request[0] == "GET" && request[1] in listOf("/ignored", "/valid"))
                                var range: String? = null
                                var lines = 0
                                while (true) {
                                    check(++lines <= 64)
                                    val header = checkNotNull(input.readLine())
                                    if (header.isEmpty()) break
                                    val colon = header.indexOf(':')
                                    check(colon > 0)
                                    if (header.substring(0, colon).equals("Range", ignoreCase = true)) {
                                        check(range == null)
                                        range = header.substring(colon + 1).trim()
                                    }
                                }
                                synchronized(seen) { seen.add(range) }
                                val ignored = request[1] == "/ignored"
                                val bytes = if (ignored) body else body.copyOfRange(7, body.size)
                                val response = buildString {
                                    append(if (ignored) "HTTP/1.1 200 OK\r\n" else "HTTP/1.1 206 Partial Content\r\n")
                                    append("ETag: \"tag\"\r\n")
                                    if (!ignored) append("Content-Range: bytes 7-19/20\r\n")
                                    append("Content-Length: ${bytes.size}\r\nConnection: close\r\n\r\n")
                                }
                                socket.getOutputStream().let { out ->
                                    out.write(response.toByteArray(Charsets.US_ASCII))
                                    out.write(bytes)
                                    out.flush()
                                }
                            }
                        }
                    })
                    temp.writeBytes(body.copyOfRange(0, 7))
                    for (path in listOf("/ignored", "/valid")) {
                        val url = "http://127.0.0.1:${server.localPort}$path"
                        val ordinary = parent.copyWith(taskId = "ordinary-http", taskType = "DownloadTask", chunks = 1, url = url)
                        val conn = java.net.URI(url).toURL().openConnection(java.net.Proxy.NO_PROXY) as java.net.HttpURLConnection
                        conn.connectTimeout = 3000
                        conn.readTimeout = 3000
                        conn.setRequestProperty("Range", "bytes=7-")
                        try {
                            val proof = proveAndroidOrdinaryResume(ordinary, 7L, "\"tag\"", conn.responseCode, conn.headerFields)
                            if (path == "/ignored") {
                                assertNull(proof)
                                assertTrue(body.copyOfRange(0, 7).contentEquals(temp.readBytes()))
                            } else {
                                assertNotNull(proof)
                                BoundedAndroidChunkOutput(java.io.FileOutputStream(temp, true), proof!!.remaining).use { out ->
                                    conn.inputStream.use { it.copyTo(out) }
                                }
                            }
                        } finally {
                            conn.disconnect()
                        }
                    }
                    serving.get(5, java.util.concurrent.TimeUnit.SECONDS)
                    assertEquals(listOf("bytes=7-", "bytes=7-"), synchronized(seen) { seen.toList() })
                    assertTrue(body.contentEquals(temp.readBytes()))
                } finally {
                    try {
                        server.close()
                    } finally {
                        worker.shutdownNow()
                        worker.awaitTermination(5, java.util.concurrent.TimeUnit.SECONDS)
                    }
                }
            }
        } finally {
            temp.delete()
        }
    }

}

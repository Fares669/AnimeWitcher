package com.bbflight.background_downloader

import kotlinx.serialization.encodeToString
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption

class AndroidRetainedDiscardTest {
    private fun task(id: String, parallel: Boolean = false): Task = Task(
        taskId = id,
        url = "https://example.invalid/fixture",
        filename = "movie.bin",
        headers = emptyMap(),
        baseDirectory = BaseDirectory.applicationDocuments,
        group = "downloads_v2",
        updates = Updates.statusAndProgress,
        chunks = if (parallel) 2 else 1,
        allowPause = true,
        taskType = if (parallel) "ParallelDownloadTask" else "DownloadTask"
    )

    private fun row(task: Task, marker: ResumeData? = null, path: String? = null,
                    state: TaskState = TaskState.failedResumable): StoredTaskRow = StoredTaskRow(
        taskId = task.taskId, group = task.group, host = task.host(),
        taskType = task.taskType, parentTaskId = task.compositeParentId(), priority = task.priority,
        creationTime = task.creationTime, state = state, generation = 7L,
        taskJson = bdJson.encodeToString(task),
        resumeDataJson = marker?.let { bdJson.encodeToString(it) },
        canResume = marker != null, tempFilePath = path, createdAtMs = 0, updatedAtMs = 0
    )

    private fun temp(root: File, number: Int, bytes: Int) =
        File(root, "com.bbflight.background_downloader$number").also { it.writeBytes(ByteArray(bytes) { i -> i.toByte() }) }

    private fun probe(name: String): AndroidDiscardFileProbe {
        val p = File(name).toPath()
        if (!Files.exists(p, LinkOption.NOFOLLOW_LINKS)) return AndroidDiscardFileProbe.missing
        if (!Files.isRegularFile(p, LinkOption.NOFOLLOW_LINKS)) return AndroidDiscardFileProbe.unsafe
        val a = Files.readAttributes(p, "unix:dev,ino,size,nlink", LinkOption.NOFOLLOW_LINKS)
        if ((a.getValue("nlink") as Number).toLong() != 1L) return AndroidDiscardFileProbe.unsafe
        return AndroidDiscardFileProbe.regular(AndroidDiscardFileStamp(
            (a.getValue("dev") as Number).toLong(), (a.getValue("ino") as Number).toLong(),
            (a.getValue("size") as Number).toLong()
        ))
    }

    private fun discard(root: File, store: InMemoryTaskStore, id: String,
                        active: Set<String> = emptySet(), refuse: Boolean = false): AndroidSettledDiscard =
        store.inTransaction {
            discardSettledAndroidCheckpoint(
                store, id, { it in active }, { File(root, it.filename).absolutePath },
                { isPathContainedInRoots(it, listOf(root)) }, ::probe
            ) { path, stamp ->
                !refuse && probe(path) == AndroidDiscardFileProbe.regular(stamp) && File(path).delete()
            }
        }

    @Test
    fun failedResumableWasInvisibleToOldCancelAndExactOrdinaryDiscardRemovesPrefix() {
        val root = Files.createTempDirectory("android-explicit-delete").toFile()
        try {
            val owner = task("aw_v2_delete_ordinary")
            val prefix = temp(root, 1, 7)
            val foreign = temp(root, 2, 7)
            val store = InMemoryTaskStore()
            store.upsertTask(row(owner, ResumeData(owner, prefix.path, 7, "\"etag\"")))
            // Exact original cancellation condition omitted failedResumable.
            assertTrue(store.deleteTasksByIds(listOf(owner.taskId), TaskStoreConstants.taskForIdStates).isEmpty())
            assertTrue(prefix.exists())
            assertTrue(discard(root, store, owner.taskId) is AndroidSettledDiscard.removed)
            assertFalse(prefix.exists())
            assertTrue(foreign.exists())
            assertNull(store.getTask(owner.taskId))
            assertFalse(recordAndroidWorkingTempInStore(store, owner.taskId, 7L, prefix.path, 1L))
            assertNull(store.getTask(owner.taskId))
        } finally { root.deleteRecursively() }
    }

    @Test
    fun coldParentDiscardRetiresAllExactPartsIncludingNoResumeCreditAndCompletedOriginal() {
        val root = Files.createTempDirectory("android-cold-discard").toFile()
        try {
            val parent = task("aw_v2_cold_parent", true)
            val existing = Chunk(parent, parent.url, "com.bbflight.background_downloader.1", 0L, 9L, 20L, "\"etag\"")
            val finished = Chunk(parent, parent.url, "com.bbflight.background_downloader.2", 10L, 19L, 20L, "\"etag\"")
            finished.status = TaskStatus.complete
            val prefix = temp(root, 11, 10) // quarantined full/overflow bytes not given resume credit
            val completed = File(root, finished.task.filename).also { it.writeBytes(ByteArray(10)) }
            val unrelated = File(root, "movie.bin").also { it.writeBytes(ByteArray(20)) }
            val store = InMemoryTaskStore()
            store.upsertTask(row(parent, ResumeData(parent, bdJson.encodeToString(listOf(existing, finished)), -1L)))
            store.upsertTask(row(existing.task, path = prefix.path))
            // No live Runner instance/registry exists after a cold process reopen.
            val result = discard(root, store, parent.taskId)
            assertTrue(result is AndroidSettledDiscard.removed)
            assertFalse(prefix.exists()); assertFalse(completed.exists()); assertTrue(unrelated.exists())
            assertNull(store.getTask(parent.taskId)); assertNull(store.getTask(existing.task.taskId))
            assertTrue(store.queryTasks(parentTaskId = parent.taskId, includeChildren = true).isEmpty())
        } finally { root.deleteRecursively() }
    }

    @Test
    fun detachedChildRowsCanBeRetiredByExactParentAndMissingFilesAreIdempotent() {
        val root = Files.createTempDirectory("android-detached-discard").toFile()
        try {
            val parent = task("aw_v2_detached_parent", true)
            val child = Chunk(parent, parent.url, "com.bbflight.background_downloader.3", 0L, 9L, 20L, "\"etag\"")
            val prefix = temp(root, 13, 5)
            val store = InMemoryTaskStore()
            store.upsertTask(row(child.task, ResumeData(child.task, prefix.path, 5L, "\"etag\"")))
            assertTrue(prefix.delete())
            assertTrue(discard(root, store, parent.taskId) is AndroidSettledDiscard.removed)
            assertNull(store.getTask(child.task.taskId))
            assertEquals(AndroidSettledDiscard.notApplicable, discard(root, store, parent.taskId))
        } finally { root.deleteRecursively() }
    }

    @Test
    fun refusesActiveForeignAliasedTraversalAndUnlinkFailureWithoutDiscardingRows() {
        val root = Files.createTempDirectory("android-guarded-discard").toFile()
        try {
            val owner = task("aw_v2_guarded")
            val f = temp(root, 21, 8)
            val store = InMemoryTaskStore()
            store.upsertTask(row(owner, ResumeData(owner, f.path, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId, setOf(owner.taskId)))
            val foreign = task("aw_v2_foreign")
            store.upsertTask(row(foreign, ResumeData(foreign, f.path, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId))
            store.deleteTask(foreign.taskId)
            val alias = File(root, "com.bbflight.background_downloader22")
            Files.createLink(alias.toPath(), f.toPath())
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId))
            alias.delete()
            Files.createSymbolicLink(alias.toPath(), f.toPath())
            store.upsertTask(row(owner, ResumeData(owner, alias.path, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId))
            alias.delete()
            val traversal = File(root, "../${root.name}/${f.name}").absolutePath
            store.upsertTask(row(owner, ResumeData(owner, traversal, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId))
            val normal = File(root, "foreign.txt").also { it.writeBytes(ByteArray(8)) }
            store.upsertTask(row(owner, ResumeData(owner, normal.path, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId))
            store.upsertTask(row(owner, ResumeData(foreign, f.path, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId))
            store.upsertTask(row(owner, ResumeData(owner, f.path, 8L, "\"tag\"")))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, owner.taskId, refuse = true))
            assertTrue(f.exists()); assertTrue(normal.exists()); assertNotNull(store.getTask(owner.taskId))
            assertTrue(discard(root, store, owner.taskId) is AndroidSettledDiscard.removed)
            assertFalse(f.exists()); assertTrue(normal.exists())
        } finally { root.deleteRecursively() }
    }

    @Test
    fun parentRecoveryWithOutstandingChildDoesNotUnlinkOrDeleteAnything() {
        val root = Files.createTempDirectory("android-live-child").toFile()
        try {
            val parent = task("aw_v2_busy_parent", true)
            val child = Chunk(parent, parent.url, "com.bbflight.background_downloader.5", 0L, 9L, 20L, "\"tag\"")
            val f = temp(root, 31, 5)
            val store = InMemoryTaskStore()
            store.upsertTask(row(parent, ResumeData(parent, bdJson.encodeToString(listOf(child)), -1L)))
            store.upsertTask(row(child.task, ResumeData(child.task, f.path, 5L, "\"tag\""), state = TaskState.running))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, parent.taskId))
            assertTrue(f.exists()); assertNotNull(store.getTask(parent.taskId))
            assertTrue(recordAndroidWorkingTempInStore(store, child.task.taskId, 7L, f.path, 0L))
            assertFalse(recordAndroidWorkingTempInStore(store, child.task.taskId, 8L, f.path, 0L))
            store.upsertTask(store.getTask(child.task.taskId)!!.copy(state = TaskState.failedResumable))
            assertEquals(AndroidSettledDiscard.blocked, discard(root, store, parent.taskId, setOf(child.task.taskId)))
            assertTrue(discard(root, store, parent.taskId) is AndroidSettledDiscard.removed)
            assertFalse(f.exists())
            assertFalse(recordAndroidWorkingTempInStore(store, child.task.taskId, 7L, f.path, 0L))
        } finally { root.deleteRecursively() }
    }

    @Test
    fun nativeColdRecoveryCanRetryExactRetainedPrefixButDeletedNotificationCannotResurrectIt() {
        val root = Files.createTempDirectory("android-cold-retry-delete").toFile()
        try {
            val owner = task("aw_v2_cold_retry")
            val f = temp(root, 41, 7)
            val retained = ResumeData(owner, f.path, 7L, "\"tag\"")
            val store = InMemoryTaskStore()
            store.upsertTask(row(owner, retained, f.path))
            val response = mapOf("ETag" to listOf("\"tag\""),
                "Content-Range" to listOf("bytes 7-19/20"), "Content-Length" to listOf("13"))
            assertNull(proveAndroidOrdinaryResume(owner, 7L, retained.eTag, 200, response))
            // Recovery retains the serialized native checkpoint; cold
            // store reads, not process-local memory, are the Resume authority.
            val decoded = TaskCoordinator.decodeResumeData(store.getTask(owner.taskId)!!.resumeDataJson)!!
            assertEquals(retained.data, decoded.data)
            assertEquals(7L, decoded.requiredStartByte)
            assertTrue(canSubmitAndroidResume(store.getTask(owner.taskId), 7L))
            assertFalse(canSubmitAndroidResume(store.getTask(owner.taskId), 6L))
            assertNotNull(proveAndroidOrdinaryResume(owner, decoded.requiredStartByte, decoded.eTag, 206, response))
            val config = """{"running":{"title":"test"}}"""
            val before = NotificationReceiver.planResumeAction(owner.taskId, owner, config, false, store)
            assertEquals(NotificationReceiver.Companion.ResumeActionKind.resumeWithData, before.kind)
            assertTrue(discard(root, store, owner.taskId) is AndroidSettledDiscard.removed)
            assertFalse(f.exists())
            assertFalse(canSubmitAndroidResume(store.getTask(owner.taskId), 7L))
            val stale = NotificationReceiver.planResumeAction(owner.taskId, owner, config, false, store)
            assertEquals(NotificationReceiver.Companion.ResumeActionKind.ignoreUnverifiedResume, stale.kind)
            assertNull(store.getTask(owner.taskId))
            val anotherOwner = task("aw_v2_other_owner")
            val noCredit = temp(root, 42, 20)
            store.upsertTask(row(anotherOwner, path = noCredit.path))
            assertTrue(discard(root, store, anotherOwner.taskId) is AndroidSettledDiscard.removed)
            assertFalse(noCredit.exists())
        } finally { root.deleteRecursively() }
    }

}

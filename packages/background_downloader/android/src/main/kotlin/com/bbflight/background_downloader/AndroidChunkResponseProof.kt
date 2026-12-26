package com.bbflight.background_downloader

import kotlinx.serialization.decodeFromString
import java.io.IOException
import java.io.OutputStream

private const val RECOVERY_PREFIX = "Android range checkpoint: "

internal fun androidChunkRecoveryException(reason: String): TaskException =
    TaskException(ExceptionType.resume, description = RECOVERY_PREFIX + reason)

internal fun TaskException?.isAndroidChunkRecovery(): Boolean =
    this?.type == ExceptionType.resume && description.startsWith(RECOVERY_PREFIX)

internal fun strongAndroidRangeETag(value: String?): String? =
    value?.takeIf { tag ->
        tag.length >= 2 && tag.first() == '"' && tag.last() == '"' &&
            tag.substring(1, tag.length - 1).all { c ->
                c.code == 0x21 || c.code in 0x23..0x7e || c.code in 0x80..0xff
            }
    }

internal fun singleAndroidRangeHeader(headers: Map<out String?, List<String>>, name: String): String? =
    headers.entries.filter { it.key?.equals(name, ignoreCase = true) == true }
        .flatMap { it.value }.singleOrNull()

private fun hasHeader(headers: Map<out String?, List<String>>, name: String): Boolean =
    headers.keys.any { it?.equals(name, ignoreCase = true) == true }

internal fun androidChunkMetadata(task: Task): ChunkTaskMetaData? =
    runCatching { bdJson.decodeFromString<ChunkTaskMetaData>(task.metaData) }.getOrNull()
        ?.takeIf {
            task.group == TaskRunner.chunkGroup && it.parentTaskId.isNotEmpty() &&
                it.from >= 0L && it.to >= it.from && it.to < Long.MAX_VALUE &&
                task.headers.entries.singleOrNull { header -> header.key.equals("Range", true) }
                    ?.value == "bytes=${it.from}-${it.to}"
        }

internal data class AndroidChunkResponseProof(val extent: Long, val remaining: Long, val eTag: String)

/** Prove one exact response suffix from the immutable parent representation
 * before opening the temp file, even if a server ignores Range with HTTP 200. */
internal fun proveAndroidChunkResponse(
    task: Task,
    offset: Long,
    checkpointETag: String?,
    code: Int,
    headers: Map<out String?, List<String>>
): AndroidChunkResponseProof? {
    val part = androidChunkMetadata(task) ?: return null
    val expectedTotal = part.expectedTotalBytes ?: return null
    val expectedETag = strongAndroidRangeETag(part.representationETag) ?: return null
    val extent = part.to - part.from + 1L
    if (code != 206 || part.to >= expectedTotal || offset < 0L || offset >= extent ||
        (offset > 0L && checkpointETag != expectedETag) ||
        singleAndroidRangeHeader(headers, "ETag") != expectedETag) return null
    val range = singleAndroidRangeHeader(headers, "Content-Range") ?: return null
    val suffix = Regex("bytes ([0-9]+)-([0-9]+)/([0-9]+)", RegexOption.IGNORE_CASE)
        .matchEntire(range) ?: return null
    if (suffix.groupValues[1].toLongOrNull() != part.from + offset ||
        suffix.groupValues[2].toLongOrNull() != part.to ||
        suffix.groupValues[3].toLongOrNull() != expectedTotal) return null
    val remaining = extent - offset
    if (hasHeader(headers, "Content-Length") &&
        singleAndroidRangeHeader(headers, "Content-Length")?.toLongOrNull() != remaining) return null
    if (hasHeader(headers, "Content-Encoding") &&
        singleAndroidRangeHeader(headers, "Content-Encoding")?.equals("identity", true) != true) return null
    return AndroidChunkResponseProof(extent, remaining, expectedETag)
}

/** Ordinary width-one resume is only eligible with a real nonempty saved
 * prefix and a strong original validator. No new/fresh transfer is restricted. */
internal fun proveAndroidOrdinaryResume(
    task: Task, offset: Long, checkpointETag: String?, code: Int,
    headers: Map<out String?, List<String>>
): AndroidChunkResponseProof? {
    val eTag = strongAndroidRangeETag(checkpointETag) ?: return null
    if (offset <= 0L || code != 206 || singleAndroidRangeHeader(headers, "ETag") != eTag) return null
    val requested = task.headers.entries.filter { it.key.equals("Range", true) }
    if (requested.size > 1) return null
    val raw = requested.singleOrNull()?.value
    val range = raw?.let { Regex("bytes=([0-9]+)-([0-9]*)", RegexOption.IGNORE_CASE).matchEntire(it)
        ?: return null }
    val initial = range?.groupValues?.get(1)?.toLongOrNull() ?: if (range == null) 0L else return null
    val requestedEnd = range?.groupValues?.get(2)?.takeIf { it.isNotEmpty() }?.let {
        it.toLongOrNull() ?: return null
    }
    val contentRange = singleAndroidRangeHeader(headers, "Content-Range") ?: return null
    val suffix = Regex("bytes ([0-9]+)-([0-9]+)/([0-9]+)", RegexOption.IGNORE_CASE)
        .matchEntire(contentRange) ?: return null
    val total = suffix.groupValues[3].toLongOrNull() ?: return null
    val end = requestedEnd ?: total - 1L
    if (total <= 0L || end < initial || end >= total || initial > Long.MAX_VALUE - offset ||
        initial + offset > end || suffix.groupValues[1].toLongOrNull() != initial + offset ||
        suffix.groupValues[2].toLongOrNull() != end) return null
    if (raw == null) {
        val knownTotal = task.headers.entries.singleOrNull { it.key.equals("Known-Content-Length", true) }?.value
        if (knownTotal != null && knownTotal.toLongOrNull() != total) return null
    }
    val extent = end - initial + 1L
    val remaining = extent - offset
    if (hasHeader(headers, "Content-Length") &&
        singleAndroidRangeHeader(headers, "Content-Length")?.toLongOrNull() != remaining) return null
    if (hasHeader(headers, "Content-Encoding") &&
        singleAndroidRangeHeader(headers, "Content-Encoding")?.equals("identity", true) != true) return null
    return AndroidChunkResponseProof(extent, remaining, eTag)
}

/** Never write bytes beyond the validated suffix, even for a chunked response. */
internal class BoundedAndroidChunkOutput(private val delegate: OutputStream, private var remaining: Long) : OutputStream() {
    var overflowed: Boolean = false
        private set
    override fun write(value: Int) {
        if (remaining < 1L) reject()
        delegate.write(value)
        remaining--
    }
    override fun write(bytes: ByteArray, offset: Int, length: Int) {
        if (length.toLong() > remaining) reject()
        delegate.write(bytes, offset, length)
        remaining -= length.toLong()
    }
    private fun reject(): Nothing {
        overflowed = true
        throw IOException("Range response exceeded its verified extent")
    }
    override fun flush() = delegate.flush()
    override fun close() = delegate.close()
}

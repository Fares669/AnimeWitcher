#!/usr/bin/env python3
"""Exercise the exact Android VideoController watcher/lifecycle code on a host JVM.

The scheduler/ExoPlayer are deterministic stand-ins for platform boundaries.
Every watcher, its sampling, and the relevant play/close/seek/loading/dispose
method is extracted unchanged from the checked-out Kotlin source, not copied
as a test implementation. Run on the pinned stock tree with --stock, and on
the changed tree without it. A separate Android plugin compile is required.
"""
from pathlib import Path
import argparse
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SOURCE = (
    ROOT / "packages/video_view/android/src/main/kotlin/dev/xx/video_view"
    / "VideoViewPlugin.kt"
)


def extract(source: str, prefix: str) -> str:
    """Extract one brace-balanced declaration, preserving its actual source."""
    assert source.count(prefix) == 1, f"Missing/ambiguous declaration: {prefix}"
    start = source.index(prefix)
    brace = source.index("{", start)
    depth = 0
    quote = None
    index = brace
    while index < len(source):
        ch = source[index]
        if quote is not None:
            if ch == "\\":
                index += 2
                continue
            if ch == quote:
                quote = None
        elif source.startswith("//", index):
            end = source.find("\n", index)
            index = end if end >= 0 else len(source)
            continue
        elif source.startswith("/*", index):
            end = source.index("*/", index + 2)
            index = end + 2
            continue
        elif ch in ('"', "'"):
            quote = ch
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return source[start : index + 1]
        index += 1
    raise AssertionError(f"Unterminated declaration: {prefix}")


STUBS = r'''
private object Player {
    const val STATE_IDLE = 1
    const val STATE_BUFFERING = 2
    const val STATE_READY = 3
    const val STATE_ENDED = 4
}
private object C {
    const val TIME_UNSET = -1L
    const val TRACK_TYPE_AUDIO = 1
    const val TRACK_TYPE_TEXT = 3
    const val ROLE_FLAG_TRICK_PLAY = 16
}
private enum class SeekParameters { CLOSEST_SYNC, EXACT }
private class PlaybackParameters(val speed: Float = 1f) {
    fun withSpeed(speed: Float) = PlaybackParameters(speed)
}
private class TrackParameters {
    val overrides = emptyMap<Int, Int>()
    fun buildUpon() = this
    fun clearOverrides() = this
    fun build() = this
}
private class Format {
    val roleFlags = 0
    val label: String? = null
    val language: String? = null
    val codecs: String? = null
    val sampleMimeType: String? = null
    val channelCount = 0
    val sampleRate = 0
    val averageBitrate = 0
    val bitrate = 0
}
private class TrackGroup {
    val type = C.TRACK_TYPE_AUDIO
    val length = 0
    fun isTrackSupported(index: Int, allowExceedsCapabilities: Boolean) = false
    fun getTrackFormat(index: Int) = Format()
}
private class Tracks {
    val groups = emptyList<TrackGroup>()
}
private class Timeline {
    class Window(var durationMs: Long = 0L)
    val isEmpty = false
    fun getWindow(index: Int, window: Window): Window {
        window.durationMs = 9000L
        return window
    }
}
private class Sink {
    val events = mutableListOf<Map<String, Any?>>()
    var ended = false
    fun success(map: Map<String, Any?>) { events.add(map) }
    fun endOfStream() { ended = true }
    fun positions() = events.filter { it["event"] == "position" }
        .map { it["value"] as Long }
    fun buffers() = events.filter { it["event"] == "buffer" }
        .map { it["end"] as Long }
}
private class FakeHandler {
    data class Job(val due: Long, val serial: Long, val callback: Runnable)
    private val jobs = mutableListOf<Job>()
    var now = 0L
        private set
    var posts = 0
        private set
    var executions = 0
        private set
    val pending get() = jobs.size

    fun postDelayed(callback: Runnable, delay: Long): Boolean {
        jobs.add(Job(now + delay, posts.toLong(), callback))
        posts++
        return true
    }
    fun removeCallbacks(callback: Runnable) {
        jobs.removeAll { it.callback === callback }
    }
    fun removeCallbacksAndMessages(token: Any?) { jobs.clear() }
    fun advanceTo(target: Long) {
        check(target >= now)
        while (true) {
            val job = jobs.minWithOrNull(compareBy<Job> { it.due }.thenBy { it.serial })
                ?: break
            if (job.due > target) break
            jobs.remove(job)
            now = job.due
            executions++
            check(executions < 2000) { "unexpected unbounded watcher chain" }
            job.callback.run()
        }
        now = target
    }
}
private class FakeExo {
    var rawPosition = 0L
    var rawBuffer = 0L
    var positionReads = 0
    var bufferReads = 0
    val currentPosition: Long get() {
        positionReads++
        return rawPosition
    }
    val bufferedPosition: Long get() {
        bufferReads++
        return rawBuffer
    }
    var isCurrentMediaItemLive = false
    val isCurrentMediaItemSeekable = true
    val currentTimeline = Timeline()
    val currentMediaItemIndex = 0
    val currentTracks = Tracks()
    val duration = 8000L
    var playbackParameters = PlaybackParameters()
    var trackSelectionParameters = TrackParameters()
    var playbackState = Player.STATE_IDLE
    var playWhenReady = false
    var volume = 1f
    var isLoading = false
    var released = false
    fun setSeekParameters(value: SeekParameters) {}
    fun seekTo(pos: Long) { rawPosition = pos }
    fun stop() { playbackState = Player.STATE_IDLE; isLoading = false }
    fun clearMediaItems() { rawPosition = 0L; rawBuffer = 0L }
    fun release() { released = true }
}
private class FakePlugin {
    fun requestKeepScreenOn(id: Int, enabled: Boolean) {}
}
private class FakeEventChannel {
    fun setStreamHandler(handler: Any?) {}
}
private open class Listener {
    open fun onPlaybackStateChanged(playbackState: Int) {}
    open fun onIsLoadingChanged(isLoading: Boolean) {}
}
private class Fixture : Listener() {
    val exoPlayer = FakeExo()
    val handler = FakeHandler()
    val sink = Sink()
    private val plugin = FakePlugin()
    private val eventChannel = FakeEventChannel()
    private val id = 1
    private val surfaceProducer = Any()
    private val subSurfaceProducer = Any()
    private var speed = 1F
    private var volume = 1F
    private var looping = false
    private var eventSink: Sink? = sink
    private var retryCount = 0
    private var source: String? = null
    private var seeking = false
    private var networking = false
    private var keepScreenOn = false
    private var hasVideo = false
    private fun clearSubtitle() {}
    private fun tryRelease(surface: Any) {}

    // Only the media source construction is mocked; use the extracted close,
    // playback-state callback and play/seek/loading methods for all scheduling.
    fun ready(name: String, live: Boolean = false, network: Boolean = false) {
        close()
        source = name
        networking = network
        state = 1U
        exoPlayer.isCurrentMediaItemLive = live
        exoPlayer.playbackState = Player.STATE_READY
        onPlaybackStateChanged(Player.STATE_READY)
    }
    fun loading(value: Boolean) {
        exoPlayer.isLoading = value
        onIsLoadingChanged(value)
    }
    fun finishSeek() {
        onPlaybackStateChanged(Player.STATE_READY)
    }
'''

EXERCISES = r'''
}

fun main(args: Array<String>) {
    check(args.size == 1 && args[0] in listOf("stock", "candidate"))
    val stock = args[0] == "stock"
    val f = Fixture()

    // Three replacements finish before the first 100 ms VOD tick.
    f.ready("one")
    f.play()
    for ((at, name) in listOf(10L to "two", 20L to "three", 30L to "four")) {
        f.handler.advanceTo(at)
        f.ready(name)
        f.play()
    }
    val positionPending = f.handler.pending
    check(positionPending == if (stock) 4 else 1)
    val beforePosition = f.exoPlayer.positionReads
    val beforePositionWake = f.handler.executions
    f.exoPlayer.rawPosition = 500L
    f.handler.advanceTo(130L)
    f.exoPlayer.rawPosition = 600L
    f.handler.advanceTo(230L)
    val positionReads = f.exoPlayer.positionReads - beforePosition
    val positionWakes = f.handler.executions - beforePositionWake
    check(positionReads == if (stock) 8 else 2)
    check(positionWakes == positionReads)
    check(f.handler.pending == positionPending)
    check(f.sink.positions() == listOf(500L, 600L))

    // Preserve the final pending position sample on pause, and a paused seek
    // emits its new position immediately without starting another watcher.
    f.handler.advanceTo(235L)
    f.pause()
    f.exoPlayer.rawPosition = 650L
    f.handler.advanceTo(330L)
    check(f.handler.pending == 0)
    check(f.sink.positions() == listOf(500L, 600L, 650L))
    f.seekTo(700L, false)
    f.finishSeek()
    check(f.handler.pending == 0)
    check(f.sink.positions().last() == 700L)
    check(f.sink.events.count { it["event"] == "seekEnd" } == 1)

    f.handler.advanceTo(335L)
    f.play()
    f.exoPlayer.rawPosition = 800L
    f.handler.advanceTo(434L)
    check(f.sink.positions().last() == 700L)
    f.handler.advanceTo(435L)
    check(f.sink.positions().last() == 800L)
    check(f.handler.pending == 1)
    f.handler.advanceTo(440L)
    f.close()
    val beforeClosed = f.handler.executions
    f.handler.advanceTo(540L)
    val closedPositionWakes = f.handler.executions - beforeClosed
    check(closedPositionWakes == if (stock) 1 else 0)
    check(f.handler.pending == 0)
    check(f.sink.positions() == listOf(500L, 600L, 650L, 700L, 800L))
    f.dispose()

    // A nonbuffered live source still uses the original 250 ms period and
    // reports its live window duration, with no buffer watcher.
    val live = Fixture()
    live.ready("live", live = true, network = true)
    live.play()
    live.loading(true)
    live.exoPlayer.rawPosition = 123L
    live.handler.advanceTo(249L)
    check(live.sink.positions().isEmpty())
    check(live.handler.pending == 1)
    live.handler.advanceTo(250L)
    check(live.sink.positions() == listOf(123L))
    check(live.sink.events.last()["duration"] == 9000L)
    check(live.handler.pending == 1)
    live.pause()
    live.exoPlayer.rawPosition = 124L
    live.handler.advanceTo(500L)
    check(live.sink.positions() == listOf(123L, 124L))
    check(live.handler.pending == 0)
    check(live.sink.buffers().isEmpty())
    live.dispose()

    val b = Fixture()
    b.ready("buffered", network = true)
    // Let the one paused initial position watcher finish first.
    b.handler.advanceTo(100L)
    check(b.handler.pending == 0)
    b.loading(true)
    b.handler.advanceTo(110L)
    b.exoPlayer.rawBuffer = 1000L
    b.loading(false) // final buffer sample, no pending work needed
    b.handler.advanceTo(120L)
    b.loading(true)
    b.handler.advanceTo(130L)
    b.exoPlayer.rawBuffer = 2000L
    b.loading(false)
    b.handler.advanceTo(140L)
    b.loading(true)
    val bufferPending = b.handler.pending
    check(bufferPending == if (stock) 3 else 1)
    val beforeBuffer = b.exoPlayer.bufferReads
    val beforeBufferWake = b.handler.executions
    b.exoPlayer.rawBuffer = 3000L
    b.handler.advanceTo(240L)
    b.exoPlayer.rawBuffer = 4000L
    b.handler.advanceTo(340L)
    val bufferReads = b.exoPlayer.bufferReads - beforeBuffer
    val bufferWakes = b.handler.executions - beforeBufferWake
    check(bufferReads == if (stock) 6 else 2)
    check(bufferWakes == bufferReads)
    check(b.handler.pending == bufferPending)
    b.handler.advanceTo(345L)
    b.exoPlayer.rawBuffer = 4500L
    b.loading(false)
    check(b.sink.buffers() == listOf(1000L, 2000L, 3000L, 4000L, 4500L))
    val beforeIdle = b.handler.executions
    b.handler.advanceTo(450L)
    val idleBufferWakes = b.handler.executions - beforeIdle
    check(idleBufferWakes == if (stock) 3 else 0)
    check(b.handler.pending == 0)

    b.loading(true)
    b.handler.advanceTo(460L)
    b.close()
    val beforeClosedBuffer = b.handler.executions
    b.handler.advanceTo(550L)
    val closedBufferWakes = b.handler.executions - beforeClosedBuffer
    check(closedBufferWakes == if (stock) 1 else 0)
    check(b.handler.pending == 0)
    check(b.sink.buffers() == listOf(1000L, 2000L, 3000L, 4000L, 4500L))
    b.dispose()

    val dying = Fixture()
    dying.ready("dispose", network = true)
    dying.play()
    dying.loading(true)
    check(dying.handler.pending == 2)
    dying.dispose()
    check(dying.exoPlayer.released && dying.sink.ended)
    check(dying.handler.pending == 0)
    val beforeDisposed = dying.handler.executions
    dying.handler.advanceTo(1000L)
    check(dying.handler.executions == beforeDisposed)

    println("C26_ANDROID_WATCHERS position_pending=$positionPending " +
        "position_reads=$positionReads position_wakes=$positionWakes " +
        "buffer_pending=$bufferPending buffer_reads=$bufferReads " +
        "buffer_wakes=$bufferWakes idle_buffer_wakes=$idleBufferWakes " +
        "closed_position_wakes=$closedPositionWakes closed_buffer_wakes=$closedBufferWakes")
}
'''


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    source = SOURCE.read_text(encoding="utf-8")
    fields = []
    for field in ("position", "watching", "buffering", "bufferPosition", "state"):
        prefix = f"\tprivate var {field} = "
        matches = [line for line in source.splitlines() if line.startswith(prefix)]
        assert len(matches) == 1, f"Missing/ambiguous field: {field}"
        fields.append(matches[0])
    methods = []
    candidate_only = [
        "\tprivate val bufferWatchTick: Runnable = Runnable",
        "\tprivate fun stopBufferWatcher()",
        "\tprivate val positionWatchTick: Runnable = Runnable",
        "\tprivate fun stopPositionWatcher()",
    ]
    for prefix in candidate_only:
        if args.stock:
            assert prefix not in source, f"Stock probe unexpectedly found {prefix}"
        else:
            methods.append(extract(source, prefix))
    for prefix in (
        "\tfun dispose()",
        "\tfun close(): Any?",
        "\tfun play(): Any?",
        "\tfun pause(): Any?",
        "\tfun seekTo(pos: Long, fast: Boolean): Any?",
        "\tprivate fun seek(pos: Long, fast: Boolean)",
        "\tprivate fun seekEnd()",
        "\tprivate fun loadEnd()",
        "\tprivate fun justSetSpeed(spd: Float)",
        "\tprivate fun justPlay()",
        "\tprivate fun startBuffering()",
        "\tprivate fun watchBuffer()",
        "\tprivate fun startWatcher()",
        "\tprivate fun watchPosition()",
        "\toverride fun onPlaybackStateChanged(playbackState: Int)",
        "\toverride fun onIsLoadingChanged(isLoading: Boolean)",
    ):
        methods.append(extract(source, prefix))
    with tempfile.TemporaryDirectory(prefix="aw-android-watchers-") as directory:
        kotlin = Path(directory) / "Fixture.kt"
        jar = Path(directory) / "fixture.jar"
        kotlin.write_text(
            STUBS + "\n".join(fields + methods) + EXERCISES,
            encoding="utf-8",
        )
        subprocess.run(
            ["kotlinc", str(kotlin), "-include-runtime", "-d", str(jar)],
            check=True,
            timeout=90,
        )
        subprocess.run(
            ["java", "-jar", str(jar), "stock" if args.stock else "candidate"],
            check=True,
            timeout=15,
        )


if __name__ == "__main__":
    main()

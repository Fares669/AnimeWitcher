#!/usr/bin/env python3
"""Paired real native Gopeed TaskEvent serializer/allocator witness.

Use the existing clean pinned Gopeed checkout and Go compiler. Actual
emitEvent, listener callbacks and the Go JSON standard library run in a
disposable assembled module, not a generated serializer replica. Race
and optimized allocator gates run without instrumentation. No started
engine, files, network, or actual downloads. Android/iOS app builds are
separate required gates.
"""
import argparse
from pathlib import Path
import sys
import tempfile

sys.dont_write_bytecode = True
from gopeed_event_metadata_probe import ROOT, assemble, output, pin_values, run
from gopeed_point_filter_probe import only_line


PROBE_SOURCE = """
package slim

import "sync/atomic"

var c43ProbeMarshal, c43ProbeEncode, c43ProbePayload atomic.Uint64

func c43Reset() {
    c43ProbeMarshal.Store(0)
    c43ProbeEncode.Store(0)
    c43ProbePayload.Store(0)
}
"""


PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
)

const c43Stock = STOCK_VARIANT

func c43Report(t *testing.T, phase string, count, payload int) {
    t.Helper()
    var marshal, encode uint64
    if c43Stock { marshal = uint64(count) } else { encode = uint64(count) }
    gotMarshal, gotEncode, gotBytes := c43ProbeMarshal.Load(), c43ProbeEncode.Load(), c43ProbePayload.Load()
    if gotMarshal != marshal || gotEncode != encode || gotBytes != uint64(payload) {
        t.Fatalf("%s actual marshal/encode/completed wire bytes got %d/%d/%d, want %d/%d/%d",
            phase, gotMarshal, gotEncode, gotBytes, marshal, encode, payload)
    }
    fmt.Printf("C43_EVENT_COUNTS VARIANT %s %d %d %d\\n", phase, gotMarshal, gotEncode, gotBytes)
}

func TestEventSerializerProgressWitness(t *testing.T) {
    c43Reset()
    count, digest := eventLiteralProgressFixture(t)
    payload := 2048 * (len(eventMetadataVideoWire) + len(eventMetadataMangaWire))
    c43Report(t, "progress", count, payload)
    fmt.Printf("C43_EVENT_INSTRUMENTED_PROGRESS_WIRE %d %s\\n", count, digest)
}

func TestEventSerializerSizeWitness(t *testing.T) {
    c43Reset()
    count, payload, digest := eventSerializerSizeFixture(t)
    c43Report(t, "sizes", count, payload)
    fmt.Printf("C43_EVENT_INSTRUMENTED_SIZE_WIRE %d %d %s\\n", count, payload, digest)
}

func TestEventSerializerReentrantWitness(t *testing.T) {
    c43Reset()
    count, payload, digest := eventSerializerReentrantFixture(t)
    c43Report(t, "reentrant", count, payload)
    fmt.Printf("C43_EVENT_INSTRUMENTED_REENTRANT_WIRE %d %d %s\\n", count, payload, digest)
}
"""


def instrument_source(source: str, stock: bool) -> str:
    first = "func (e *Engine) emitEvent(mask TaskEventMask, task *Task, err error) {"
    last = "\nfunc (e *Engine) Stop()"
    assert source.count(first) == source.count(last) == 1
    i, j = source.index(first), source.index(last)
    assert i < j
    method = source[i:j]
    old = """	data, marshalErr := json.Marshal(ev)
	if marshalErr != nil {
		return
	}
"""
    new = """	var payload strings.Builder
	if marshalErr := json.NewEncoder(&payload).Encode(ev); marshalErr != nil {
		return
	}
"""
    if stock:
        assert method.count(old) == 1 and new not in method
        assert method.count("listener(string(data))") == 1
        method = method.replace(
            old, old + "	c43ProbeMarshal.Add(1)\n\tc43ProbePayload.Add(uint64(len(data)))\n"
        )
    else:
        assert method.count(new) == 1 and old not in method
        assert method.count('listener(strings.TrimSuffix(payload.String(), "\\n"))') == 1
        # Read the actual completed local builder without mutating or
        # consuming it. Default Encode must produce one trailing LF.
        method = method.replace(
            new, new + '''	c43ProbeEncode.Add(1)
	if payload.Len() == 0 || !strings.HasSuffix(payload.String(), "\\n") {
		panic("TaskEvent encoder must produce a trailing LF")
	}
	c43ProbePayload.Add(uint64(payload.Len() - 1))
'''
        )
    return source[:i] + method + source[j:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version
    variant = "stock" if args.stock else "candidate"

    with tempfile.TemporaryDirectory(prefix="gopeed-event-serializer-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)
        wire = run(
            module, "-race", "-run",
            "^Test(EventSerializer(SizeWork|ReentrantWork|ConcurrentEmit)|"
            "EventLiteral(ProgressWork|ControlWork|ConcurrentReplacement)|"
            "EventMetadata(WireWork|Fallbacks|ConcurrentSnapshot))$",
        )
        progress = only_line(wire, "C42_EVENT_WIRE")
        controls = only_line(wire, "C42_EVENT_CONTROL_WIRE")
        sizes = only_line(wire, "C43_EVENT_SIZE_WIRE")
        reentrant = only_line(wire, "C43_EVENT_REENTRANT_WIRE")
        assert progress.split()[1] == "4096" and controls.split()[1] == "8"
        assert sizes.split()[1] == "77" and reentrant.split()[1] == "4"
        assert only_line(wire, "C43_EVENT_CONCURRENT") == "C43_EVENT_CONCURRENT 1024 1024"

        # Actual optimized Go allocator on the full emission path, never
        # with source-level counters or fake allocation calculations.
        allocation = run(module, "-run", "^TestEventSerializerAllocationWork$")
        for name in ("video", "manga", "large", "tiny", "ignored"):
            fields = only_line(allocation, f"C43_EVENT_ALLOC {name}").split()
            assert len(fields) == 5 and all(int(v) >= 0 for v in fields[2:]), fields
            if name == "ignored":
                assert fields[2:] == ["0", "0", "0"], fields
            else:
                assert int(fields[4]) > 0, fields

        # Proof of actual invocation counts/serialized bytes in a separate
        # disposable source pass; no hooks in the shipped Go source.
        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "event_serializer_probe_injected.go"
        fixture = package / "event_serializer_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        fixture.write_text(
            PROBE_TEST.replace("STOCK_VARIANT", "true" if args.stock else "false")
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestEventSerializer(ProgressWitness|SizeWitness|ReentrantWitness)$")
        for phase, n in (("progress", 4096), ("sizes", 77), ("reentrant", 4)):
            fields = only_line(counts, f"C43_EVENT_COUNTS {variant} {phase}").split()
            assert len(fields) == 6 and int(fields[-1]) > 0, fields
            assert fields[3:5] == ([str(n), "0"] if args.stock else ["0", str(n)]), fields
        assert only_line(counts, "C43_EVENT_INSTRUMENTED_PROGRESS_WIRE") == progress.replace(
            "C42_EVENT_WIRE ", "C43_EVENT_INSTRUMENTED_PROGRESS_WIRE "
        )
        assert only_line(counts, "C43_EVENT_INSTRUMENTED_SIZE_WIRE") == sizes.replace(
            "C43_EVENT_SIZE_WIRE ", "C43_EVENT_INSTRUMENTED_SIZE_WIRE "
        )
        assert only_line(counts, "C43_EVENT_INSTRUMENTED_REENTRANT_WIRE") == reentrant.replace(
            "C43_EVENT_REENTRANT_WIRE ", "C43_EVENT_INSTRUMENTED_REENTRANT_WIRE "
        )


if __name__ == "__main__":
    main()

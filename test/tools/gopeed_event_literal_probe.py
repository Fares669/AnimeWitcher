#!/usr/bin/env python3
"""Paired real native Gopeed event type literal/allocator witness.

Requires the existing clean pinned upstream Gopeed checkout and toolchain.
Real event emission, JSON and listener callbacks run in an isolated assembled
module. No running engine/downloads/network or persistent data. Measure the
optimized Go allocator before adding temporary source counters. Representative
Android/iOS build gates remain separate.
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

var c42ProbeConcats, c42ProbeTypes atomic.Uint64

func c42Concat(key string) string {
    c42ProbeConcats.Add(1)
    c42ProbeTypes.Add(1)
    return "task." + key
}

func c42Literal(eventType string) string {
    c42ProbeTypes.Add(1)
    return eventType
}

func c42Reset() {
    c42ProbeConcats.Store(0)
    c42ProbeTypes.Store(0)
}
"""


PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
)

const c42Stock = STOCK_VARIANT

func c42Report(t *testing.T, phase string, count int) {
    t.Helper()
    var expectedConcats uint64
    if c42Stock { expectedConcats = uint64(count) }
    concats, types := c42ProbeConcats.Load(), c42ProbeTypes.Load()
    if concats != expectedConcats || types != uint64(count) {
        t.Fatalf("%s actual event concatenations/types got %d/%d, want %d/%d",
            phase, concats, types, expectedConcats, count)
    }
    fmt.Printf("C42_EVENT_COUNTS VARIANT %s %d %d\\n", phase, concats, types)
}

func TestEventLiteralProgressWitness(t *testing.T) {
    c42Reset()
    count, wire := eventLiteralProgressFixture(t)
    c42Report(t, "progress", count)
    fmt.Printf("C42_EVENT_INSTRUMENTED_WIRE %d %s\\n", count, wire)
}

func TestEventLiteralControlWitness(t *testing.T) {
    c42Reset()
    count, wire := eventLiteralControlFixture(t)
    c42Report(t, "controls", count)
    fmt.Printf("C42_EVENT_INSTRUMENTED_CONTROL_WIRE %d %s\\n", count, wire)
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = "func (e *Engine) emitEvent(mask TaskEventMask, task *Task, err error) {"
    end = "\nfunc (e *Engine) Stop()"
    assert source.count(start) == source.count(end) == 1
    i, j = source.index(start), source.index(end)
    assert i < j
    method = source[i:j]
    old = 'Type:   "task." + key,'
    new = 'Type:   eventType,'
    if stock:
        assert method.count(old) == 1 and new not in method
        for name in ("done", "error", "start", "progress", "pause", "delete"):
            assert method.count(f'key = "{name}"') == 1
        # The counter wraps the exact actual old concatenation expression.
        method = method.replace(old, "Type:   c42Concat(key),")
    else:
        assert method.count(new) == 1 and old not in method
        for name in ("done", "error", "start", "progress", "pause", "delete"):
            assert method.count(f'eventType = "task.{name}"') == 1
        method = method.replace(new, "Type:   c42Literal(eventType),")
    return source[:i] + method + source[j:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version
    variant = "stock" if args.stock else "candidate"

    with tempfile.TemporaryDirectory(prefix="gopeed-event-literal-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)

        wire = run(
            module, "-race", "-run",
            "^Test(EventLiteral(ProgressWork|ControlWork|ConcurrentReplacement)|"
            "EventMetadata(WireWork|Fallbacks|ConcurrentSnapshot))$",
        )
        progress = only_line(wire, "C42_EVENT_WIRE")
        controls = only_line(wire, "C42_EVENT_CONTROL_WIRE")
        assert progress.split()[1] == "4096"
        assert controls.split()[1] == "8"

        # Actual optimized Go allocator; no measurement hooks/counters.
        allocations = run(module, "-run", "^TestEventLiteralAllocationWork$")
        for name in ("video", "manga", "ignored"):
            fields = only_line(allocations, f"C42_EVENT_ALLOC {name}").split()
            assert len(fields) == 4 and all(int(v) >= 0 for v in fields[2:]), fields
            if name == "ignored":
                assert fields[2:] == ["0", "0"], fields

        # Separate temporary source instrumentation; never use these
        # instrumented allocations to claim allocator savings.
        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "event_literal_probe_injected.go"
        fixture = package / "event_literal_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        fixture.write_text(
            PROBE_TEST.replace("STOCK_VARIANT", "true" if args.stock else "false")
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestEventLiteral(ProgressWitness|ControlWitness)$")
        for phase, count in (("progress", 4096), ("controls", 8)):
            concatenations = count if args.stock else 0
            assert only_line(counts, f"C42_EVENT_COUNTS {variant} {phase}") == (
                f"C42_EVENT_COUNTS {variant} {phase} {concatenations} {count}"
            )
        assert only_line(counts, "C42_EVENT_INSTRUMENTED_WIRE") == progress.replace(
            "C42_EVENT_WIRE ", "C42_EVENT_INSTRUMENTED_WIRE "
        )
        assert only_line(counts, "C42_EVENT_INSTRUMENTED_CONTROL_WIRE") == controls.replace(
            "C42_EVENT_CONTROL_WIRE ", "C42_EVENT_INSTRUMENTED_CONTROL_WIRE "
        )


if __name__ == "__main__":
    main()

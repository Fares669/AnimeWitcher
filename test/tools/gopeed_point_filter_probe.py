#!/usr/bin/env python3
"""Paired actual native Gopeed point-filter tests and source-work counters.

Use the same authorized clean pinned upstream as the native build helper.
Reuses the prior probe's identical slim assembly; all temporary instrumentation
stays in a disposable module. This host test does not replace native Android
and iOS compilation, nor measure whole-device memory or CPU utilization.
"""
import argparse
from pathlib import Path
import sys
import tempfile

sys.dont_write_bytecode = True
from gopeed_event_metadata_probe import ROOT, assemble, output, pin_values, run


PROBE_SOURCE = """
package slim

import "sync/atomic"

var c35ProbeVisits, c35ProbeLookups atomic.Uint64
"""

PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
)

func TestTaskPointFilterOperationWitness(t *testing.T) {
    c35ProbeVisits.Store(0)
    c35ProbeLookups.Store(0)
    trace := pointFilterWorkFixture(t)
    visits, lookups := c35ProbeVisits.Load(), c35ProbeLookups.Load()
    if visits != WANT_VISITS || lookups != WANT_LOOKUPS {
        t.Fatalf("actual visits/point lookups: got %d/%d, want %d/%d",
            visits, lookups, WANT_VISITS, WANT_LOOKUPS)
    }
    fmt.Printf("C35_FILTER_COUNTS VARIANT %d %d\\n", visits, lookups)
    fmt.Printf("C35_FILTER_INSTRUMENTED_TRACE %d %x\\n", len(trace), pointFilterDigest(trace))
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = "func (e *Engine) filterTaskRefs(filter *TaskFilter) []*Task {"
    end = "\nfunc (e *Engine) GetTasksByFilter("
    assert source.count(start) == source.count(end) == 1
    first, last = source.index(start), source.index(end)
    assert first < last
    method = source[first:last]
    visit = "\tfor _, t := range e.tasks {\n"
    lookup = "\t\tt := e.tasks[filter.IDs[0]]\n"
    assert method.count(visit) == 1
    method = method.replace(visit, visit + "\t\tc35ProbeVisits.Add(1)\n")
    if stock:
        assert lookup not in method
    else:
        assert method.count(lookup) == 1
        method = method.replace(lookup, lookup + "\t\tc35ProbeLookups.Add(1)\n")
    return source[:first] + method + source[last:]


def only_line(stdout: str, prefix: str) -> str:
    lines = [line for line in stdout.splitlines() if line.startswith(prefix + " ")]
    assert len(lines) == 1, (prefix, lines)
    return lines[0]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version

    with tempfile.TemporaryDirectory(prefix="gopeed-point-filter-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)

        # True native package, race detector and event callbacks with an
        # isolated, finite in-memory task map. No live engine/storage started.
        wire = run(
            module, "-race", "-run",
            "^TestTaskPointFilter(WireWork|FiltersAndFreshness|Concurrent|Actions)$",
        )
        trace = only_line(wire, "C35_FILTER_TRACE")
        only_line(wire, "C35_FILTER_LIST_WIRE")
        only_line(wire, "C35_FILTER_ACTION_WIRE")

        # Actual B/op and allocations, deliberately before instrumentation.
        allocations = run(module, "-run", "^TestTaskPointFilterAllocationWork$")
        for kind in ("hit", "miss"):
            parts = only_line(allocations, f"C35_FILTER_ALLOC {kind}").split()
            assert len(parts) == 4 and all(int(v) >= 0 for v in parts[2:]), parts

        # Instrument only actual map visits and point lookups in production
        # source in this disposable module, retaining the exact same fixture.
        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "point_filter_probe_injected.go"
        fixture = package / "point_filter_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        visits, lookups = (2048 * 512, 0) if args.stock else (0, 512)
        variant = "stock" if args.stock else "candidate"
        fixture.write_text(
            PROBE_TEST.replace("WANT_VISITS", str(visits))
            .replace("WANT_LOOKUPS", str(lookups))
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestTaskPointFilterOperationWitness$")
        assert only_line(counts, "C35_FILTER_COUNTS") == f"C35_FILTER_COUNTS {variant} {visits} {lookups}"
        assert only_line(counts, "C35_FILTER_INSTRUMENTED_TRACE") == trace.replace(
            "C35_FILTER_TRACE ", "C35_FILTER_INSTRUMENTED_TRACE "
        )


if __name__ == "__main__":
    main()

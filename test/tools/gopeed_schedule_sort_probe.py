#!/usr/bin/env python3
"""Paired real native scheduleNext sort/allocator witness.

Uses the existing clean pinned upstream Gopeed checkout and optimized Go
toolchain. Real native scheduler, MemStorage and controlled unsupported
protocol tasks run in a disposable assembled module. No real fetcher,
network, download, file or started engine. Race/allocator tests precede
temporary exact source counters. Android/iOS native builds are separate.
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

var c44ProbeSchedules, c44ProbeVisits, c44ProbeWaiters, c44ProbeSorts atomic.Uint64

func c44Reset() {
    c44ProbeSchedules.Store(0)
    c44ProbeVisits.Store(0)
    c44ProbeWaiters.Store(0)
    c44ProbeSorts.Store(0)
}
"""


PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
)

const c44Stock = STOCK_VARIANT

func c44Report(t *testing.T, phase string, schedules, visits, waiters, candidateSorts uint64) {
    t.Helper()
    sorts := candidateSorts
    if c44Stock { sorts = schedules }
    gotSchedules, gotVisits, gotWaiters, gotSorts :=
        c44ProbeSchedules.Load(), c44ProbeVisits.Load(), c44ProbeWaiters.Load(), c44ProbeSorts.Load()
    if gotSchedules != schedules || gotVisits != visits || gotWaiters != waiters || gotSorts != sorts {
        t.Fatalf("%s actual scheduler/scan/selected/sort calls got %d/%d/%d/%d, want %d/%d/%d/%d",
            phase, gotSchedules, gotVisits, gotWaiters, gotSorts, schedules, visits, waiters, sorts)
    }
    fmt.Printf("C44_SCHEDULE_COUNTS VARIANT %s %d %d %d %d\\n",
        phase, gotSchedules, gotVisits, gotWaiters, gotSorts)
}

func TestScheduleSortBlockedWitness(t *testing.T) {
    for _, lane := range []struct {
        name string
        waiters, calls int
        candidateSorts uint64
    }{
        {"empty", 0, 4096, 0},
        {"single", 1, 512, 0},
        {"multiple", 3, 128, 128},
    } {
        c44Reset()
        wire := scheduleSortBlockedFixture(t, lane.waiters, lane.calls)
        c44Report(t,lane.name,uint64(lane.calls),
            uint64(lane.calls*(lane.waiters+4)),uint64(lane.calls*lane.waiters),lane.candidateSorts)
        fmt.Printf("C44_SCHEDULE_INSTRUMENTED_WIRE %s %d %s\\n",lane.name,lane.calls,wire)
    }
}

func TestScheduleSortStartWitness(t *testing.T) {
    for _, count := range []int{1, 3} {
        c44Reset()
        rows, digest := scheduleSortStartFixture(t,count)
        sorts := uint64(0)
        if count > 1 { sorts = 1 }
        // One initial call, then one actual follow-up schedule per failed
        // native runTask. Each follow-up still scans all rows but has no
        // live waiter because the initial call admitted them all.
        c44Report(t,fmt.Sprintf("start-%d", count),
            uint64(count+1),uint64((count+1)*(count+2)),uint64(count),sorts)
        fmt.Printf("C44_SCHEDULE_INSTRUMENTED_START_WIRE %d %d %s\\n", count,rows,digest)
    }
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = "func (e *Engine) scheduleNext() {\n"
    end = "\nfunc (e *Engine) startTask("
    assert source.count(start) == source.count(end) == 1
    first, last = source.index(start), source.index(end)
    assert first < last
    method = source[first:last]
    method = method.replace(start, start + "\tc44ProbeSchedules.Add(1)\n")
    scan = "\tfor _, t := range e.tasks {\n"
    selected = "\t\t\twaiting = append(waiting, t)\n"
    assert method.count(scan) == method.count(selected) == 1
    method = method.replace(scan, scan + "\t\tc44ProbeVisits.Add(1)\n")
    method = method.replace(selected, selected + "\t\t\tc44ProbeWaiters.Add(1)\n")
    old = "\n\tsort.Slice(waiting, func(i, j int) bool {"
    new = "\n\t\tsort.Slice(waiting, func(i, j int) bool {"
    guard = "\tif len(waiting) > 1 {\n"
    if stock:
        assert method.count(old) == 1 and new not in method and guard not in method
        method = method.replace(old, "\n\tc44ProbeSorts.Add(1)" + old)
    else:
        assert method.count(new) == method.count(guard) == 1 and old not in method
        method = method.replace(new, "\n\t\tc44ProbeSorts.Add(1)" + new)
    return source[:first] + method + source[last:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version
    variant = "stock" if args.stock else "candidate"

    with tempfile.TemporaryDirectory(prefix="gopeed-schedule-sort-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)
        wire = run(
            module, "-race", "-run",
            "^Test(ScheduleSort(BlockedWork|StartWork|ConcurrentBlocked)|"
            "DispatchActionParity|TaskPointFilter(Actions|FiltersAndFreshness|Concurrent))$",
        )
        blocked, starts = {}, {}
        for name, calls in (("empty", 4096), ("single", 512), ("multiple", 128)):
            blocked[name] = only_line(wire, f"C44_SCHEDULE_WIRE {name}")
            assert blocked[name].split()[2] == str(calls)
        for n in (1, 3):
            starts[n] = only_line(wire, f"C44_SCHEDULE_START_WIRE {n}")
            assert starts[n].split()[2] == str(n * 3)

        # Real optimized allocator measurements from unchanged source,
        # with capacity-blocked state checks outside the timed loop.
        allocation = run(module, "-run", "^TestScheduleSortAllocationWork$")
        for name in blocked:
            fields = only_line(allocation, f"C44_SCHEDULE_ALLOC {name}").split()
            assert len(fields) == 4 and all(int(v) >= 0 for v in fields[2:]), fields

        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "schedule_sort_probe_injected.go"
        fixture = package / "schedule_sort_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        fixture.write_text(
            PROBE_TEST.replace("STOCK_VARIANT", "true" if args.stock else "false")
            .replace("VARIANT", variant)
        )
        counts = run(module, "-race", "-run", "^TestScheduleSort(BlockedWitness|StartWitness)$")
        expected = {
            "empty": (4096, 16384, 0, 0),
            "single": (512, 2560, 512, 0),
            "multiple": (128, 896, 384, 128),
            "start-1": (2, 6, 1, 0),
            "start-3": (4, 20, 3, 1),
        }
        for name, (schedules, visits, waiters, sorts) in expected.items():
            want = (schedules, visits, waiters, schedules if args.stock else sorts)
            actual = only_line(counts, f"C44_SCHEDULE_COUNTS {variant} {name}")
            assert actual == (
                f"C44_SCHEDULE_COUNTS {variant} {name} " + " ".join(map(str, want))
            ), actual
        for name, original in blocked.items():
            assert only_line(counts, f"C44_SCHEDULE_INSTRUMENTED_WIRE {name}") == original.replace(
                "C44_SCHEDULE_WIRE ", "C44_SCHEDULE_INSTRUMENTED_WIRE "
            )
        for n, original in starts.items():
            assert only_line(counts, f"C44_SCHEDULE_INSTRUMENTED_START_WIRE {n}") == original.replace(
                "C44_SCHEDULE_START_WIRE ", "C44_SCHEDULE_INSTRUMENTED_START_WIRE "
            )


if __name__ == "__main__":
    main()

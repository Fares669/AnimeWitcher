#!/usr/bin/env python3
"""Paired actual native Gopeed task-result array/allocator witness.

Uses the existing clean pinned upstream and Go compiler. Real selection,
cloneSnapshot, MemStorage and native Dispatch exercise an isolated assembled
module; no running engine/fetcher, network, files, or real download data.
Race/optimized allocator tests run before temporary exact source counters.
Representative native Android/iOS application builds remain separate.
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

var c45ProbeCalls, c45ProbeSecondArrays, c45ProbeSecondSlots, c45ProbeClones atomic.Uint64

func c45Reset() {
    c45ProbeCalls.Store(0)
    c45ProbeSecondArrays.Store(0)
    c45ProbeSecondSlots.Store(0)
    c45ProbeClones.Store(0)
}
"""


PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
)

const c45Stock = STOCK_VARIANT

func c45Report(t *testing.T, phase string, calls, arrays, slots, clones uint64) {
    t.Helper()
    if c45Stock { arrays, slots = calls, clones }
    gotCalls, gotArrays, gotSlots, gotClones := c45ProbeCalls.Load(),
        c45ProbeSecondArrays.Load(), c45ProbeSecondSlots.Load(), c45ProbeClones.Load()
    if gotCalls != calls || gotArrays != arrays || gotSlots != slots || gotClones != clones {
        t.Fatalf("%s actual call/second-array/requested-pointer-slots/clone calls got %d/%d/%d/%d, want %d/%d/%d/%d",
            phase,gotCalls,gotArrays,gotSlots,gotClones,calls,arrays,slots,clones)
    }
    fmt.Printf("C45_TASK_RESULT_COUNTS VARIANT %s %d %d %d %d\\n",
        phase,gotCalls,gotArrays,gotSlots,gotClones)
}

func TestTaskResultSliceFullWitness(t *testing.T) {
    c45Reset()
    rows,digest := taskResultFullFixture(t)
    if rows != 262144 { t.Fatalf("unexpected full rows %d",rows) }
    c45Report(t,"full",128,0,0,uint64(rows))
    fmt.Printf("C45_TASK_RESULT_INSTRUMENTED_FULL_WIRE %d %s\\n",rows,digest)
}

func TestTaskResultSliceControlWitness(t *testing.T) {
    c45Reset()
    rows,digest := taskResultControlFixture(t)
    if rows != 6143 { t.Fatalf("unexpected control rows %d",rows) }
    // Sparse 2, no match 0, multi 3, dense 2042 and deleted 2047
    // retain their old exact-sized backing arrays, even when no result
    // slots are needed. Count source opportunities, not physical allocs.
    c45Report(t,"controls",9,5,4094,uint64(rows))
    fmt.Printf("C45_TASK_RESULT_INSTRUMENTED_CONTROL_WIRE %d %s\\n",rows,digest)
}
"""


def instrument_source(source: str, stock: bool) -> str:
    first = "func (e *Engine) GetTasksByFilter(filter *TaskFilter) []*Task {\n"
    last = "\nfunc (e *Engine) RuntimeStatus("
    assert source.count(first) == source.count(last) == 1
    i, j = source.index(first), source.index(last)
    assert i < j
    method = source[i:j]
    method = method.replace(first, first + "\tc45ProbeCalls.Add(1)\n")
    old = "\tout := make([]*Task, 0, len(refs))\n"
    new = "\t\tout = make([]*Task, len(refs))\n"
    old_clone = "\t\tout = append(out, t.cloneSnapshot())\n"
    new_clone = "\t\tout[i] = t.cloneSnapshot()\n"
    if stock:
        assert method.count(old) == method.count(old_clone) == 1
        assert new not in method and new_clone not in method
        method = method.replace(
            old, old + "\tc45ProbeSecondArrays.Add(1)\n\tc45ProbeSecondSlots.Add(uint64(len(refs)))\n"
        )
        method = method.replace(old_clone, old_clone + "\t\tc45ProbeClones.Add(1)\n")
    else:
        assert method.count(new) == method.count(new_clone) == 1
        assert old not in method and old_clone not in method
        assert method.count("\tif cap(refs) != len(refs) {\n") == 1
        method = method.replace(
            new, new + "\t\tc45ProbeSecondArrays.Add(1)\n\t\tc45ProbeSecondSlots.Add(uint64(len(refs)))\n"
        )
        method = method.replace(new_clone, new_clone + "\t\tc45ProbeClones.Add(1)\n")
    return source[:i] + method + source[j:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version
    variant = "stock" if args.stock else "candidate"

    with tempfile.TemporaryDirectory(prefix="gopeed-task-result-slice-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)
        wire = run(
            module, "-race", "-run",
            "^Test(TaskResultSlice(FullWork|ControlWork|DispatchAndIsolation|Concurrent)|"
            "TaskPointFilter(WireWork|FiltersAndFreshness|Concurrent|Actions)|"
            "Dispatch(RouteParity|ActionParity))$",
        )
        full = only_line(wire, "C45_TASK_RESULT_FULL_WIRE")
        controls = only_line(wire, "C45_TASK_RESULT_CONTROL_WIRE")
        actual_dispatch = only_line(wire, "C45_TASK_RESULT_DISPATCH_WIRE")
        assert full.split()[1] == "262144"
        assert controls.split()[1] == "6143"
        assert actual_dispatch.split()[1] == "6"
        assert only_line(wire, "C45_TASK_RESULT_CONCURRENT") == "C45_TASK_RESULT_CONCURRENT 512"

        # The genuine optimized Go allocator measures fully escaping result
        # slices and their actual cloned Task objects, with no counters.
        allocation = run(module, "-run", "^TestTaskResultSliceAllocationWork$")
        for name in ("full", "point", "sparse", "none", "multi", "deleted-full"):
            fields = only_line(allocation, f"C45_TASK_RESULT_ALLOC {name}").split()
            assert len(fields) == 4 and all(int(v) >= 0 for v in fields[2:]), fields

        # Record only actual clone calls and the second-slice make callsite
        # in a separate disposable module. Count requested slots, not
        # assumed physical allocations (e.g. an empty slice's make).
        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "task_result_slice_probe_injected.go"
        fixture = package / "task_result_slice_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        fixture.write_text(
            PROBE_TEST.replace("STOCK_VARIANT", "true" if args.stock else "false")
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestTaskResultSlice(FullWitness|ControlWitness)$")
        expected = {
            "full": (128, 128, 262144, 262144) if args.stock else (128, 0, 0, 262144),
            "controls": (9, 9, 6143, 6143) if args.stock else (9, 5, 4094, 6143),
        }
        for phase, values in expected.items():
            actual = only_line(counts, f"C45_TASK_RESULT_COUNTS {variant} {phase}")
            assert actual == (
                f"C45_TASK_RESULT_COUNTS {variant} {phase} " + " ".join(map(str, values))
            ), actual
        assert only_line(counts, "C45_TASK_RESULT_INSTRUMENTED_FULL_WIRE") == full.replace(
            "C45_TASK_RESULT_FULL_WIRE ", "C45_TASK_RESULT_INSTRUMENTED_FULL_WIRE "
        )
        assert only_line(counts, "C45_TASK_RESULT_INSTRUMENTED_CONTROL_WIRE") == controls.replace(
            "C45_TASK_RESULT_CONTROL_WIRE ", "C45_TASK_RESULT_INSTRUMENTED_CONTROL_WIRE "
        )


if __name__ == "__main__":
    main()

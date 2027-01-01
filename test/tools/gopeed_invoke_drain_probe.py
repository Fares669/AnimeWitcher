#!/usr/bin/env python3
"""Paired native executor drain-channel workload, real Go allocator/race test.

Requires the already-present clean pinned upstream Gopeed source and Go
toolchain. Only an isolated assembled module is used; no engine is started,
and no requests, files, credentials, or external service are accessed by its
fixtures. Android/iOS native application compilation is a separate gate.
"""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from gopeed_event_metadata_probe import ROOT, assemble, output, pin_values
from gopeed_point_filter_probe import only_line


PROBE_SOURCE = """
package nativebridge

import "sync/atomic"

var c39ProbeMakes, c39ProbeCloses, c39ProbeRuns atomic.Uint64

func c39Reset() {
    c39ProbeMakes.Store(0)
    c39ProbeCloses.Store(0)
    c39ProbeRuns.Store(0)
}
"""


PROBE_TEST = """
package nativebridge

import (
    "fmt"
    "runtime"
    "testing"
    "time"
)

func c39AwaitRuns(t *testing.T, want uint64) {
    t.Helper()
    deadline := time.Now().Add(10 * time.Second)
    for {
        completed := c39ProbeRuns.Load()
        if completed == want {
            return
        }
        if completed > want || time.Now().After(deadline) {
            t.Fatalf("actual run returns got %d, want %d", completed, want)
        }
        runtime.Gosched()
    }
}

func c39Report(t *testing.T, phase string, makes, closes, runs uint64) {
    t.Helper()
    c39AwaitRuns(t, runs)
    gotMakes, gotCloses, gotRuns := c39ProbeMakes.Load(), c39ProbeCloses.Load(), c39ProbeRuns.Load()
    if gotMakes != makes || gotCloses != closes || gotRuns != runs {
        t.Fatalf("%s native channel makes/closes/worker returns got %d/%d/%d, want %d/%d/%d",
            phase, gotMakes, gotCloses, gotRuns, makes, closes, runs)
    }
    fmt.Printf("C39_INVOKE_COUNTS VARIANT %s %d %d %d\\n", phase, gotMakes, gotCloses, gotRuns)
}

func TestInvokeDrainOrdinaryWitness(t *testing.T) {
    c39Reset()
    count, wire := invokeDrainOrdinaryFixture(t)
    c39Report(t, "ordinary", WANT_ORDINARY, WANT_ORDINARY, uint64(count))
    fmt.Printf("C39_INVOKE_INSTRUMENTED_WIRE %d %s\\n", count, wire)
}

func TestInvokeDrainControlWitness(t *testing.T) {
    c39Reset()
    count, wire, results := invokeDrainControlFixture(t, func() {
        // shared and the old forced request have returned; the resumed
        // wave is still held. Its waiter must not be released by old run.
        c39AwaitRuns(t, 2)
    })
    c39Report(t, "controls", WANT_CONTROL, WANT_CONTROL, uint64(count))
    // At this point every late/forced worker has actually returned from
    // the real run method, not just signaled its handler's release.
    if len(results) != 0 {
        t.Fatal("duplicate callback after actual worker return")
    }
    fmt.Printf("C39_INVOKE_INSTRUMENTED_CONTROL_WIRE %d %s\\n", count, wire)
}
"""


def run(module: Path, *flags: str) -> str:
    result = subprocess.run(
        ["go", "test", "-count=1", "-timeout=4m", "-v", *flags, "./bind/native"],
        cwd=module, text=True, capture_output=True, timeout=900,
    )
    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()
    return result.stdout


def instrument_source(source: str, stock: bool) -> str:
    def add_after(line: str, counter: str, count: int) -> None:
        nonlocal source
        assert source.count(line) == count, (line, count, source.count(line))
        indentation = line[:len(line) - len(line.lstrip("\t"))]
        source = source.replace(line, line + indentation + counter + ".Add(1)\n")

    constructor_make = "\tdrained := make(chan struct{})\n"
    constructor_close = "\tclose(drained)\n"
    if stock:
        add_after(constructor_make, "c39ProbeMakes", 1)
        add_after(constructor_close, "c39ProbeCloses", 1)
    else:
        assert constructor_make not in source and constructor_close not in source
    # The second stock make is in submit; the only candidate make is in
    # pauseAndWait. Natural and forced closes remain distinct call sites.
    add_after("\t\te.drained = make(chan struct{})\n", "c39ProbeMakes", 1)
    add_after("\t\t\tclose(e.drained)\n", "c39ProbeCloses", 1)
    # Match exact indentation, not the suffix of the nested natural close.
    stale_close = "\n\t\tclose(e.drained)\n"
    assert source.count(stale_close) == 1
    source = source.replace(stale_close, stale_close + "\t\tc39ProbeCloses.Add(1)\n")
    run_start = "func (e *invokeExecutor) run(task *invokeTask) {\n"
    assert source.count(run_start) == 1
    source = source.replace(run_start, run_start + "\tdefer c39ProbeRuns.Add(1)\n")
    return source


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version
    variant = "stock" if args.stock else "candidate"

    with tempfile.TemporaryDirectory(prefix="gopeed-invoke-drain-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)
        wire = run(module, "-race", "-run",
                   "^TestInvokeDrain(OrdinaryWork|ControlWork|PanicAndStop)$")
        ordinary = only_line(wire, "C39_INVOKE_WIRE")
        control = only_line(wire, "C39_INVOKE_CONTROL_WIRE")
        assert ordinary.split()[1] == "4224"
        assert control.split()[1] == "5"

        # Actual optimized Go allocator; never instrument this measurement.
        allocation = run(module, "-run", "^TestInvokeDrainAllocationWork$")
        parts = only_line(allocation, "C39_INVOKE_ALLOC serial").split()
        assert len(parts) == 4 and all(int(v) >= 0 for v in parts[2:]), parts

        package = module / "bind/native"
        invoke = package / "invoke.go"
        invoke.write_text(instrument_source(invoke.read_text(), args.stock))
        injected = package / "invoke_drain_probe_injected.go"
        fixture = package / "invoke_drain_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        ordinary_work, control_work = (4113, 6) if args.stock else (0, 4)
        fixture.write_text(
            PROBE_TEST.replace("WANT_ORDINARY", str(ordinary_work))
            .replace("WANT_CONTROL", str(control_work))
            .replace("VARIANT", variant)
        )
        # Instrumented control witness also runs the race detector, including
        # deterministic wait for stale native workers to actually return.
        counts = run(module, "-race", "-run", "^TestInvokeDrain(OrdinaryWitness|ControlWitness)$")
        assert only_line(counts, f"C39_INVOKE_COUNTS {variant} ordinary") == (
            f"C39_INVOKE_COUNTS {variant} ordinary {ordinary_work} {ordinary_work} 4224"
        )
        assert only_line(counts, f"C39_INVOKE_COUNTS {variant} controls") == (
            f"C39_INVOKE_COUNTS {variant} controls {control_work} {control_work} 5"
        )
        assert only_line(counts, "C39_INVOKE_INSTRUMENTED_WIRE") == ordinary.replace(
            "C39_INVOKE_WIRE ", "C39_INVOKE_INSTRUMENTED_WIRE "
        )
        assert only_line(counts, "C39_INVOKE_INSTRUMENTED_CONTROL_WIRE") == control.replace(
            "C39_INVOKE_CONTROL_WIRE ", "C39_INVOKE_INSTRUMENTED_CONTROL_WIRE "
        )


if __name__ == "__main__":
    main()

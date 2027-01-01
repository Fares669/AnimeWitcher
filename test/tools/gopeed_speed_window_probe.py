#!/usr/bin/env python3
"""Paired actual native Gopeed speed-window allocation and capacity probe.

Use the clean pinned Gopeed checkout also used by the native build. No
toolchain installation or checkout fetch here. The allocator and race tests
are uninstrumented; a separate disposable module pass witnesses real backing
growth/shrink and every live sample in arrival order. Native iOS/Android builds
remain required. These are native path allocations, not process RAM or FPS.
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

import "time"

const c36Ring = RING_VARIANT

type c36State struct {
    reference []speedSample
    pushes, growths, wrappedGrowths, shrinks, backing, peak, live int
}
var c36States = map[*Task]*c36State{}

func c36StateFor(task *Task) *c36State {
    state := c36States[task]
    if state == nil {
        state = &c36State{}
        c36States[task] = state
    }
    return state
}
func c36AfterPush(task *Task, full, wrapped bool, capacity int) {
    state := c36StateFor(task)
    state.pushes++
    if full {
        state.growths++
        if wrapped { state.wrappedGrowths++ }
        // A full slice's successful append/Grow allocates a new backing
        // array. Remember its capacity, not the stock front-sliced tail cap.
        state.backing = capacity
        state.peak = max(state.peak, capacity)
    }
}
func c36AfterTrim(task *Task, now time.Time, total int64, count, capacity int) {
    state := c36StateFor(task)
    if c36Ring && capacity < state.backing {
        state.shrinks++
        state.backing = capacity
    }
    if capacity > state.backing || state.backing < count {
        panic("invalid actual backing-capacity witness")
    }
    state.live = count
    state.reference = append(state.reference, speedSample{at:now, bytes:total})
    cutoff := now.Add(-3*time.Second)
    for len(state.reference) > 2 && state.reference[0].at.Before(cutoff) {
        state.reference = state.reference[1:]
    }
    if count != len(state.reference) {
        panic("changed number of live speed samples")
    }
    for i, want := range state.reference {
        ACTUAL_SAMPLE
        if got != want {
            panic("changed native speed sample arrival order")
        }
    }
}
"""

PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
    "time"
    "github.com/GopeedLab/gopeed/internal/fetcher"
)

func c36Report(t *testing.T, phase string, wantTasks, wantPushes, wantLive int) {
    t.Helper()
    pushes, growths, wrapped, shrinks, backing, peak, live := 0,0,0,0,0,0,0
    for _, state := range c36States {
        pushes += state.pushes
        growths += state.growths
        wrapped += state.wrappedGrowths
        shrinks += state.shrinks
        backing += state.backing
        peak += state.peak
        live += state.live
    }
    if len(c36States) != wantTasks || pushes != wantPushes || live != wantLive {
        t.Fatalf("%s actual tasks/pushes/live=%d/%d/%d, want %d/%d/%d",
            phase, len(c36States), pushes, live, wantTasks, wantPushes, wantLive)
    }
    if phase == "steady" {
        if c36Ring && (growths > wantTasks*8 || shrinks != 0 || backing > wantTasks*64) {
            t.Fatalf("unexpected steady ring churn: growths=%d shrinks=%d backing=%d", growths,shrinks,backing)
        }
        if !c36Ring && growths <= wantTasks*8 {
            t.Fatalf("stock workload did not exercise repeated backing growth: %d",growths)
        }
    }
    if c36Ring && phase == "burst-wrapped" && wrapped == 0 {
        t.Fatal("burst fixture did not exercise ring growth with a wrapped head")
    }
    if c36Ring && phase == "gap" && (backing > 16 || shrinks == 0) {
        t.Fatalf("retained an oversized burst capacity: %d shrinks=%d",backing,shrinks)
    }
    fmt.Printf("C36_SPEED_CAP VARIANT %s %d %d %d %d %d %d %d %d\\n",
        phase, len(c36States), pushes, growths, wrapped, shrinks, backing, peak, live)
}

func TestSpeedWindowCapacityWitness(t *testing.T) {
    origin := time.Unix(100,0).UTC()
    for _, n := range []int{1,3,9} {
        c36States = map[*Task]*c36State{}
        fixture := newSpeedWindowFixture(origin)
        for j:=1; j<=n; j++ {
            fixture.check(t, origin.Add(time.Duration(j)*350*time.Millisecond), fetcher.Progress{int64(j)}, nil)
        }
        c36Report(t,fmt.Sprintf("cold%d",n),1,n,n)
    }
    c36States = map[*Task]*c36State{}
    count, digest := speedWindowSteadyFixture(t)
    c36Report(t,"steady",speedWindowFixtureTasks,count,speedWindowFixtureTasks*9)
    fmt.Printf("C36_SPEED_INSTRUMENTED_STEADY_WIRE %d %s\\n",count,digest)

    c36States = map[*Task]*c36State{}
    count,digest = speedWindowBurstFixture(t,func(phase string) {
        switch phase {
        case "burst":
            c36Report(t,phase,1,1024,1024)
        case "burst-wrapped":
            c36Report(t,phase,1,3072,2048)
        case "gap":
            c36Report(t,phase,1,3074,2)
        case "recovered":
            c36Report(t,phase,1,3138,9)
        default:
            t.Fatalf("unexpected burst phase: %s",phase)
        }
    })
    fmt.Printf("C36_SPEED_INSTRUMENTED_BURST_WIRE %d %s\\n",count,digest)
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = "func (e *Engine) sampleProgress(task *Task, f fetcher.Fetcher, now time.Time) {"
    end = "\nfunc (e *Engine) failTask("
    assert source.count(start) == source.count(end) == 1
    first, last = source.index(start), source.index(end)
    assert first < last
    method = source[first:last]
    if stock:
        push = "\ttask.speedSamples = append(task.speedSamples, speedSample{at: now, bytes: total})\n"
        method = method.replace(push,
            "\tc36Full := len(task.speedSamples) == cap(task.speedSamples)\n" + push +
            "\tc36AfterPush(task, c36Full, false, cap(task.speedSamples))\n",
            1,
        )
        trim = "\tif len(task.speedSamples) >= 2 {"
        assert method.count(trim) == 1
        method = method.replace(trim,
            "\tc36AfterTrim(task, now, total, len(task.speedSamples), cap(task.speedSamples))\n" + trim)
    else:
        push = "\ttask.speedSamples.push(speedSample{at: now, bytes: total})\n"
        method = method.replace(push,
            "\tc36Full := task.speedSamples.len() == cap(task.speedSamples.values)\n"
            "\tc36Wrapped := c36Full && task.speedSamples.head != 0\n" + push +
            "\tc36AfterPush(task, c36Full, c36Wrapped, cap(task.speedSamples.values))\n",
            1,
        )
        trim = "\ttask.speedSamples.shrinkIfSparse()\n"
        assert method.count(trim) == 1
        method = method.replace(trim, trim +
            "\tc36AfterTrim(task, now, total, task.speedSamples.len(), cap(task.speedSamples.values))\n")
    assert method.count("c36AfterPush(") == method.count("c36AfterTrim(") == 1
    return source[:first] + method + source[last:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version

    with tempfile.TemporaryDirectory(prefix="gopeed-speed-window-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)
        wire = run(
            module, "-race", "-run",
            "^TestSpeedWindow(SteadyWire|EdgeWire|BurstWire|Reset|FinalSample|ConcurrentStatus)$",
        )
        steady = only_line(wire, "C36_SPEED_STEADY_WIRE")
        only_line(wire, "C36_SPEED_EDGE_WIRE")
        burst = only_line(wire, "C36_SPEED_BURST_WIRE")

        allocations = run(module, "-run", "^TestSpeedWindowAllocationWork$")
        assert int(only_line(allocations, "C36_SPEED_TASK_SIZE").split()[-1]) > 0
        for kind in ("warm", "cold1", "cold3", "cold9", "steady", "burst"):
            parts = only_line(allocations, f"C36_SPEED_ALLOC {kind}").split()
            assert len(parts) == 5 and all(float(v) >= 0 for v in parts[2:]), parts

        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "speed_window_probe_injected.go"
        fixture = package / "speed_window_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        actual = (
            "got := task.speedSamples[i]" if args.stock else
            "buffer := task.speedSamples.values[:cap(task.speedSamples.values)]\n"
            "        index := task.speedSamples.head + i\n"
            "        if index >= len(buffer) { index -= len(buffer) }\n"
            "        got := buffer[index]"
        )
        injected.write_text(
            PROBE_SOURCE.replace("RING_VARIANT", "false" if args.stock else "true")
            .replace("ACTUAL_SAMPLE", actual)
        )
        variant = "stock" if args.stock else "candidate"
        fixture.write_text(PROBE_TEST.replace("VARIANT", variant))
        counts = run(module, "-run", "^TestSpeedWindowCapacityWitness$")
        for phase in ("cold1","cold3","cold9","steady","burst","burst-wrapped","gap","recovered"):
            parts = only_line(counts, f"C36_SPEED_CAP {variant} {phase}").split()
            assert len(parts) == 11 and all(int(v) >= 0 for v in parts[3:]), parts
        assert only_line(counts, "C36_SPEED_INSTRUMENTED_STEADY_WIRE") == steady.replace(
            "C36_SPEED_STEADY_WIRE ", "C36_SPEED_INSTRUMENTED_STEADY_WIRE "
        )
        assert only_line(counts, "C36_SPEED_INSTRUMENTED_BURST_WIRE") == burst.replace(
            "C36_SPEED_BURST_WIRE ", "C36_SPEED_INSTRUMENTED_BURST_WIRE "
        )


if __name__ == "__main__":
    main()

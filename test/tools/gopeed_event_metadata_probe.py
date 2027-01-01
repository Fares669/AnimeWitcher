#!/usr/bin/env python3
"""Paired native Gopeed event metadata probe against the real slim package.

The caller must supply the existing, clean checkout of the pinned upstream
Gopeed commit. No fetching or toolchain installation happens here. The package
assembly mirrors scripts/build_libgopeed.sh. All source instrumentation and
native tests run only in a disposable assembled module. Native app compilation
(Android/iOS) remains a separate required gate.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PIN = ROOT / "native/gopeed/PIN"
SLIM = ROOT / "native/gopeed/slim"
PACKAGES = (
    "pkg/base",
    "pkg/util",
    "pkg/protocol/http",
    "internal/controller",
    "internal/fetcher",
    "internal/githubmirror",
    "internal/httpclient",
    "internal/logger",
    "internal/production",
    "internal/tempfiles",
    "internal/protocol/http",
    "internal/protocol/hls",
)


def pin_values() -> dict[str, str]:
    return dict(line.split("=", 1) for line in PIN.read_text().splitlines() if line)


def output(command: list[str], cwd: Path) -> str:
    return subprocess.check_output(command, cwd=cwd, text=True).strip()


def assemble(upstream: Path, module: Path) -> None:
    pin = pin_values()
    assert output(["git", "rev-parse", "HEAD"], upstream) == pin["GOPEED_COMMIT"]
    assert not output(["git", "status", "--porcelain", "--untracked-files=all"], upstream), (
        "Require an unmodified authorized upstream checkout"
    )
    for package in PACKAGES:
        destination = module / package
        shutil.copytree(upstream / package, destination, symlinks=True)
        for test in destination.rglob("*_test.go"):
            test.unlink()
    shutil.copytree(SLIM, module, dirs_exist_ok=True, symlinks=True)


def run(module: Path, *flags: str) -> str:
    result = subprocess.run(
        ["go", "test", "-count=1", "-timeout=4m", "-v", *flags, "./pkg/slim"],
        cwd=module, text=True, capture_output=True, timeout=900,
    )
    print(result.stdout, end="")
    print(result.stderr, end="")
    result.check_returncode()
    return result.stdout


PROBE_SOURCE = """
package slim

import "sync/atomic"

var c34ProbeMaps, c34ProbeCopies, c34ProbeReads atomic.Uint64

func c34ProbeReadLabel(labels map[string]string, key string) string {
    c34ProbeReads.Add(1)
    return labels[key]
}
"""

PROBE_TEST = """
package slim

import (
    "crypto/sha256"
    "fmt"
    "strings"
    "testing"
)

func TestEventMetadataOperationWitness(t *testing.T) {
    c34ProbeMaps.Store(0)
    c34ProbeCopies.Store(0)
    c34ProbeReads.Store(0)
    wire := eventMetadataProgressFixture(t)
    maps, copies, reads := c34ProbeMaps.Load(), c34ProbeCopies.Load(), c34ProbeReads.Load()
    if maps != WANT_MAPS || copies != WANT_COPIES || reads != WANT_READS {
        t.Fatalf("actual maps/copy writes/label reads: got %d/%d/%d, want %d/%d/%d",
            maps, copies, reads, WANT_MAPS, WANT_COPIES, WANT_READS)
    }
    fmt.Printf("C34_EVENT_COUNTS VARIANT %d %d %d\\n", maps, copies, reads)
    fmt.Printf("C34_EVENT_INSTRUMENTED_WIRE %d %x\\n", len(wire), sha256.Sum256([]byte(strings.Join(wire, "\\n"))))
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = "func populateEventMetadata(ev *TaskEvent, task *Task) {"
    end = "\nfunc (e *Engine) emitEvent("
    assert source.count(start) == source.count(end) == 1
    i, j = source.index(start), source.index(end)
    assert i < j
    method = source[i:j]
    make = "\t\tlabels = make(map[string]string, len(task.Meta.Req.Labels))\n"
    copy = "\t\t\tlabels[k] = v\n"
    if stock:
        assert method.count(make) == method.count(copy) == 1
        method = method.replace(make, make + "\t\tc34ProbeMaps.Add(1)\n")
        method = method.replace(copy, copy + "\t\t\tc34ProbeCopies.Add(1)\n")
    else:
        assert make not in method and copy not in method
        assert method.count("\t\tlabels := task.Meta.Req.Labels\n") == 1

    # Count actual executed lookups also, so the one additional known-key
    # read for explicit manga groups is not hidden by the removed map copies.
    for key in ("aw_display_name", "aw_group_id", "aw_task_id", "aw_group_name", "aw_group_total"):
        marker = f'labels["{key}"]'
        assert method.count(marker) == 1, key
        method = method.replace(marker, f'c34ProbeReadLabel(labels, "{key}")')
    return source[:i] + method + source[j:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version

    with tempfile.TemporaryDirectory(prefix="gopeed-event-metadata-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)

        # Run the true package and race detector before adding any counters.
        # No actual download/fetcher/network/service is created by these tests.
        wire = run(
            module, "-race", "-run",
            "^TestEventMetadata(StripsHashAndDerivesMangaGroup|WireWork|Fallbacks|ConcurrentSnapshot)$",
        )
        observed = [line for line in wire.splitlines() if line.startswith("C34_EVENT_WIRE ")]
        fallback = [line for line in wire.splitlines() if line.startswith("C34_EVENT_FALLBACK_WIRE ")]
        assert len(observed) == len(fallback) == 1, (observed, fallback)
        allocations = run(module, "-run", "^TestEventMetadataAllocationWork$")
        for name in ("video", "manga"):
            lines = [line for line in allocations.splitlines() if line.startswith(f"C34_EVENT_ALLOCS {name} ")]
            assert len(lines) == 1 and int(lines[0].split()[-1]) >= 0, lines

        # Actual source-work counters. Keep the allocator and race tests free
        # of instrumentation and change only the disposable native workspace.
        package = module / "pkg/slim"
        engine = package / "engine.go"
        engine.write_text(instrument_source(engine.read_text(), args.stock))
        injected = package / "event_metadata_probe_injected.go"
        fixture = package / "event_metadata_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        maps, copies, reads = (512, 1792, 2304) if args.stock else (0, 0, 2560)
        variant = "stock" if args.stock else "candidate"
        fixture.write_text(
            PROBE_TEST.replace("WANT_MAPS", str(maps))
            .replace("WANT_COPIES", str(copies))
            .replace("WANT_READS", str(reads))
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestEventMetadataOperationWitness$")
        actual_counts = [line for line in counts.splitlines() if line.startswith("C34_EVENT_COUNTS ")]
        instrumented = [line for line in counts.splitlines() if line.startswith("C34_EVENT_INSTRUMENTED_WIRE ")]
        assert actual_counts == [f"C34_EVENT_COUNTS {variant} {maps} {copies} {reads}"]
        assert instrumented == [observed[0].replace("C34_EVENT_WIRE ", "C34_EVENT_INSTRUMENTED_WIRE ")]


if __name__ == "__main__":
    main()

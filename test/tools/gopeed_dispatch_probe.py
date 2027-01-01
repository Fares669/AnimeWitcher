#!/usr/bin/env python3
"""Paired native Gopeed dispatcher allocation and exact route-work witness.

Uses the real pinned assembled slim module and isolated native fixtures.
The race and allocator tests are uninstrumented. A separate disposable
module pass counts the actual query/tokenizer call sites. No network fetch,
toolchain install, running engine, real file operation or service is used by
the tests. Representative Android/iOS native builds remain separate gates.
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

var c38ProbeQueries, c38ProbeSplits, c38ProbeCuts atomic.Uint64

func c38Reset() {
    c38ProbeQueries.Store(0)
    c38ProbeSplits.Store(0)
    c38ProbeCuts.Store(0)
}
"""

PROBE_TEST = """
package slim

import (
    "crypto/sha256"
    "fmt"
    "testing"
)

const c38Stock = STOCK_VARIANT

func c38Check(t *testing.T, phase string, queries, paths uint64) {
    t.Helper()
    var splits, cuts uint64
    if c38Stock {
        splits = paths
    } else {
        cuts = paths
    }
    if c38ProbeQueries.Load() != queries || c38ProbeSplits.Load() != splits || c38ProbeCuts.Load() != cuts {
        t.Fatalf("%s query/split/cut calls got %d/%d/%d, want %d/%d/%d",
            phase, c38ProbeQueries.Load(), c38ProbeSplits.Load(), c38ProbeCuts.Load(), queries, splits, cuts)
    }
}
func c38Report(phase string) {
    fmt.Printf("C38_DISPATCH_COUNTS VARIANT %s %d %d %d\\n",
        phase, c38ProbeQueries.Load(), c38ProbeSplits.Load(), c38ProbeCuts.Load())
}

func TestDispatchOperationWitness(t *testing.T) {
    c38Reset()
    count, wire := dispatchStatusWorkFixture(t)
    var queries uint64
    if c38Stock { queries = uint64(count) }
    c38Check(t, "4096 empty-query statuses", queries, uint64(count))
    c38Report("status")
    fmt.Printf("C38_DISPATCH_INSTRUMENTED_STATUS_WIRE %d %s\\n", count, wire)
}

func TestDispatchControlWitness(t *testing.T) {
    c38Reset()
    digest := sha256.New()
    count := 0
    check := func(method,path,query,body,want string, queries,paths uint64) {
        t.Helper()
        dispatchCheck(t,digest,method,path,query,body,want)
        count++
        c38Check(t,path,queries,paths)
    }

    // Early no-engine guard never parses even a nonempty query or path.
    check("GET","/api/v1/tasks/%GG/status/extra","x=y","",
        marshalResult(NewErrorResult("engine is not running")),0,0)

    engine := dispatchEngineFixture()
    installDispatchFixture(t,engine)
    plain := engine.tasks["plain"]
    status := dispatchExpectedStatus(plain)
    // Nonempty queries still parse on both variants; lists don't tokenize
    // point routes, and a malformed escaped ID retains its error priority.
    check("GET","/api/v1/tasks/plain/status","x=y","",status,1,1)
    check("GET","/api/v1/tasks","id=plain&bad=%","",
        marshalResult(NewOkResult([]*Task{plain.cloneSnapshot()})),2,1)
    var emptyQuery uint64
    if c38Stock { emptyQuery = 1 }
    check("GET","/missing","","",marshalResult(NewErrorResult("route not found: GET /missing",CodeInvalidParam)),2+emptyQuery,1)
    check("PUT","/api/v1/tasks/%GG/extra/path","id=plain","",
        marshalResult(NewErrorResult("param invalid: id",CodeInvalidParam)),3+emptyQuery,2)
    list := []*Task{
        engine.tasks["plus+literal"].cloneSnapshot(),
        engine.tasks["雪 space+%"].cloneSnapshot(),
        engine.tasks["escaped/slash"].cloneSnapshot(),
        plain.cloneSnapshot(),
    }
    check("GET","/api/v1/tasks","&","",marshalResult(NewOkResult(list)),4+emptyQuery,2)
    check("GET","/api/v1/tasks/plain/status","","",status,4+2*emptyQuery,3)
    c38Report("controls")
    fmt.Printf("C38_DISPATCH_CONTROL_WIRE %d %x\\n", count,digest.Sum(nil))
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = "func Dispatch(method, rawPath, rawQuery, body string) string {"
    end = "\nfunc taskFilterFromQuery("
    assert source.count(start) == source.count(end) == 1
    first, last = source.index(start), source.index(end)
    assert first < last
    method = source[first:last]
    stock_query = "\tquery, _ := url.ParseQuery(rawQuery)\n"
    candidate_query = "\t\tquery, _ = url.ParseQuery(rawQuery)\n"
    split = '\t\tparts := strings.Split(rest, "/")\n'
    cut = '\t\trawID, suffix, hasSuffix := strings.Cut(rest, "/")\n'
    if stock:
        assert method.count(stock_query) == method.count(split) == 1
        assert candidate_query not in method and cut not in method
        method = method.replace(stock_query, stock_query + "\tc38ProbeQueries.Add(1)\n")
        method = method.replace(split, split + "\t\tc38ProbeSplits.Add(1)\n")
    else:
        assert method.count(candidate_query) == method.count(cut) == 1
        assert stock_query not in method and split not in method
        method = method.replace(candidate_query, candidate_query + "\t\tc38ProbeQueries.Add(1)\n")
        method = method.replace(cut, cut + "\t\tc38ProbeCuts.Add(1)\n")
    return source[:first] + method + source[last:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version

    with tempfile.TemporaryDirectory(prefix="gopeed-dispatch-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)

        wire = run(
            module, "-race", "-run",
            "^TestDispatch(StatusWork|RouteParity|ActionParity|ConcurrentStatus)$",
        )
        status = only_line(wire, "C38_DISPATCH_STATUS_WIRE")
        only_line(wire, "C38_DISPATCH_ROUTE_WIRE")
        only_line(wire, "C38_DISPATCH_ACTION_WIRE")

        # Measure real optimized Go allocations without the work counters.
        allocation = run(module, "-run", "^TestDispatchAllocationWork$")
        for kind in ("status", "nonempty", "inactive"):
            parts = only_line(allocation, f"C38_DISPATCH_ALLOC {kind}").split()
            assert len(parts) == 4 and all(int(v) >= 0 for v in parts[2:]), parts

        package = module / "pkg/slim"
        dispatch = package / "dispatch.go"
        dispatch.write_text(instrument_source(dispatch.read_text(), args.stock))
        injected = package / "dispatch_probe_injected.go"
        fixture = package / "dispatch_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        variant = "stock" if args.stock else "candidate"
        fixture.write_text(
            PROBE_TEST.replace("STOCK_VARIANT", "true" if args.stock else "false")
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestDispatch(OperationWitness|ControlWitness)$")
        status_counts = "4096 4096 0" if args.stock else "0 0 4096"
        controls_counts = "6 3 0" if args.stock else "4 0 3"
        assert only_line(counts, f"C38_DISPATCH_COUNTS {variant} status") == \
            f"C38_DISPATCH_COUNTS {variant} status {status_counts}"
        assert only_line(counts, f"C38_DISPATCH_COUNTS {variant} controls") == \
            f"C38_DISPATCH_COUNTS {variant} controls {controls_counts}"
        assert only_line(counts, "C38_DISPATCH_INSTRUMENTED_STATUS_WIRE") == status.replace(
            "C38_DISPATCH_STATUS_WIRE ", "C38_DISPATCH_INSTRUMENTED_STATUS_WIRE "
        )
        only_line(counts, "C38_DISPATCH_CONTROL_WIRE")


if __name__ == "__main__":
    main()

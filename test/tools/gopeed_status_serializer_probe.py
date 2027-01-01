#!/usr/bin/env python3
"""Paired native Gopeed successful status serialization.

Use an existing clean checkout of the pinned upstream module. Real native
Dispatch, RuntimeStatus, fetcher boundary and Go JSON run in a disposable
module. No data/service/network requests from fixtures. Race and optimized
allocation tests run before temporary actual source counters. Android/iOS
native app compilation remains a separate required gate.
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

var c72ProbeMarshal, c72ProbeEncode, c72ProbePayload atomic.Uint64

func c72Reset() {
    c72ProbeMarshal.Store(0)
    c72ProbeEncode.Store(0)
    c72ProbePayload.Store(0)
}
"""

PROBE_TEST = """
package slim

import (
    "fmt"
    "testing"
)

const c72Stock = STOCK_VARIANT

func c72Report(t *testing.T, phase string, success, payload int) {
    t.Helper()
    var marshal, encode uint64
    if c72Stock { marshal = uint64(success) } else { encode = uint64(success) }
    gotMarshal, gotEncode, gotBytes := c72ProbeMarshal.Load(), c72ProbeEncode.Load(), c72ProbePayload.Load()
    if gotMarshal != marshal || gotEncode != encode || gotBytes != uint64(payload) {
        t.Fatalf("%s actual status marshal/encode/response bytes got %d/%d/%d, want %d/%d/%d",
            phase, gotMarshal, gotEncode, gotBytes, marshal, encode, payload)
    }
    fmt.Printf("C72_STATUS_COUNTS VARIANT %s %d %d %d\\n", phase, gotMarshal, gotEncode, gotBytes)
}

func TestStatusSerializerProgressWitness(t *testing.T) {
    c72Reset()
    count,success,payload,digest:=statusSerializerWireFixture(t)
    c72Report(t,"progress",success,payload)
    fmt.Printf("C72_STATUS_INSTRUMENTED_WIRE %d %d %d %s\\n",count,success,payload,digest)
}

func TestStatusSerializerControlWitness(t *testing.T) {
    c72Reset()
    count,success,payload,digest:=statusSerializerControlFixture(t)
    c72Report(t,"controls",success,payload)
    fmt.Printf("C72_STATUS_INSTRUMENTED_CONTROL_WIRE %d %d %d %s\\n",count,success,payload,digest)
}
"""


def instrument_source(source: str, stock: bool) -> str:
    start = '\t\t\tcase "status":\n'
    end = '\t\t\tcase "pause":\n'
    assert source.count(start) == source.count(end) == 1
    i, j = source.index(start), source.index(end)
    assert i < j
    block = source[i:j]
    old = "\t\t\t\t\treturn marshalResult(NewOkResult(status))\n"
    new = '\t\t\t\t\treturn strings.TrimSuffix(payload.String(), "\\n")\n'
    if stock:
        assert block.count(old) == 1 and new not in block
        block = block.replace(
            old,
            "\t\t\t\t\twire := marshalResult(NewOkResult(status))\n"
            "\t\t\t\t\tc72ProbeMarshal.Add(1)\n"
            "\t\t\t\t\tc72ProbePayload.Add(uint64(len(wire)))\n"
            "\t\t\t\t\treturn wire\n",
        )
    else:
        assert old not in block and block.count(new) == 1
        assert block.count("json.NewEncoder(&payload).Encode(result)") == 1
        block = block.replace(
            new,
            '\t\t\t\t\tif payload.Len() == 0 || !strings.HasSuffix(payload.String(), "\\n") {\n'
            '\t\t\t\t\t\tpanic("status encoder must produce a trailing LF")\n'
            "\t\t\t\t\t}\n"
            "\t\t\t\t\tc72ProbeEncode.Add(1)\n"
            "\t\t\t\t\tc72ProbePayload.Add(uint64(payload.Len() - 1))\n"
            + new,
        )
    return source[:i] + block + source[j:]


def wire_fields(log: str, marker: str, total: int, success: int) -> list[str]:
    fields = only_line(log, marker).split()
    assert len(fields) == 5 and fields[1:3] == [str(total), str(success)], fields
    assert int(fields[3]) > 0 and len(fields[4]) == 64, fields
    return fields


def metrics(log: str, marker: str, names: tuple[str, ...], lengths: bool) -> dict:
    rows = {}
    for name in names:
        fields = only_line(log, f"{marker} {name}").split()
        assert len(fields) == (5 if lengths else 4) and fields[1] == name, fields
        vals = tuple(map(int, fields[2:]))
        assert all(v >= 0 for v in vals), fields
        rows[name] = vals
    return rows


def compare(stockpath: Path, candidatepath: Path) -> None:
    stock, candidate = stockpath.read_text(), candidatepath.read_text()
    # Existing C38 path/authority/error/action witnesses and new exact
    # retained status responses must all agree in the original wire order.
    for marker in (
        "C38_DISPATCH_STATUS_WIRE", "C38_DISPATCH_ROUTE_WIRE",
        "C38_DISPATCH_ACTION_WIRE", "C72_STATUS_WIRE",
        "C72_STATUS_CONTROL_WIRE", "C72_STATUS_CONCURRENT",
        "C72_STATUS_INSTRUMENTED_WIRE", "C72_STATUS_INSTRUMENTED_CONTROL_WIRE",
    ):
        assert only_line(stock, marker) == only_line(candidate, marker), marker

    for phase, success in (("progress", 4096), ("controls", 46)):
        old = only_line(stock, f"C72_STATUS_COUNTS stock {phase}").split()
        new = only_line(candidate, f"C72_STATUS_COUNTS candidate {phase}").split()
        assert len(old) == len(new) == 6
        assert old[3:5] == [str(success), "0"] and new[3:5] == ["0", str(success)]
        assert old[5] == new[5] and int(old[5]) > 0

    names = ("empty", "one", "multi", "long", "missing", "inactive")
    s = metrics(stock, "C72_STATUS_ALLOC", names, True)
    c = metrics(candidate, "C72_STATUS_ALLOC", names, True)
    for name in names:
        assert s[name][2] == c[name][2], (name, s, c)
    # Retain only if actual full route allocations do not regress AND
    # both common native status shapes save >=64 B/op and >=5%.
    for name in ("empty", "one"):
        assert c[name][0] <= s[name][0], (name, s, c)
        assert s[name][1] - c[name][1] >= 64 and c[name][1] * 100 <= s[name][1] * 95, (
            name, s, c,
        )
    for name in ("multi", "long"):
        assert c[name][0] <= s[name][0] and c[name][1] <= s[name][1], (name, s, c)
    for name in ("missing", "inactive"):
        assert s[name] == c[name], (name, s, c)

    # Historical full dispatcher work gate: status and a nonempty query
    # must not regress, no-engine generic route remains identical.
    old = metrics(stock, "C38_DISPATCH_ALLOC", ("status", "nonempty", "inactive"), False)
    new = metrics(candidate, "C38_DISPATCH_ALLOC", ("status", "nonempty", "inactive"), False)
    for name in ("status", "nonempty"):
        assert new[name][0] <= old[name][0] and new[name][1] <= old[name][1], (name, old, new)
    assert old["inactive"] == new["inactive"]
    print("C72 native status optimized allocation gate passed:", s, c)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path)
    parser.add_argument("--stock", action="store_true")
    parser.add_argument("--compare", type=Path, nargs=2, metavar=("STOCK_LOG", "CANDIDATE_LOG"))
    args = parser.parse_args()
    if args.compare:
        assert not args.upstream and not args.stock
        compare(*args.compare)
        return
    if not args.upstream:
        parser.error("--upstream is required for a native probe")
    version = output(["go", "version"], ROOT)
    assert version.startswith("go version go" + pin_values()["GO_VERSION"] + " "), version
    variant = "stock" if args.stock else "candidate"

    with tempfile.TemporaryDirectory(prefix="gopeed-status-serializer-") as tmp:
        module = Path(tmp)
        assemble(args.upstream.resolve(), module)
        wire = run(
            module, "-race", "-run",
            "^Test(StatusSerializer(WireWork|ControlsWork|ConcurrentStatus)|"
            "Dispatch(StatusWork|RouteParity|ActionParity|ConcurrentStatus))$",
        )
        progress = wire_fields(wire, "C72_STATUS_WIRE", 4096, 4096)
        controls = wire_fields(wire, "C72_STATUS_CONTROL_WIRE", 54, 46)
        assert only_line(wire, "C72_STATUS_CONCURRENT") == "C72_STATUS_CONCURRENT 1024 1024"
        assert only_line(wire, "C38_DISPATCH_STATUS_WIRE").split()[1] == "4096"
        only_line(wire, "C38_DISPATCH_ROUTE_WIRE")
        only_line(wire, "C38_DISPATCH_ACTION_WIRE")

        # Uninstrumented, optimized actual Go allocator.
        alloc = run(module, "-run", "^Test(StatusSerializerAllocationWork|DispatchAllocationWork)$")
        metrics(alloc, "C72_STATUS_ALLOC", ("empty", "one", "multi", "long", "missing", "inactive"), True)
        metrics(alloc, "C38_DISPATCH_ALLOC", ("status", "nonempty", "inactive"), False)

        # Only then count the actual serialization site in the separate
        # disposable module. No hooks in the shipped Go code.
        package = module / "pkg/slim"
        dispatch = package / "dispatch.go"
        dispatch.write_text(instrument_source(dispatch.read_text(), args.stock))
        injected = package / "status_serializer_probe_injected.go"
        fixture = package / "status_serializer_probe_injected_test.go"
        assert not injected.exists() and not fixture.exists()
        injected.write_text(PROBE_SOURCE)
        fixture.write_text(
            PROBE_TEST.replace("STOCK_VARIANT", "true" if args.stock else "false")
            .replace("VARIANT", variant)
        )
        counts = run(module, "-run", "^TestStatusSerializer(ProgressWitness|ControlWitness)$")
        for phase, expected, count in (("progress", progress, 4096), ("controls", controls, 46)):
            fields = only_line(counts, f"C72_STATUS_COUNTS {variant} {phase}").split()
            assert len(fields) == 6 and fields[5] == expected[3], fields
            assert fields[3:5] == (
                [str(count), "0"] if args.stock else ["0", str(count)]
            ), fields
        assert only_line(counts, "C72_STATUS_INSTRUMENTED_WIRE").split()[1:] == progress[1:]
        assert only_line(counts, "C72_STATUS_INSTRUMENTED_CONTROL_WIRE").split()[1:] == controls[1:]


if __name__ == "__main__":
    main()

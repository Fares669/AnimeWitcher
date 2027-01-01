#!/usr/bin/env python3
"""Measure actual forward-pose constructors in the paired real widget tests.

Run from a disposable candidate or pinned stock checkout, with the same
fixture and Flutter SDK, after dependency resolution. The temporary witness
is removed and the production source restored even when a test fails.
"""
import argparse
from pathlib import Path
import re
import subprocess


SOURCE = Path("lib/shared/widgets/cards_wrapper.dart")
TEST = Path("test/shared/widgets/cards_wrapper_pose_work_test.dart")
WITNESS = TEST.with_name("_cycle52_card_pose_witness_test.dart")


def once(text, old, new):
    if text.count(old) != 1:
        raise AssertionError((old, text.count(old)))
    return text.replace(old, new, 1)


def instrument_source(text, stock):
    anchor = "class _RenderCardFace extends RenderDecoratedBox {"
    text = once(text, anchor, """int c52PoseReads = 0;
int c52PoseMatrices = 0;
int c52PoseHolders = 0;
int c52PoseLiveHolders = 0;
int c52PoseScaledHits = 0;
int c52PoseReuses = 0;

""" + anchor)
    start = text.index(anchor)
    prefix, body = text[:start], text[start:]
    body = once(body, "    if (_scale == 1) return null;",
                "    if (_scale == 1) return null;\n    c52PoseReads++;")
    scaled_hit = "    if (_scale == 1) return super.hitTest(result, position: position);"
    body = once(body, scaled_hit, scaled_hit + "\n    c52PoseScaledHits++;")
    if stock:
        matrix = "    return Matrix4.translationValues(center.dx, center.dy, 0)"
        body = once(body, matrix, "    c52PoseMatrices++;\n" + matrix)
        assert "_CardFacePose(" not in text
    else:
        matrix = "    final matrix = Matrix4.translationValues(center.dx, center.dy, 0)"
        body = once(body, matrix, "    c52PoseMatrices++;\n" + matrix)
        body = once(body, "      return pose.matrix;",
                    "      c52PoseReuses++;\n      return pose.matrix;")
        holder = "        _pose = _CardFacePose(extent, scale, matrix);"
        body = once(body, holder, """        c52PoseHolders++;
        c52PoseLiveHolders++;
""" + holder)
        # Count actual releases, not idle comparisons or theoretical poses.
        body = once(body, "    _pose = null;\n    super.detach();", """    if (_pose != null) c52PoseLiveHolders--;
    _pose = null;
    super.detach();""")
        body = once(body,
                    "    if (next == 1 || next == 0 || !next.isFinite) _pose = null;",
                    """    if (next == 1 || next == 0 || !next.isFinite) {
      if (_pose != null) c52PoseLiveHolders--;
      _pose = null;
    }""")
        body = once(body, "    if (!extent.isFinite) _pose = null;", """    if (!extent.isFinite) {
      if (_pose != null) c52PoseLiveHolders--;
      _pose = null;
    }""")
    return prefix + body


def instrument_test(text):
    return once(text, "  debugPrintSynchronously('C52_CARD_POSE_PHASE $label');",
                """  debugPrintSynchronously('C52_CARD_POSE_METRICS phase=$label '
      'reads=$c52PoseReads matrices=$c52PoseMatrices '
      'holders=$c52PoseHolders live=$c52PoseLiveHolders '
      'hits=$c52PoseScaledHits reuses=$c52PoseReuses');""")


def verify(output, stock):
    pattern = re.compile(
        r"C52_CARD_POSE_METRICS phase=([a-z-]+) "
        r"reads=(\d+) matrices=(\d+) holders=(\d+) "
        r"live=(\d+) hits=(\d+) reuses=(\d+)"
    )
    phases = {}
    for match in pattern.finditer(output):
        name, *metrics = match.groups()
        assert name not in phases, name
        phases[name] = dict(zip(
            ("reads", "matrices", "holders", "live", "hits", "reuses"),
            map(int, metrics),
        ))
    expected = {
        "desktop-idle", "desktop-steady-start", "desktop-steady-end",
        "desktop-resized", "desktop-idle-after-retarget",
        "desktop-returned-idle", "desktop-before-active-detach",
        "desktop-disposed", "direct-idle", "direct-custom-start",
        "direct-custom-end", "direct-idle-after-hover",
        "direct-rest-before-dispose", "direct-disposed",
    }
    assert set(phases) == expected, phases

    def delta(a, b, field):
        return phases[b][field] - phases[a][field]

    start, end = "desktop-steady-start", "desktop-steady-end"
    steady_reads = delta(start, end, "reads")
    steady_hits = delta(start, end, "hits")
    steady_matrices = delta(start, end, "matrices")
    steady_reuses = delta(start, end, "reuses")
    assert steady_hits >= 240, (steady_hits, phases)
    assert steady_reads >= steady_hits
    assert delta(start, end, "holders") == 0
    assert delta(end, "desktop-resized", "matrices") > 0

    for name, metrics in phases.items():
        assert metrics["reads"] == metrics["matrices"] + metrics["reuses"], (name, metrics)
        assert metrics["live"] <= metrics["holders"], (name, metrics)
        if stock:
            assert metrics["live"] == metrics["holders"] == metrics["reuses"] == 0

    if stock:
        assert steady_matrices == steady_reads and steady_matrices >= 240
    else:
        assert steady_matrices == 0 and steady_reuses == steady_reads
        assert phases[start]["live"] == phases[end]["live"] == 1
        assert phases["desktop-resized"]["live"] == 1
        assert delta(end, "desktop-resized", "holders") == 0
        assert phases["desktop-before-active-detach"]["live"] >= 1
        a, b = "direct-custom-start", "direct-custom-end"
        # Three nonstandard consumers receive fresh operands while the
        # ordinary subsequent hit & receiver re-read the unmodified pose.
        assert delta(a, b, "matrices") >= 3
        assert delta(a, b, "reuses") >= 2
        assert delta(a, b, "holders") == 0
        assert phases[a]["live"] == phases[b]["live"] == 1

    for name in (
        "desktop-idle", "desktop-idle-after-retarget",
        "desktop-returned-idle", "desktop-disposed", "direct-idle",
        "direct-idle-after-hover", "direct-rest-before-dispose", "direct-disposed",
    ):
        assert phases[name]["live"] == 0, (name, phases[name])

    wires = re.findall(
        r"C52_CARD_POSE_WIRE (desktop|direct) frames=(\d+) sha=([a-f0-9]{64})",
        output,
    )
    assert len(wires) == 2 and {lane for lane, _, _ in wires} == {"desktop", "direct"}
    assert dict((lane, int(count)) for lane, count, _ in wires) == {
        "desktop": 13, "direct": 6,
    }, wires
    variant = "stock" if stock else "candidate"
    print(f"C52_CARD_POSE_RESULT {variant} steady_hits={steady_hits} "
          f"steady_reads={steady_reads} steady_matrices={steady_matrices} "
          f"steady_reuses={steady_reuses} "
          f"holders={phases['direct-disposed']['holders']} "
          f"final_live={phases['direct-disposed']['live']}")
    for lane, count, digest in wires:
        print(f"C52_CARD_POSE_EXACT {lane} {count} {digest}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--stock", action="store_true")
    args = parser.parse_args()
    original = SOURCE.read_text()
    assert not WITNESS.exists(), WITNESS
    transformed = instrument_source(original, args.stock)
    witness = instrument_test(TEST.read_text())
    try:
        SOURCE.write_text(transformed)
        WITNESS.write_text(witness)
        result = subprocess.run(
            ["flutter", "test", "--no-pub", str(WITNESS), "--reporter", "expanded"],
            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            timeout=360,
        )
        print(result.stdout, end="")
        result.check_returncode()
        verify(result.stdout, args.stock)
    finally:
        SOURCE.write_text(original)
        WITNESS.unlink(missing_ok=True)


if __name__ == "__main__":
    main()

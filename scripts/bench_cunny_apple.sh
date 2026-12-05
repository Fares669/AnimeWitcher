#!/usr/bin/env bash
# Identical SDR frames/drawable, warmup and queue depth for both native engines.
# Run AB, then AW_BENCH_ORDER=BA, on the same machine and power mode. Use
# Instruments/Metal System Trace for full player, thermal and power acceptance.
set -euo pipefail
if [[ $# -lt 9 ]]; then
  echo 'usage: bench_cunny_apple.sh input.bgra w h outputW outputH bt.601|bt.709 limited|full /path/to/selected.cny /path/to/Anime4K-stage.glsl [stage2.glsl ...]' >&2
  exit 2
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
p="$root/native/anime4k_metal"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# The benchmark adds *only* timestamp observation at GPU completion to the
# exact production runtimes. If either call site moves, fail instead of timing
# a different pipeline or falling back to wall clocks.
python3 - "$p" "$tmp" <<'PY'
from pathlib import Path
import sys
src,dst=map(Path,sys.argv[1:])
for name,marker,var in [
    ('Anime4KMetalRuntime','completion(buffer.status == .completed ? outputBuffer : inputBuffer)','buffer'),
    ('CuNNyMetalRuntime','completion(finished.status == .completed ? out : nil)','finished'),
]:
    data=(src/(name+'.swift')).read_text()
    if data.count(marker)!=1: raise SystemExit('unknown completion: '+name)
    (dst/(name+'.swift')).write_text(data.replace(marker,'CuNNyBenchClock.record('+var+'); '+marker))
PY
xcrun -sdk macosx swiftc -O "$p"/Anime4KMetal{Shader,Telemetry}.swift "$tmp/Anime4KMetalRuntime.swift" \
  "$p"/CuNNyMetal{Model,Kernels,Admission,Benchmark}.swift "$tmp/CuNNyMetalRuntime.swift" -o "$tmp/bench"
# Each invocation is a fresh process, so pipelines, lifetime high-water and
# GPU allocations do not contaminate the other engine. Do not mix machines.
common=("$1" "$2" "$3" "$4" "$5" "$6" "$7")
model="$8"; shift 8
case "${AW_BENCH_ORDER:-AB}" in
 AB) "$tmp/bench" anime4k "${common[@]}" "$@"; "$tmp/bench" cunny "${common[@]}" "$model";;
 BA) "$tmp/bench" cunny "${common[@]}" "$model"; "$tmp/bench" anime4k "${common[@]}" "$@";;
 *) echo 'AW_BENCH_ORDER must be AB or BA' >&2; exit 2;;
esac

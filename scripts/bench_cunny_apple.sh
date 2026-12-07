#!/usr/bin/env bash
# Identical SDR frames/drawable, warmup and queue depth for both native engines.
# Run AB, then AW_BENCH_ORDER=BA, on the same machine and power mode. Use
# Instruments/Metal System Trace for full player, thermal and power acceptance.
set -euo pipefail
pair="${AW_BENCH_PAIR:-anime4k-cunny}"
if [[ ( "$pair" == anime4k-cunny && $# -lt 9 ) || ( "$pair" == hybrid-nvl && $# -ne 8 ) ]]; then
  echo 'usage: bench_cunny_apple.sh input.bgra w h outputW outputH bt.601|bt.709 limited|full /path/to/selected.cny /path/to/Anime4K-stage.glsl [stage2.glsl ...]' >&2
  echo '   or: AW_BENCH_PAIR=hybrid-nvl bench_cunny_apple.sh input.bgra w h outputW outputH matrix range /path/to/selected-NVL.cny' >&2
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
xcrun -sdk macosx swiftc -O "$p"/Anime4KMetal{Shader,Telemetry,Lanczos}.swift "$tmp/Anime4KMetalRuntime.swift" \
  "$p"/CuNNyMetal{Model,Kernels,HybridTables,Hybrid,Admission,Benchmark}.swift "$tmp/CuNNyMetalRuntime.swift" -o "$tmp/bench"
# Each invocation is a fresh process, so pipelines, lifetime high-water and
# GPU allocations do not contaminate the other engine. Do not mix machines.
common=("$1" "$2" "$3" "$4" "$5" "$6" "$7")
model="$8"; shift 8
case "$pair" in
 anime4k-cunny) first=(anime4k "${common[@]}" "$@"); second=(cunny "${common[@]}" "$model");;
 hybrid-nvl) first=(cunny "${common[@]}" "$model"); second=(hybrid "${common[@]}" "$model");;
 *) echo 'AW_BENCH_PAIR must be anime4k-cunny or hybrid-nvl' >&2; exit 2;;
esac
run_a() { "$tmp/bench" "${first[@]}"; }
run_b() { "$tmp/bench" "${second[@]}"; }
case "${AW_BENCH_ORDER:-AB}" in
 AB) run_a; run_b;;
 BA) run_b; run_a;;
 ABBA) run_a; run_b; run_b; run_a;;
 *) echo 'AW_BENCH_ORDER must be AB, BA or ABBA' >&2; exit 2;;
esac

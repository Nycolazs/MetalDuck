#!/bin/bash
# Draws 3D scenes with large moving figures, builds the in-between frames with MetalDuck's engine,
# and compares them with the in-betweens the 3D renderer draws itself.
# Usage: scripts/motion-bench/run.sh [guards, e.g. off,balanced,strong]
# Prints, per scene, guard and moment (25/50/75 %): the mean error, and the error the worst 5 % of the
# blocks exceed. Lower is better; the last lines are averages. The frames stay in .build/motion-bench/out as 1792x1008 BGRA. Needs ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir="$PWD/.build/motion-bench"
mkdir -p "$dir/raw" "$dir/out"
rm -f "$dir/out/"*.raw
if [ ! -f "$dir/raw/fight_300.raw" ]; then
  # Backgrounds: photo-like pictures. Replace them with stills of your own if you like.
  i=0
  for seed in 7 21 42; do
    [ -f "$dir/bg$i.png" ] || ffmpeg -v error -y -f lavfi -i "mandelbrot=s=3840x2160:start_scale=0.00$seed:rate=1" -frames:v 1 "$dir/bg$i.png"
    i=$((i + 1))
  done
  swiftc -O scripts/motion-bench/render.swift -o "$dir/render"
  "$dir/render" "$dir"
fi
swiftc -O scripts/motion-bench/score.swift -o "$dir/score"
MOTION_BENCH="$dir" GUARDS="${1:-off,balanced,strong}" swift test --build-system native --filter MotionBench 2>&1 | grep -E "error:|^MotionBench" || true
"$dir/score" "$dir"

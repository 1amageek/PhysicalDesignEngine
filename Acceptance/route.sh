#!/bin/bash
# Places and routes an exported power grid with the pinned OpenROAD, and reports the antenna ratios of every gate.
# Usage: route.sh <platform> <directory with grid.def> <directory with the LEF files> <new directory>
set -euo pipefail
platform=$1 grid=$(cd "$2" && pwd) views=$(cd "$3" && pwd) recipe=$(cd "$(dirname "$0")" && pwd)
case $platform in
  sky130hd) lefs="sky130_fd_sc_hd.tlef sky130_fd_sc_hd_merged.lef" layers=met1-met5 ;;
  ihp-sg13g2) lefs="sg13g2_tech.lef sg13g2_stdcell.lef" layers=Metal2-Metal5 ;;
  *) echo "Unknown platform $platform" >&2; exit 1 ;;
esac
mkdir "$4"; output=$(cd "$4" && pwd)
image=openroad/orfs@sha256:fe96a696dbe2b4f707610bdfa254957a77b013623e938da682bd0cc0134b86b1
run() { # <script> <directory with its input>
  docker run --rm --platform linux/amd64 -e LEFS="$lefs" -e LAYERS="$layers" -e DENSITY=0.6 -v "$2":/in:ro -v "$views":/lef:ro \
    -v "$output":/out -v "$recipe":/recipe:ro "$image" bash -c \
    "source /OpenROAD-flow-scripts/env.sh > /dev/null; openroad -exit /recipe/$1.tcl" > "$output/$1.log" 2>&1
}
run place "$grid"
run route "$output"
shasum -a 256 "$output/routed.def"

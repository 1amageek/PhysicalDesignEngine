#!/bin/bash
# Maps one design of the acceptance profile.
# Usage: synthesize.sh <sky130hd|ihp-sg13g2> <design> <new directory> [processors]
# tinyRocket on sky130hd also needs SKY130_SRAM, the directory sky130_sram_macros of the PDK.
set -euo pipefail
platform=$1 design=$2 output=$3 processors=${4:-2}
recipe=$(cd "$(dirname "$0")" && pwd)
image=openroad/orfs@sha256:fe96a696dbe2b4f707610bdfa254957a77b013623e938da682bd0cc0134b86b1
mkdir "$output"
output=$(cd "$output" && pwd)
config=./designs/$platform/$design/config.mk
mounts=(-v "$output:/work" -v "$recipe:/recipe:ro")
if [ "$design" = tinyRocket ]; then
  config=/recipe/tinyRocket/$platform.mk
  if [ "$platform" = sky130hd ]; then mounts+=(-v "$SKY130_SRAM:/sram:ro"); fi
fi
# A flat netlist without a later exchange of adders, because neither placer may change it.
variables="DESIGN_CONFIG=$config WORK_HOME=/work OPENROAD_HIERARCHICAL=0 SYNTH_HIERARCHICAL=0 SYNTH_USE_SYN=0 SWAP_ARITH_OPERATORS=0"
docker run --rm --platform linux/amd64 --cpus "$processors" "${mounts[@]}" "$image" bash -c \
  "source /OpenROAD-flow-scripts/env.sh > /dev/null && cd /OpenROAD-flow-scripts/flow && make $variables synth && make $variables run RUN_SCRIPT=/recipe/prepare.tcl" \
  > "$output/log" 2>&1
# The bit order of a memory pin comes only from a declaration of its ports.
if [ "$design" = tinyRocket ]; then cat "$recipe/tinyRocket/ports_$platform.v" >> "$output/mapped.v"; fi
echo "$platform $design $(grep '^COUNTS' "$output/log") sha256=$(shasum -a 256 "$output/mapped.v" | cut -d' ' -f1)"

#!/bin/bash
# Places one exported power grid with the pinned reference tool and one seed.
# Usage: reference_place.sh <platform> <design> <seed> <grid.def> <mapped.sdc> <LEF directory> <Liberty directory> <new directory> [processors]
set -euo pipefail
platform=$1 design=$2 seed=$3 grid=$(realpath "$4") constraints=$(realpath "$5") views=$(realpath "$6") liberty=$(realpath "$7")
recipe=$(cd "$(dirname "$0")" && pwd)
image=openroad/orfs@sha256:fe96a696dbe2b4f707610bdfa254957a77b013623e938da682bd0cc0134b86b1
# PLACE_DENSITY and PLACE_DENSITY_LB_ADDON of the configuration of each design.
density="" addon=""
case $platform-$design in
  sky130hd-gcd) density=0.60 ;;
  sky130hd-aes | sky130hd-riscv32i) addon=0.2 ;;
  sky130hd-ibex) addon=0.25 ;;
  sky130hd-jpeg) addon=0.15 ;;
  ihp-sg13g2-gcd) density=0.88 ;;
  ihp-sg13g2-aes) density=0.65 ;;
  ihp-sg13g2-riscv32i | ihp-sg13g2-ibex) addon=0.2 ;;
  ihp-sg13g2-jpeg) addon=0.15 ;;
  # From the configuration in tinyRocket/.
  sky130hd-tinyRocket | ihp-sg13g2-tinyRocket) addon=0.2 ;;
  *) echo "Unknown design $platform-$design" >&2; exit 1 ;;
esac
case $platform in
  sky130hd) lefs="sky130_fd_sc_hd.tlef sky130_fd_sc_hd_merged.lef sky130_sram_1kbyte_1rw1r_32x256_8.lef"
    libraries="sky130_fd_sc_hd__tt_025C_1v80.lib sky130_sram_1kbyte_1rw1r_32x256_8_TT_1p8V_25C.lib" ;;
  *) lefs="sg13g2_tech.lef sg13g2_stdcell.lef RM_IHPSG13_1P_64x64_c2_bm_bist.lef"
    libraries="sg13g2_stdcell_typ_1p20V_25C.lib RM_IHPSG13_1P_64x64_c2_bm_bist_typ_1p20V_25C.lib" ;;
esac
mkdir "$8"; output=$(cd "$8" && pwd)
docker run --rm --platform linux/amd64 --cpus "${9:-2}" -e LEFS="$lefs" -e LIBERTY="$libraries" -e PLATFORM="$platform" -e SEED="$seed" \
  -e DENSITY="$density" -e DENSITY_ADDON="$addon" -v "$grid":/in/grid.def:ro -v "$constraints":/in/mapped.sdc:ro \
  -v "$views":/lef:ro -v "$liberty":/liberty:ro -v "$output":/out -v "$recipe":/recipe:ro "$image" bash -c \
  "source /OpenROAD-flow-scripts/env.sh > /dev/null; openroad -threads ${9:-2} -exit /recipe/reference_place.tcl" > "$output/log" 2>&1
shasum -a 256 "$output/placed.def"

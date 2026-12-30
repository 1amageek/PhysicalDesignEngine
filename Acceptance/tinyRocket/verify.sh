#!/bin/bash
# Verifies the memory wrappers with the models of the macros, alone and inside RocketTile.
# Usage: verify.sh <tinyRocket RTL> <RM_IHPSG13_1P_64x64_c2_bm_bist.v> <RM_IHPSG13_1P_core_behavioral_bm_bist.v> \
#                  <sky130_sram_1kbyte_1rw1r_32x256_8.v> <new directory>
# CLANG names a clang with the RISC-V target and lld beside it. IVERILOG_IMAGE names a container image with Icarus Verilog.
set -euo pipefail
recipe=$(cd "$(dirname "$0")" && pwd)
mkdir "$5"; work=$(cd "$5" && pwd)
cp "$1"/*.v "$recipe"/memories_*.v "$recipe/tile_test.v" "$work/"
cp "$2" "$work/ihp.v"; cp "$3" "$work/ihp_core.v"; cp "$4" "$work/sky130.v"
# The model gives unknown data outside the cycle after a read. The core shifts such data while it is
# invalid, which four-state simulation cannot follow, so the program runs with random data there.
sed "s/dout0 = 32'bx/dout0 = \$random/; s/VERBOSE = 1/VERBOSE = 0/" "$4" > "$work/sky130_noise.v"
test "$(grep -c 'dout0 = \$random' "$work/sky130_noise.v")" = 1

cc -O1 -DHOST "$recipe/program.c" -o "$work/host"
"$work/host" | grep -v '^255 ' > "$work/expected"
"$CLANG" --target=riscv32 -march=rv32im -mabi=ilp32 -O1 -ffreestanding -fno-builtin -nostdlib -c "$recipe/program.c" -o "$work/program.o"
tools=$(dirname "$CLANG")
"$tools/ld.lld" -e 0 "$work/program.o" -o "$work/program.elf" --section-start=.start=0x10040 -Ttext=0x10080
"$tools/llvm-objcopy" -O binary "$work/program.elf" "$work/program.bin"
{ echo @10; od -An -v -tx4 -w4 "$work/program.bin" 2>/dev/null || hexdump -v -e '1/4 "%08x\n"' "$work/program.bin"; } > "$work/program.hex"

# Each broken copy must be found, otherwise the tests prove nothing.
python3 -I - "$work" <<'P'
import pathlib, sys
work = pathlib.Path(sys.argv[1])
def broken(process, name, module, old, new):
    text = (work / f"memories_{process}.v").read_text()
    start = text.index("module " + module + "(")
    assert old in text[start:], name
    (work / f"broken_{process}_{name}.v").write_text(text[:start] + text[start:].replace(old, new, 1))
broken("ihp-sg13g2", "mask", "data_arrays_0_ext", "{8{RW0_wmask[3]}}, {8{RW0_wmask[2]}}", "{8{RW0_wmask[2]}}, {8{RW0_wmask[3]}}")
broken("ihp-sg13g2", "address", "data_arrays_0_0_ext", ".A_ADDR(RW0_addr)", ".A_ADDR({1'b0, RW0_addr[4:0]})")
broken("ihp-sg13g2", "tag", "tag_array_ext", "assign RW0_rdata = q[24:0]", "assign RW0_rdata = {q[24:8], 8'b0}")
broken("sky130hd", "mask", "data_arrays_0_ext", ".wmask0(RW0_wmask)", ".wmask0({RW0_wmask[2], RW0_wmask[3], RW0_wmask[1:0]})")
broken("sky130hd", "address", "data_arrays_0_0_ext", ".addr0({2'b0, RW0_addr})", ".addr0({3'b0, RW0_addr[4:0]})")
broken("sky130hd", "tag", "tag_array_ext", "assign RW0_rdata = q[24:0]", "assign RW0_rdata = {q[24:8], 8'b0}")
P
cat > "$work/simulate.sh" <<'I'
rtl="AsyncResetReg.v ClockDivider2.v ClockDivider3.v plusarg_reader.v freechips.rocketchip.system.TinyConfig.v"
random="-DPRINTF_COND=0 -DRANDOMIZE_REG_INIT -DRANDOMIZE_MEM_INIT -DRANDOMIZE_GARBAGE_ASSIGN -DRANDOMIZE_INVALID_ASSIGN"
one() { # <process> <wrappers>
  if [ "$1" = sky130hd ]; then define=SKY130; alone=sky130.v; noise=sky130_noise.v; else define=FUNCTIONAL; alone="ihp.v ihp_core.v"; noise=$alone; fi
  iverilog -g2005-sv -D$define -o "$2.alone" memories_test.v "$2.v" $alone && echo "$2 alone: $(vvp -n "$2.alone" | grep errors)"
  iverilog -g2012 $random -D$define -s tile_test -o "$2.tile" tile_test.v "$2.v" $noise $rtl || return 1
  for seed in $3; do
    timeout 120 vvp -n "$2.tile" +seed=$seed > "$2.$seed.out"
    if grep '^report' "$2.$seed.out" | cut -d' ' -f2- | cmp -s - expected; then result=equal; else result=different; fi
    echo "$2 program, seed $seed: $result, $(grep -E '^(cycles|timeout|un)' "$2.$seed.out")"
  done
}
iverilog -V | head -1
for process in ihp-sg13g2 sky130hd; do
  one $process memories_$process "1 2 3" &
  for fault in mask address tag; do one $process broken_${process}_$fault 1 & done
done
wait
I
cp "$recipe/memories_test.v" "$work/"
docker run --rm --network none --platform linux/amd64 -v "$work":/work -w /work "$IVERILOG_IMAGE" bash simulate.sh | sort

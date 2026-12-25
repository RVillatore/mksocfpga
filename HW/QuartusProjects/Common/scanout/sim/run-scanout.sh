#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Questa run of tb_scanout.vhd (video scan-out block HW/QuartusProjects/Common/scanout).
#
# Usage:
#   run-scanout.sh --questa-run PATH --work DIR [--ref REF] [--repo DIR] [--runs "NAME ..."]
#                  [--generics "-GNAME=V ..."] [--rtl-patch FILE] [--label L] [--log FILE]
#
#   --questa-run PATH  wrapper that runs a command with Questa: "PATH --work DIR -- CMD...", the
#                      command running in DIR with vlib/vcom/vsim on the PATH
#   --work DIR         new or empty working directory the wrapper accepts; deleted at the end
#   --ref REF          commit whose scan-out RTL is tested (default HEAD); the RTL comes from git,
#                      never from the working tree
#   --repo DIR         git repository (default: the one this script is in)
#   --runs LIST        named runs, one simulation each (default: all of them, in this order):
#                        vesa32    VESA 1024x768@60, 65/130/50 MHz, 32 bpp, burst 16, FIFO 512
#                        vesa16    the same with 16 bpp
#                        small32   64x16 mode, 32 bpp, burst 4, FIFO 32, unrelated clocks
#                        small16   64x16 mode, 16 bpp, burst 8, FIFO 16, unrelated clocks
#                        small32b1 64x16 mode, 32 bpp, burst 1, 4 outstanding, FIFO 16,
#                                  pixel clock faster than in the other runs
#   --generics G       extra vsim arguments for every run, e.g. "-GSEED=11"
#   --rtl-patch FILE   apply this patch (paths a/<file>.vhd, b/<file>.vhd) to the RTL taken from
#                      git before compiling; used for the deliberate bugs in mutants/ (the log
#                      records the patch and its sha256)
#   --log FILE         full log (default ./scanout-<label>-<UTC>.log)
#
# tb_scanout.vhd and sim.do are copied from the directory of this script (the log records its
# git describe --dirty and the sha256 of every file compiled). Refuses to start (exit 125) while
# a process named quartus*, vsim*, vish, vcom, vopt, qrun or gate runs (one such job at a time).
# Exit 0 = every run printed RESULT: PASS; 1 = a run failed; 2 = usage.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '5,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
die() { echo "run-scanout: $*" >&2; exit "${2:-1}"; }

declare -A RUNG=(
    [vesa32]="-GBPP=32 -GBURST_LEN=16 -GFIFO_ADDR_BITS=9"
    [vesa16]="-GBPP=16 -GBURST_LEN=16 -GFIFO_ADDR_BITS=9"
    [small32]="-GVESA_CHECK=false -GH_ACTIVE=64 -GH_FP=4 -GH_SYNC=8 -GH_BP=12 -GV_ACTIVE=16 -GV_FP=2 -GV_SYNC=3 -GV_BP=4 -GBPP=32 -GBURST_LEN=4 -GFIFO_ADDR_BITS=5 -GMEM_PS=7700 -GPIX_PS=15100 -GCSR_PS=19900 -GFLUSH_TIMEOUT=512 -GSEED=3"
    [small16]="-GVESA_CHECK=false -GH_ACTIVE=64 -GH_FP=4 -GH_SYNC=8 -GH_BP=12 -GV_ACTIVE=16 -GV_FP=2 -GV_SYNC=3 -GV_BP=4 -GBPP=16 -GBURST_LEN=8 -GFIFO_ADDR_BITS=4 -GMEM_PS=7650 -GPIX_PS=15500 -GCSR_PS=20100 -GFLUSH_TIMEOUT=512 -GSEED=5"
    [small32b1]="-GVESA_CHECK=false -GH_ACTIVE=64 -GH_FP=4 -GH_SYNC=8 -GH_BP=12 -GV_ACTIVE=16 -GV_FP=2 -GV_SYNC=3 -GV_BP=4 -GBPP=32 -GBURST_LEN=1 -GMAX_OUTSTANDING=4 -GFIFO_ADDR_BITS=4 -GMEM_PS=7700 -GPIX_PS=12100 -GMEM_LAT=12 -GFLUSH_TIMEOUT=512 -GSEED=9"
)
ALL="vesa32 vesa16 small32 small16 small32b1"
RTL="scanout_pkg scanout_fifo scanout_reader scanout_video scanout"

qrun="" work="" ref=HEAD repo="" label="" log="" generics="" runs=$ALL rtlpatch=""
while [ $# -gt 0 ]; do
    case $1 in
        --questa-run) [ $# -ge 2 ] || usage; qrun=$2; shift 2 ;;
        --work) [ $# -ge 2 ] || usage; work=$2; shift 2 ;;
        --ref) [ $# -ge 2 ] || usage; ref=$2; shift 2 ;;
        --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
        --runs) [ $# -ge 2 ] || usage; runs=$2; shift 2 ;;
        --generics) [ $# -ge 2 ] || usage; generics=$2; shift 2 ;;
        --rtl-patch) [ $# -ge 2 ] || usage; rtlpatch=$(readlink -f "$2"); shift 2 ;;
        --label) [ $# -ge 2 ] || usage; label=$2; shift 2 ;;
        --log) [ $# -ge 2 ] || usage; log=$2; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$qrun" ] && [ -n "$work" ] || usage
[ -x "$qrun" ] || die "--questa-run $qrun is not executable" 2
for r in $runs; do [ -n "${RUNG[$r]:-}" ] || die "unknown run '$r' (one of: $ALL)" 2; done
[[ $generics =~ ^[-A-Za-z0-9_=\ ]*$ ]] || die "bad --generics '$generics'" 2
[ -z "$rtlpatch" ] || [ -r "$rtlpatch" ] || die "--rtl-patch $rtlpatch not readable" 2
[ -n "$repo" ] || repo=$(git -C "$here" rev-parse --show-toplevel)
rev=$(git -C "$repo" rev-parse --verify --quiet "$ref^{commit}") || die "unknown ref $ref" 2
rev=$(git -C "$repo" rev-parse --short "$rev")
[ -n "$label" ] || label=$rev
[[ $label =~ ^[A-Za-z0-9._-]+$ ]] || die "bad label '$label'" 2
stamp=$(date -u +%Y%m%dT%H%M%SZ)
[ -n "$log" ] || log=$PWD/scanout-$label-$stamp.log
[ ! -e "$log" ] || die "log $log exists" 2

busy=$(ps -eo pid=,comm= | awk '$2 ~ /^(quartus|vsim|vsimk|vish|vcom|vopt|qrun|gate$)/ { printf "%s(%s) ", $2, $1 }')
[ -z "$busy" ] || die "another FPGA or gate job is running: $busy" 125

[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || die "work dir $work exists and is not empty" 2
mkdir -p "$work/rtl" "$(dirname "$log")"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
for f in $RTL; do
    git -C "$repo" show "$rev:HW/QuartusProjects/Common/scanout/$f.vhd" > "$work/rtl/$f.vhd"
done
if [ -n "$rtlpatch" ]; then
    patch -s -d "$work/rtl" -p1 --no-backup-if-mismatch < "$rtlpatch" || die "--rtl-patch does not apply" 2
fi
cp "$here/tb_scanout.vhd" "$here/sim.do" "$work/"
{
    [ -z "$rtlpatch" ] || { echo "run-scanout: RTL patched with $(basename "$rtlpatch") sha256 $(sha256sum < "$rtlpatch" | cut -c1-64):"; sed 's/^/run-scanout: | /' "$rtlpatch"; }
    echo "run-scanout: RTL at $rev ($ref), runs: $runs, extra generics: $generics"
    echo "run-scanout: testbench from $(git -C "$repo" describe --always --dirty 2>/dev/null)"
    (cd "$work" && sha256sum rtl/*.vhd tb_scanout.vhd sim.do)
    echo "run-scanout: start $(date -u -Is)"
} | tee "$log"
cmds="set -e; vlib work
vcom -2008 -quiet -work work $(for f in $RTL; do printf 'rtl/%s.vhd ' "$f"; done)
vcom -2008 -quiet -work work tb_scanout.vhd"
for r in $runs; do
    cmds+="
echo '=== run $r: ${RUNG[$r]} $generics'
vsim -c -t ps ${RUNG[$r]} $generics work.tb_scanout -do sim.do"
done
set +e
# log cap: a simulator warning/error with the same text (digits ignored) is kept 5 times
timeout "${SIM_TIMEOUT:-14400}" "$qrun" --work "$work" -- bash -c "$cmds" 2>&1 | awk '
    drop && /^#    Time: / { drop = 0; next }
    { drop = 0 }
    /^# \*\* (Warning|Error)/ { k = $0; gsub(/[0-9]+/, "N", k); if (++seen[k] > 5) { dropped[k]++; drop = 1; next } }
    { print; fflush() }
    END { for (k in dropped) printf "# logcap: %d more of: %s\n", dropped[k], substr(k, 3) }' >> "$log"
rc=${PIPESTATUS[0]}
set -e
echo "run-scanout: container exit $rc, end $(date -u -Is)" >> "$log"
grep -E '^=== run|RESULT|^# \*\* Note: (TB|VID: frame|CSR: STATUS)|Error' "$log" | sed 's/^# \*\* Note: //' || true
n=$(echo "$runs" | wc -w)
np=$(grep -c 'RESULT: PASS' "$log" || true)
echo "run-scanout: $np/$n runs PASS, log $log"
[ "$rc" = 0 ] && [ "$np" = "$n" ]

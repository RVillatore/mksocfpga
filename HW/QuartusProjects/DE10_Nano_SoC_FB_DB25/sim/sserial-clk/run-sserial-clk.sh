#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Questa run of tb_sserial_clk.vhd: sserial_clk.v with HW/hm2/sserialwa.vhd and its real firmware.
#
# Usage:
#   run-sserial-clk.sh --questa-run PATH --work DIR [--generics "-GNAME=V ..."] [--log FILE]
#
#   --questa-run PATH  wrapper that runs a command with Questa: "PATH --work DIR -- CMD...", the
#                      command running in DIR with vlib/vcom/vlog/vsim on the PATH
#   --work DIR         new or empty working directory the wrapper accepts; deleted at the end
#   --generics G       vsim arguments, e.g. "-GFREE_PS=10003" (see the header of the testbench)
#   --log FILE         full log (default ./sserial-clk-<UTC>.log)
#
# All sources are the working-tree files of the checkout this script is in; the log records its
# git describe --dirty and the sha256 of every file. Refuses to start (exit 125) while a
# process named quartus*, vsim*, vish, vcom, vopt, vlog, qrun or gate runs (one such job at a time).
# Exit 0 = RESULT: PASS; 1 = a check failed or the run did not finish; 2 = usage.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '5,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
die() { echo "run-sserial-clk: $*" >&2; exit "${2:-1}"; }

qrun="" work="" log="" generics=""
while [ $# -gt 0 ]; do
    case $1 in
        --questa-run) [ $# -ge 2 ] || usage; qrun=$2; shift 2 ;;
        --work) [ $# -ge 2 ] || usage; work=$2; shift 2 ;;
        --generics) [ $# -ge 2 ] || usage; generics=$2; shift 2 ;;
        --log) [ $# -ge 2 ] || usage; log=$2; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$qrun" ] && [ -n "$work" ] || usage
[ -x "$qrun" ] || die "--questa-run $qrun is not executable" 2
[[ $generics =~ ^[-A-Za-z0-9_=\ ]*$ ]] || die "bad --generics '$generics'" 2
[ -n "$log" ] || log=$PWD/sserial-clk-$(date -u +%Y%m%dT%H%M%SZ).log
[ ! -e "$log" ] || die "log $log exists" 2

busy=$(ps -eo pid=,comm= | awk '$2 ~ /^(quartus|vsim|vsimk|vish|vcom|vopt|vlog|qrun|gate$)/ { printf "%s(%s) ", $2, $1 }')
[ -z "$busy" ] || die "another FPGA or gate job is running: $busy" 125

[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || die "work dir $work exists and is not empty" 2
mkdir -p "$work" "$(dirname "$log")"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
hm2=$here/../../../../hm2
vhdl="log2 decodedstrobe oneofndecode adpram sslbprom sslbpram d8o8sqws uartr8 uartx8 sserialwa"
for f in $vhdl; do
    src=$hm2/$f.vhd
    [ -r "$src" ] || src=$hm2/functions/$f.vhd
    cp "$src" "$work/"
done
cp "$here/../../sserial_clk.v" "$here/tb_sserial_clk.vhd" "$here/sim.do" "$work/"
# the firmware words of the source file, for the comparison with the read-back
grep -v '^ *--' "$work/sslbprom.vhd" | grep -oE 'x"[0-9A-Fa-f]{4}"' | tr -d 'x"' > "$work/rom.hex"
[ "$(wc -l < "$work/rom.hex")" = 2048 ] || die "sslbprom.vhd: expected 2048 firmware words"
{
    echo "run-sserial-clk: tree $(git -C "$here" describe --always --dirty 2>/dev/null), generics: ${generics:-none}"
    (cd "$work" && sha256sum -- *)
    echo "run-sserial-clk: start $(date -u -Is)"
} > "$log"
# 1339: the case over a loop index in sserialwa.vhd (crc8) names only the values the loop has; Quartus accepts it.
# 2718: unused ports of the PLL model.
files=""
for f in $vhdl; do files+=" $f.vhd"; done
cmds="set -e; vlib work
vlog -quiet -work work sserial_clk.v
vcom -2008 -quiet -suppress 1339 -work work$files
vcom -2008 -quiet -work work tb_sserial_clk.vhd
vsim -c -t ps -voptargs='+acc -suppress 1339,2718' -suppress 1339,2718 -L altera_lnsim_ver -L cyclonev_ver $generics work.tb_sserial_clk -do sim.do"
set +e
timeout "${SIM_TIMEOUT:-7200}" "$qrun" --work "$work" -- bash -c "$cmds" >> "$log" 2>&1
rc=$?
set -e
echo "run-sserial-clk: container exit $rc, end $(date -u -Is)" >> "$log"
grep -E 'Note: (PASS|FAIL|MONITOR|RESULT)|\*\* (Error|Fatal)' "$log" | sed 's/^# \*\* Note: //' || true
echo "run-sserial-clk: log $log"
[ "$rc" = 0 ] && [ "$(grep -c 'RESULT: PASS' "$log")" = 1 ]

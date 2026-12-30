#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
#
# Copyright (C) 2026 MeLLo and contributors
#
# Disjunctive dual licence: you may use this file under either the GNU General Public License,
# version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
# License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
#
# Questa run of tb_glue.vhd for the three blocks of this project's bus and reset logic.
#
# Usage: run-glue-sim.sh --questa-run PATH --work DIR [--log FILE] [--seed N]
#                        [--relaxed] [--duts FILE [--src FILE]...]
#
#   --questa-run PATH  wrapper that runs a command with Questa: "PATH --work DIR -- CMD...", the
#                      command running in DIR with vlib/vcom/vlog/vsim on the PATH
#   --work DIR         new or empty working directory the wrapper accepts; deleted at the end
#   --log FILE         full log (default ./glue-sim-<UTC>.log)
#   --relaxed          compare only the output bits the system uses (STRICT=false)
#   --duts FILE        other implementations: a VHDL file with the entities of duts_new.vhd
#   --src FILE         a source of theirs (.v, .sv, .vhd), compiled in the order given
#                      With --duts the blocks of this repository are not compiled.
#
# Exit 0 = all three PASS; 1 = a check failed or a run did not finish; 2 = usage.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '/^# Usage/,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
die() { echo "run-glue-sim: $*" >&2; exit "${2:-1}"; }

qrun="" work="" log="" seed=1 strict=true duts=$here/duts_new.vhd srcs=()
ip=$here/..
own=("$ip/hm2_bus_bridge/hm2_bus_bridge.v" "$ip/hm2_srl16/hm2_srl16.vhd" "$ip/hm2_srl16/srl16e_shim.vhd"
     "$ip/reset_pulse/reset_pulse.vhd")
while [ $# -gt 0 ]; do
    case $1 in
        --relaxed) strict=false; shift; continue ;;
        --questa-run|--work|--log|--seed|--duts|--src) [ $# -ge 2 ] || usage ;;
        *) usage ;;
    esac
    case $1 in
        --questa-run) qrun=$2 ;; --work) work=$2 ;; --log) log=$2 ;; --seed) seed=$2 ;;
        --duts) duts=$2; own=() ;; --src) srcs+=("$2") ;;
    esac
    shift 2
done
[ -n "$qrun" ] && [ -n "$work" ] || usage
[[ $seed =~ ^[0-9]+$ ]] || usage
[ -n "$log" ] || log=$PWD/glue-sim-$(date -u +%Y%m%dT%H%M%SZ).log
[ ! -e "$log" ] || die "log $log exists" 2
[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || die "work dir $work exists and is not empty" 2
mkdir -p "$work"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT

cmds="set -e; vlib work"
for f in ${own[@]+"${own[@]}"} ${srcs[@]+"${srcs[@]}"} "$duts" "$here/tb_glue.vhd"; do
    n=$(basename "$f")
    [ ! -e "$work/$n" ] || die "two source files named $n" 2
    cp "$f" "$work/$n"
    case $n in *.vhd) cmds+="; vcom -2008 -quiet $n" ;; *.v|*.sv) cmds+="; vlog -quiet $n" ;; *) usage ;; esac
done
python3 -I "$here/gen_vectors.py" "$work" "$seed"
for b in bridge srl16 pulse; do
    cmds+="; vsim -c -gBLOCK_NAME=$b -gSTRICT=$strict work.tb_glue -do 'run -all; quit -f'"
done
(cd "$work" && sha256sum -- *) > "$log"
rc=0
timeout 900 "$qrun" --work "$work" -- bash -c "$cmds" >> "$log" 2>&1 || rc=$?
grep -E '\*\* (Error|Fatal|Note: (bridge|srl16|pulse|FAIL|RESULT))' "$log" || true
echo "run-glue-sim: exit $rc, log $log"
[ "$rc" = 0 ] && [ "$(grep -c 'RESULT: PASS' "$log")" = 3 ] && ! grep -q 'RESULT: FAIL' "$log"

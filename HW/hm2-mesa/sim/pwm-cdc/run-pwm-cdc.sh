#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Questa run of tb_pwm_cdc.vhd (PWM register loads clklow -> clkhigh, patch P5 of HW/hm2-mesa).
#
# Usage:
#   run-pwm-cdc.sh --questa-run PATH --work DIR --new-ref REF [--orig-ref REF] [--tree mesa|legacy]
#                  [--repo DIR] [--runs "HCLK_PS:PHASE_PS ..."] [--generics "-GNAME=V ..."]
#                  [--label L] [--log FILE]
#
#   --questa-run PATH  wrapper that runs a command with Questa: "PATH --work DIR -- CMD...", the
#                      command running in DIR with vlib/vcom/vsim on the PATH (for example the
#                      DE10-Nano project's docker/de10-questa/run)
#   --work DIR         new or empty working directory the wrapper accepts; deleted at the end
#   --new-ref REF      commit whose PWM files are tested (library pwm_new)
#   --orig-ref REF     commit with the Mesa originals (library pwm_orig, the reference); default
#                      7a9d6e9, the last quartus-25.1 commit before P5
#   --tree T           mesa (default): pwmrefh, pwmpdmgenh, dpwmpdmgenh of HW/hm2-mesa/upstream at
#                      REF; legacy: pwmrefh, pwmpdmgenh of HW/hm2 at REF (dpwmpdmgenh, absent from
#                      HW/hm2, still from HW/hm2-mesa/upstream at REF)
#   --repo DIR         git repository (default: the one this script is in)
#   --runs LIST        one simulation per HCLK_PS:PHASE_PS pair (clklow is 20000 ps); default
#                      "7501:0 7499:1300 7500:0 50001:0 3001:0 19997:700"
#   --generics G       extra vsim arguments, e.g. "-GS1_TRIALS=100"
#   --log FILE         full log (default ./pwm-cdc-<label>-<UTC>.log)
#
# The PWM entities come from git (git show), never from a working tree; tb_pwm_cdc.vhd and sim.do
# are copied from the directory of this script (the log records its git describe --dirty and the
# sha256 of both). Refuses to start (exit 125) while a
# process named quartus*, vsim*, vish, vcom, vopt, qrun or gate runs (one such job at a time).
# NEW_FIXED (the testbench reads the P5 acknowledge signals) is set when pwmpdmgenh.vhd at REF
# has loadpwmack. Exit 0 = every run printed RESULT: PASS; 1 = a run failed; 2 = usage.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '5,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
die() { echo "run-pwm-cdc: $*" >&2; exit "${2:-1}"; }

qrun="" work="" newref="" origref=7a9d6e9 tree=mesa repo="" label="" log="" generics=""
runs="7501:0 7499:1300 7500:0 50001:0 3001:0 19997:700"
while [ $# -gt 0 ]; do
    case $1 in
        --questa-run) [ $# -ge 2 ] || usage; qrun=$2; shift 2 ;;
        --work) [ $# -ge 2 ] || usage; work=$2; shift 2 ;;
        --new-ref) [ $# -ge 2 ] || usage; newref=$2; shift 2 ;;
        --orig-ref) [ $# -ge 2 ] || usage; origref=$2; shift 2 ;;
        --tree) [ $# -ge 2 ] || usage; tree=$2; shift 2 ;;
        --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
        --runs) [ $# -ge 2 ] || usage; runs=$2; shift 2 ;;
        --generics) [ $# -ge 2 ] || usage; generics=$2; shift 2 ;;
        --label) [ $# -ge 2 ] || usage; label=$2; shift 2 ;;
        --log) [ $# -ge 2 ] || usage; log=$2; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$qrun" ] && [ -n "$work" ] && [ -n "$newref" ] || usage
[ -x "$qrun" ] || die "--questa-run $qrun is not executable" 2
case $tree in mesa|legacy) ;; *) die "--tree must be mesa or legacy" 2 ;; esac
for r in $runs; do [[ $r =~ ^[0-9]+:[0-9]+$ ]] || die "bad run '$r' (HCLK_PS:PHASE_PS)" 2; done
[[ $generics =~ ^[-A-Za-z0-9_=\ ]*$ ]] || die "bad --generics '$generics'" 2
[ -n "$repo" ] || repo=$(git -C "$here" rev-parse --show-toplevel)
new=$(git -C "$repo" rev-parse --verify --quiet "$newref^{commit}") || die "unknown ref $newref" 2
orig=$(git -C "$repo" rev-parse --verify --quiet "$origref^{commit}") || die "unknown ref $origref" 2
new=$(git -C "$repo" rev-parse --short "$new") orig=$(git -C "$repo" rev-parse --short "$orig")
[ -n "$label" ] || label=$new-$tree
[[ $label =~ ^[A-Za-z0-9._-]+$ ]] || die "bad label '$label'" 2
stamp=$(date -u +%Y%m%dT%H%M%SZ)
[ -n "$log" ] || log=$PWD/pwm-cdc-$label-$stamp.log
[ ! -e "$log" ] || die "log $log exists" 2

busy=$(ps -eo pid=,comm= | awk '$2 ~ /^(quartus|vsim|vsimk|vish|vcom|vopt|qrun|gate$)/ { printf "%s(%s) ", $2, $1 }')
[ -z "$busy" ] || die "another FPGA or gate job is running: $busy" 125

[ ! -e "$work" ] || [ -z "$(ls -A "$work")" ] || die "work dir $work exists and is not empty" 2
mkdir -p "$work/orig" "$work/new" "$(dirname "$log")"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
for f in pwmrefh pwmpdmgenh dpwmpdmgenh; do
    git -C "$repo" show "$orig:HW/hm2-mesa/upstream/$f.vhd" > "$work/orig/$f.vhd"
    src=HW/hm2-mesa/upstream/$f.vhd
    [ "$tree" = legacy ] && [ "$f" != dpwmpdmgenh ] && src=HW/hm2/$f.vhd
    git -C "$repo" show "$new:$src" > "$work/new/$f.vhd"
done
fixed=false
grep -q loadpwmack "$work/new/pwmpdmgenh.vhd" && fixed=true
cp "$here/tb_pwm_cdc.vhd" "$here/sim.do" "$work/"
{
    echo "run-pwm-cdc: orig $orig, new $new ($newref) tree $tree, NEW_FIXED=$fixed, runs: $runs, generics: $generics"
    echo "run-pwm-cdc: testbench from $(git -C "$repo" describe --always --dirty 2>/dev/null) ($here)"
    (cd "$work" && sha256sum orig/*.vhd new/*.vhd tb_pwm_cdc.vhd sim.do)
    echo "run-pwm-cdc: start $(date -u -Is)"
} | tee "$log"
cmds="set -e; vlib pwm_orig; vlib pwm_new; vlib work
vcom -2008 -quiet -work pwm_orig orig/pwmrefh.vhd orig/pwmpdmgenh.vhd orig/dpwmpdmgenh.vhd
vcom -2008 -quiet -work pwm_new new/pwmrefh.vhd new/pwmpdmgenh.vhd new/dpwmpdmgenh.vhd
vcom -2008 -quiet -work work tb_pwm_cdc.vhd"
for r in $runs; do
    h=${r%%:*} p=${r#*:}
    cmds+="
echo '=== run HCLK_PS=$h PHASE_PS=$p'
vsim -c -t ps -voptargs=+acc -GHCLK_PS=$h -GPHASE_PS=$p -GNEW_FIXED=$fixed $generics work.tb_pwm_cdc -do sim.do"
done
set +e
# log cap: a simulator warning/error with the same text (digits ignored) is kept 5 times
timeout "${SIM_TIMEOUT:-7200}" "$qrun" --work "$work" -- bash -c "$cmds" 2>&1 | awk '
    drop && /^#    Time: / { drop = 0; next }
    { drop = 0 }
    /^# \*\* (Warning|Error)/ { k = $0; gsub(/[0-9]+/, "N", k); if (++seen[k] > 5) { dropped[k]++; drop = 1; next } }
    { print; fflush() }
    END { for (k in dropped) printf "# logcap: %d more of: %s\n", dropped[k], substr(k, 3) }' >> "$log"
rc=${PIPESTATUS[0]}
set -e
echo "run-pwm-cdc: container exit $rc, end $(date -u -Is)" >> "$log"
grep -E '^=== run|RESULT|REPRO|MONITOR|^# \*\* Note: (S[1-6]|PASS|FAIL S)|Error' "$log" | sed 's/^# \*\* Note: //' || true
n=$(echo "$runs" | wc -w)
np=$(grep -c 'RESULT: PASS' "$log" || true)
echo "run-pwm-cdc: $np/$n runs PASS, log $log"
[ "$rc" = 0 ] && [ "$np" = "$n" ]

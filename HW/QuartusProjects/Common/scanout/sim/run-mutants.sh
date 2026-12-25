#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Checks that tb_scanout finds deliberate bugs: runs run-scanout.sh once per patch in mutants/
# (--rtl-patch) and expects every run to fail.
#
# Usage:
#   run-mutants.sh --questa-run PATH --workdir DIR --logdir DIR [--ref REF] [--runs "NAME ..."]
#                  [MUTANT ...]
#
#   --questa-run PATH  as for run-scanout.sh
#   --workdir DIR      parent of the per-mutant work directories (each must not exist yet)
#   --logdir DIR       one log per mutant: mutant-<name>.log
#   --ref REF          RTL commit the patches are applied to (default HEAD)
#   --runs LIST        run-scanout.sh runs per mutant (default "small32")
#   MUTANT             patch names without .patch (default: all in mutants/)
#
# Output: one line per mutant, "CAUGHT" (the run failed) or "SURVIVED" (it passed), with the
# first failing check from the log. Exit 0 = every mutant caught, 1 = one survived or a patch did
# not apply, 2 = usage.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
usage() { sed -n '5,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }

qrun="" wdir="" ldir="" ref=HEAD runs=small32
while [ $# -gt 0 ]; do
    case $1 in
        --questa-run) [ $# -ge 2 ] || usage; qrun=$2; shift 2 ;;
        --workdir) [ $# -ge 2 ] || usage; wdir=$2; shift 2 ;;
        --logdir) [ $# -ge 2 ] || usage; ldir=$2; shift 2 ;;
        --ref) [ $# -ge 2 ] || usage; ref=$2; shift 2 ;;
        --runs) [ $# -ge 2 ] || usage; runs=$2; shift 2 ;;
        -*) usage ;;
        *) break ;;
    esac
done
[ -n "$qrun" ] && [ -n "$wdir" ] && [ -n "$ldir" ] || usage
if [ $# -gt 0 ]; then names=("$@"); else
    names=(); for p in "$here"/mutants/*.patch; do n=${p##*/}; names+=("${n%.patch}"); done
fi
mkdir -p "$ldir"
bad=0
for n in "${names[@]}"; do
    p=$here/mutants/$n.patch
    [ -r "$p" ] || { echo "$n: no such patch"; bad=1; continue; }
    log=$ldir/mutant-$n.log
    set +e
    "$here/run-scanout.sh" --questa-run "$qrun" --work "$wdir/$n" --ref "$ref" --runs "$runs" \
        --rtl-patch "$p" --label "mutant-$n" --log "$log" > "$ldir/mutant-$n.out" 2>&1
    rc=$?
    set -e
    first=$(grep -m1 -E '^# \*\* (Error|Fatal)' "$log" 2>/dev/null | cut -c1-140 || true)
    case $rc in
        1) echo "$n: CAUGHT  $first" ;;
        0) echo "$n: SURVIVED"; bad=1 ;;
        *) echo "$n: run error rc=$rc (see $ldir/mutant-$n.out)"; bad=1 ;;
    esac
done
exit $bad

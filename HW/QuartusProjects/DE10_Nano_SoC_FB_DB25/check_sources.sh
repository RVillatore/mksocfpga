#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
#
# Copyright (C) 2026 MeLLo and contributors
#
# Disjunctive dual licence: you may use this file under either the GNU General Public License,
# version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
# License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
#
# check_sources.sh MAP_RPT: stop if Quartus read one of the files without a stated licence that this
# project replaced (NOTICE section 4): the old bus bridge, SRL16E with its Altera files, edge detector.
#
# MAP_RPT is the Analysis & Synthesis report. It names every source file Quartus read, however it got there (qsf,
# nested qip, Platform Designer), in its source file list and in the messages; also a file no
# instance uses. Files are matched by path and name, whatever the case.
# Exit 0 = none of them; 1 = found, or the report or its source file list is missing; 2 = usage.
set -euo pipefail

[ $# = 1 ] || { echo "usage: ${0##*/} MAP_RPT" >&2; exit 2; }
grep -q '^; Analysis & Synthesis Source Files Read' "$1" 2>/dev/null \
    || { echo "check_sources: no source file list in $1" >&2; exit 1; }

old='cv-ip[/\\]+(hm2reg_io|edge_detect)[/\\]|cv-megawizard[/\\]'                             # in their directories
old+='|(^|[^A-Za-z0-9_])(hm2reg_io\.v|altera_edge_detector\.v|SRL16E\.vhd|lpm_(mux|shiftreg)16\.vhd)'  # or copied
rc=0
found=$(grep -oiE "[^ ;\"]*($old)[^ ;\"]*" "$1") || rc=$?
case $rc in
    1) echo "check_sources: none of the replaced files was read" ;;
    0) echo "check_sources: Quartus read files that this project must not use:" >&2
       sort -u <<<"$found" >&2
       exit 1 ;;
    *) echo "check_sources: cannot search $1" >&2; exit 1 ;;
esac

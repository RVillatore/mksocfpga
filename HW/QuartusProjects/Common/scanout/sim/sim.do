# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# vsim -c script for tb_scanout (run-scanout.sh). numeric_std warnings are off for the first
# 100 ns (undefined values before the first clock edges of the reset), then on again.
set NumericStdNoWarnings 1
set StdArithNoWarnings 1
onbreak { resume }
run 100 ns
set NumericStdNoWarnings 0
set StdArithNoWarnings 0
run -all
quit -f

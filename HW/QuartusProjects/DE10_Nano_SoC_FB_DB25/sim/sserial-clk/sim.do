# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# vsim -c script for tb_sserial_clk (run-sserial-clk.sh). The registers of sserialwa have no initial value;
# every signal of the block that is still 'U' or 'X' after time 0 is deposited with '0', the assumed FPGA power-up
# state (force -deposit: the next assignment of the design wins).
set NumericStdNoWarnings 1
set StdArithNoWarnings 1
onbreak { resume }
run 0
set n 0
foreach s [find signals -r /tb_sserial_clk/dut/*] {
    if {[catch {set v [examine -radix symbolic $s]}]} { continue }
    if {![regexp {^[01UXZWLH-]+$} $v] || ![regexp {[UX]} $v] || [regexp {[ZWLH-]} $v]} { continue }
    if {[catch {force -deposit $s [string map {U 0 X 0} $v]}]} { continue }
    incr n
}
echo "powerup: $n signals deposited U/X -> 0"
run 500 ns
set NumericStdNoWarnings 0
set StdArithNoWarnings 0
run -all
quit -f

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# vsim -c script for tb_pwm_cdc (run-pwm-cdc.sh). Power-up: the Mesa PWM registers have no
# initial value; as in the smoke simulation of the whole design, every std_logic / vector signal
# of the six DUT instances still 'U' after time 0 is deposited with '0' (force -deposit: the design's
# next assignment wins). 'X' is deposited too: the rate accumulators (acc + latch) are already
# 'X' after run 0 because their latch was 'U' at time 0. Both copies (orig and new) start from
# the same state, which S3 (lockstep) needs.
proc powerup_deposit {root bit} {
    set n 0
    foreach s [find signals -r $root/*] {
        if {[catch {set v [examine -radix symbolic $s]}]} { continue }
        if {![regexp {^[01UXZWLH-]+$} $v]} { continue }
        if {![regexp {[UX]} $v]} { continue }
        if {[regexp {[ZWLH-]} $v]} { continue }
        set z [string map [list U $bit X $bit] $v]
        if {[catch {force -deposit $s $z} err]} { echo "powerup: cannot deposit $s: $err"; continue }
        incr n
    }
    echo "powerup: $n signals deposited U/X -> $bit under $root"
}
set NumericStdNoWarnings 1
set StdArithNoWarnings 1
onbreak { resume }
run 0
foreach i {u_ref_o u_ref_n u_gen_o u_gen_n u_dgen_o u_dgen_n} { powerup_deposit /tb_pwm_cdc/$i 0 }
run 250 ns
set NumericStdNoWarnings 0
set StdArithNoWarnings 0
run -all
quit -f

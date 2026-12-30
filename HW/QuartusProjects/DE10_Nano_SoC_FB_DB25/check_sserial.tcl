# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Timing check of the smart-serial block. Run by build.sh after the compile, in the project directory:
#     quartus_sta -t check_sserial.tcl <project> <report file>
#
# 1. Worst setup, hold, recovery and removal slack within and between the two clocks of the block, clklow (the bus clock)
#    and clkmed. The Timing Analyzer summary has them too, but does not stop a build.
# 2. The paths through the asynchronous clears, which the Timing Analyzer does not report:
#
# HW/hm2/sserialwa.vhd (and sserialwab.vhd of the Mesa tree) clears two registers of the bus clock (clklow) asynchronously from registers of
# clkmed: hcommandreg from lloadcommand1 and hdoorbell from clrhdoorbellreq2. The clear changes the
# register output at once, and that output goes on to registers of clkmed (hcommandreg: the address of the firmware
# ROM). Launch and capture are both on clkmed, so the change has one clkmed period. The Timing
# Analyzer does not follow a path through an asynchronous clear, so this script adds up its two parts for every
# cleared register R (each bit, each instance):
#     A  clkmed register -> asynchronous clear of R (recovery and removal paths)
#     B  R -> clkmed register (setup and hold paths; clock-to-output stands in for clear-to-output)
#     setup slack = slack(B) + (10 - relation(B)) - clock skew(B) - data delay(A) - CLEAR_EXTRA - skew(clkmed)
#     hold slack  = slack(B) + relation(B) + clock skew(B) + data delay(A) - skew(clkmed)
# relation(B) is, for setup, the bound of the hps_clocks sdc and, for hold, the phase shift of clkmed. The first three
# terms are what is left of the clkmed period after B, its setup time and the clock uncertainty.
# CLEAR_EXTRA: allowance for a clear-to-output delay above the clock-to-output one (the Timing Analyzer has no figure).
# skew(clkmed): the worst clock skew of the clkmed paths from flip-flops of the same instance to the end point of B
# (setup: latch clock early, hold: latch clock late), or, if it has none, between any two flip-flops of the instance;
# at least SKEW_MIN.
#
# Not checked: the way from the clear on to clklow, the host reading a command register while it is cleared. The host
# then reads old, new or mixed bits; it polls until all are zero, and a bit that reads zero stays zero.
#
# The script fails (exit status not 0) when a slack is negative, a part has no path, an instance has fewer ROM address
# bits than its ROM needs, clkmed is not the clock of sserial_clk.v, or clkmed clocks something this script does not
# know. A design in which clkmed is not used passes with a note. check_sserial_test.tcl tests it without Quartus.

set CLEAR_EXTRA 1.0
set SKEW_MIN    0.3
set PERIOD      10.0

set project [lindex $quartus(args) 0]
set report  [lindex $quartus(args) 1]
if {$project eq "" || $report eq ""} {
    post_message -type error "usage: quartus_sta -t check_sserial.tcl <project> <report file>"
    qexit -error
}
project_open $project -revision $project
create_timing_netlist
read_sdc
update_timing_netlist

set out [open $report w]
set errors {}
proc finish {} {
    global out errors
    foreach e $errors { puts $out "ERROR: $e"; post_message -type error "smart-serial check: $e" }
    puts $out [expr {[llength $errors] ? "RESULT: smart-serial check FAILED" : "RESULT: smart-serial check passed"}]
    close $out
    project_close
    if {[llength $errors]} { qexit -error } else { qexit -success }
}

# Extreme data delay of the paths of a kind; empty without a path.
proc delay {kind from to sense} {
    set d {}
    foreach_in_collection p [get_timing_paths -$kind -from $from -to $to -npaths 100] { lappend d [get_path_info $p -data_delay] }
    return [lindex [lsort -real $d] [expr {$sense eq "max" ? "end" : 0}]]
}
# Worst path from a register to clkmed end points: slack, clock skew, data delay, relation, end point.
proc part_b {kind from to} {
    global med
    set r {}
    foreach_in_collection p [get_timing_paths -$kind -from $from -to $to -to_clock $med -npaths 1] {
        set r [list [get_path_info $p -slack] [get_path_info $p -clock_skew] [get_path_info $p -data_delay] \
                     [get_path_info $p -clock_relationship] [get_node_info -name [get_path_info $p -to]]]
    }
    return $r
}
# Worst slack from one of the two clocks (low, med) to the other; empty without a path.
proc worst_slack {kind launch latch} {
    set v ""
    set ck(low) [get_clocks FPGA_CLK1_50]
    set ck(med) $::med
    foreach_in_collection p [get_timing_paths -$kind -from_clock $ck($launch) -to_clock $ck($latch) -npaths 1] {
        set s [get_path_info $p -slack]
        if {$v eq "" || $s < $v} { set v $s }
    }
    return $v
}
# Instance names (with the last "|") of a collection of registers.
proc instances {regs} {
    set l {}
    foreach_in_collection r $regs {
        if {[regexp {^(.*\|)[^|]*$} [get_node_info -name $r] -> i]} { lappend l $i }
    }
    return [lsort -unique $l]
}
# A name as a pattern: a backslash of a VHDL name does not match itself.
proc pat {name} { return [string map {\\ ?} $name] }
proc worst_skew {kind sign from to n} {
    global med
    set k ""
    foreach_in_collection p [get_timing_paths -$kind -from_clock $med -to_clock $med -from $from -to $to -npaths $n] {
        set v [expr {$sign * [get_path_info $p -clock_skew]}]
        if {$k eq "" || $v > $k} { set k $v }
    }
    return $k
}
# Worst clkmed skew (sign -1: latch early, 1: latch late) from flip-flops of an instance to an end point.
proc med_skew {kind sign inst end} {
    global SKEW_MIN errors
    if {![info exists ::ffs($inst)]} {
        set ::ffs($inst) [remove_from_collection [get_registers "$inst*"] [get_registers -nowarn "$inst*ram_block* $inst*|RAM*"]]
    }
    # The host-side address of the ROM comes from clklow registers only; its write enable, a clkmed register, ends at
    # the same port clock of the same RAM block.
    regsub {~port([ab])_address_reg.*$} $end {~port\1_*} ends
    set k [worst_skew $kind $sign $::ffs($inst) [get_keepers [pat $ends]] 200]
    if {$k eq ""} {
        # No clkmed register feeds this end point: take the worst skew between any two flip-flops of the instance.
        set key "$::oc $kind $inst"
        if {![info exists ::anyskew($key)]} {
            set ::anyskew($key) [worst_skew $kind $sign $::ffs($inst) $::ffs($inst) 5000]
        }
        set k $::anyskew($key)
    }
    if {$k eq ""} { lappend errors "$::oc: clkmed skew at $end is not known"; return 0 }
    return [expr {max($k, $SKEW_MIN)}]
}

# *sserialwa*:* = the entities sserialwa and sserialwab
set med  [get_clocks -nowarn {ss_clk|*divclk}]
set regs [get_registers -nowarn {*sserialwa*:*|hcommandreg[*]}]
if {[get_collection_size [get_registers -nowarn {*twiddle:*}]] != 0} {
    lappend errors "the design has a twiddle block: it uses clkmed too, and this script does not check its clears"
    finish
}
if {[get_collection_size $regs] == 0} {
    if {[get_collection_size [get_registers -nowarn {*sserialwa*:*}]] != 0} {
        lappend errors "the design has a smart-serial block, but no registers *sserialwa*:*|hcommandreg"
    } elseif {[get_collection_size $med] != 0} {
        lappend errors "the smart-serial clock is in use, but no block known to this script was found"
    } else {
        puts $out "no smart-serial block in this design"
    }
    finish
}
if {[get_collection_size $med] != 1} {
    lappend errors "expected one clock ss_clk|*divclk, found [get_collection_size $med]"
    finish
}
puts $out "clkmed: [query_collection $med], clear-to-output allowance $CLEAR_EXTRA ns"

foreach oc [get_available_operating_conditions] {
    set_operating_conditions $oc
    update_timing_netlist
    puts $out "== $oc"
    # 1. direct paths. Empty is an error where the block always has paths.
    foreach {name launch latch needed} {
        "clklow to clklow" low low {setup hold}
        "clklow to clkmed" low med {setup hold}
        "clkmed to clklow" med low {setup hold recovery removal}
        "clkmed to clkmed" med med {setup hold}
    } {
        set line ""
        foreach check {setup hold recovery removal} {
            set v [worst_slack $check $launch $latch]
            if {$v eq ""} {
                append line [format "  %s %6s" $check -]
                if {$check in $needed} { lappend errors "$oc: $name: no $check path found" }
                continue
            }
            append line [format "  %s %6.3f" $check $v]
            if {$v < 0} { lappend errors [format "%s: %s: %s slack %.3f" $oc $name $check $v] }
        }
        puts $out [format "  %-19s%s" $name $line]
    }
    # 2. paths through the asynchronous clears
    foreach {name reg clr to} {
        "ROM address"        hcommandreg[*] lloadcommand1*    *ram_block*
        "command to clkmed"  hcommandreg[*] lloadcommand1*    *
        "doorbell to clkmed" hdoorbell*     clrhdoorbellreq2* *
    } {
        array unset best
        array unset bits
        set n 0
        foreach_in_collection r [get_registers "*sserialwa*:*|$reg"] {
            set rn [get_node_info -name $r]
            regexp {^(.*\|)[^|]*$} $rn -> inst
            set esc [pat $inst]
            set c [get_registers "$esc$clr"]
            set ends [get_keepers "$esc$to"]
            foreach {check part_a sense sign} {setup recovery max -1 hold removal min 1} {
                set b [part_b $check $r $ends]
                if {[llength $b] == 0} { continue }     ;# this bit has no such path
                set a [delay $part_a $c $r $sense]
                if {$a eq ""} { lappend errors "$oc: $rn: no $part_a path from $clr"; continue }
                lassign $b slack skew data rel end
                set k [med_skew $check $sign $esc $end]
                if {$check eq "setup"} {
                    set x [expr {$slack + $PERIOD - $rel - $skew - $a - $CLEAR_EXTRA - $k}]
                } else {
                    set x [expr {$slack + $rel + $skew + $a - $k}]
                }
                incr n
                if {$name eq "ROM address"} {
                    regexp {hcommandreg\[(\d+)\]} $rn -> bit
                    set bits($check,$inst,$bit) 1
                }
                if {![info exists best($check)] || $x < [lindex $best($check) 0]} {
                    set best($check) [list $x $a $data $k $rn $end]
                }
            }
        }
        if {$name eq "ROM address"} {
            # 2048 words in sserialwa, 4096 in sserialwab; duplicates of a register count once
            foreach inst [instances $regs] {
                set want [expr {[string match {*sserialwab:*} $inst] ? 12 : 11}]
                foreach check {setup hold} {
                    set have [llength [array names bits "$check,[pat $inst]*"]]
                    if {$have < $want} { lappend errors "$oc: $inst $have ROM address bits with a $check path, expected $want" }
                }
            }
        }
        foreach check {setup hold} {
            if {![info exists best($check)]} { lappend errors "$oc: $name: no $check path found"; continue }
            lassign $best($check) x a data k rn end
            puts $out [format "  %-19s %-5s slack %6.3f  (A %.3f, B %.3f, clkmed skew %.3f)  %s -> %s" $name $check $x $a $data $k \
                [regsub {^.*sserialwab?:} $rn {}] [regsub {^.*sserialwab?:} $end {}]]
            if {$x < 0} { lappend errors [format "%s: %s: %s slack %.3f" $oc $name $check $x] }
        }
        puts $out "  $name: $n register checks"
    }
}
finish

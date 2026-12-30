# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Test of check_sserial.tcl without Quartus: a plain Tcl interpreter with stand-ins for the timing commands.
#     tclsh check_sserial_test.tcl [<check_sserial.tcl>]
# One PASS or FAIL line per case; exit status 0 = all pass. The stand-ins return made-up delays, so this tests
# the decisions of the script, not the Quartus commands.

set script [expr {[llength $argv] ? [lindex $argv 0] : [file join [file dirname [info script]] check_sserial.tcl]}]
set report [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] check_sserial_test.[pid]]
set fails 0

# Stand-ins. cfg: blocks = {entity address-bits ...}, clock = clkmed exists, slack(<check>,<from>,<to>) = worst direct
# slack ("none" = no path), nobit = register without paths, clear = delay to the asynchronous clears.
set mock {
    proc project_open args {}
    proc project_close args {}
    proc create_timing_netlist args {}
    proc read_sdc args {}
    proc update_timing_netlist args {}
    proc set_operating_conditions args {}
    proc post_message args {}
    proc get_available_operating_conditions {} { return {slow fast} }
    proc qexit {how} { set ::how $how; error QEXIT }
    # a collection is a list; its elements are handed out as collections of one
    proc foreach_in_collection {v c body} {
        set l {}
        foreach x $c { lappend l [list $x] }
        uplevel 1 [list foreach $v $l $body]
    }
    proc get_collection_size {c} { return [llength $c] }
    proc query_collection {c} { return $c }
    proc get_node_info {opt n} { return [lindex $n 0] }
    proc get_path_info {p opt} { return [dict get [lindex $p 0] $opt] }
    proc remove_from_collection {a b} {
        set l {}
        foreach x $a { if {$x ni $b} { lappend l $x } }
        return $l
    }
    proc nodes {} {
        set l {}
        set i 0
        foreach {entity bits} $::cfg(blocks) {
            set p "top|$entity:\\make:$i:block|"
            incr i
            for {set b 0} {$b < 16} {incr b} { lappend l "${p}hcommandreg\[$b\]" }
            lappend l "${p}hcommandreg\[3\]~DUPLICATE" ${p}hdoorbell ${p}lloadcommand1 ${p}clrhdoorbellreq2 ${p}cpu ${p}rom|ram_block1a0~porta_address_reg0
        }
        return $l
    }
    proc get_registers args {
        set l {}
        foreach p [lindex $args end] {
            set p [string map {[ \\[ ] \\]} $p]
            foreach n [nodes] { if {[string match $p $n] && $n ni $l} { lappend l $n } }
        }
        return $l
    }
    proc get_keepers args { return [get_registers [lindex $args end]] }
    proc get_clocks args {
        set c [lindex $args end]
        if {$c eq "FPGA_CLK1_50"} { return low }
        return [expr {$::cfg(clock) ? "med" : ""}]
    }
    proc path {slack data to} {
        return [list [dict create -slack $slack -clock_skew -0.1 -data_delay $data -clock_relationship 6.6 -to [list $to]]]
    }
    proc get_timing_paths args {
        set kind [string range [lindex $args 0] 1 end]
        array set a {-from "" -to "" -from_clock "" -to_clock ""}
        array set a [lrange $args 1 end]
        if {$a(-from) eq "" && $a(-to) eq ""} {
            set s 1.0
            if {$kind in {recovery removal} && $a(-from_clock) eq "low"} { set s none }
            set k $kind,$a(-from_clock),$a(-to_clock)
            if {[info exists ::cfg($k)]} { set s $::cfg($k) }
            return [expr {$s eq "none" ? {} : [path $s 2.0 x]}]
        }
        if {$kind in {recovery removal}} { return [path 1.0 $::cfg(clear) [lindex $a(-to) 0]] }
        set from [lindex $a(-from) 0]
        set to [lindex $a(-to) end]
        if {[llength $a(-from)] == 1} {
            if {$from eq $::cfg(nobit)} { return {} }
            # the ROM address bits reach the ROM, the others the processor
            foreach {entity bits} $::cfg(blocks) { if {[string match "top|$entity:*" $from]} break }
            if {[regexp {hcommandreg\[(\d+)\]} $from -> b] && $b >= $bits} {
                set to [lsearch -inline $a(-to) *cpu]
                if {$to eq ""} { return {} }
            }
        }
        return [path 1.0 3.5 $to]
    }
}

proc run {name want text args} {
    global script report mock fails
    set i [interp create]
    $i eval $mock
    $i eval {array set cfg {blocks {sserialwa 11 sserialwa 11} clock 1 nobit "" clear 2.5}}
    $i eval [list array set cfg $args]
    $i eval [list array set quartus [list args [list project $report]]]
    set r [catch {$i eval [list source $script]} msg]
    set how [expr {$msg eq "QEXIT" ? [$i eval {set how}] : "script error: $msg"}]
    catch {$i eval {close $out}}
    interp delete $i
    set f [open $report]; set t [read $f]; close $f
    set result [expr {$want eq "-success" ? "RESULT: smart-serial check passed" : "RESULT: smart-serial check FAILED"}]
    if {$how eq $want && [string first $result $t] >= 0 && [string match "*$text*" $t]} {
        puts "PASS $name"
    } else {
        puts "FAIL $name: $how, want $want with '$text'"
        foreach l [split $t \n] { if {[string match "ERROR:*" $l]} { puts "    $l" } }
        incr fails
    }
}

run "two sserialwa blocks" -success "ROM address*setup slack"
foreach {check from to} {setup low med  hold low med  setup med low  hold med low  recovery med low  removal med low
                         setup med med  hold med med  setup low low  hold low low  recovery low low  removal med med} {
    run "negative $check slack, clk$from to clk$to" -error "clk$from to clk$to: $check slack -0.040" $check,$from,$to -0.04
}
foreach {check from to} {setup low med  hold low med  setup med low  hold med low} {
    run "no $check path from clk$from to clk$to" -error "no $check path found" $check,$from,$to none
}
run "path through the clear too long" -error "ROM address: setup slack -" clear 9.0
run "one ROM address bit without a path" -error "10 ROM address bits" nobit "top|sserialwa:\\make:1:block|hcommandreg\[7\]"
run "duplicate without a path" -success "" nobit "top|sserialwa:\\make:1:block|hcommandreg\[3\]~DUPLICATE"
run "sserialwab block" -success "ROM address*setup slack" blocks {sserialwab 12}
run "sserialwab block, clear too long" -error "ROM address: setup slack -" blocks {sserialwab 12} clear 9.0
run "sserialwab block with 11 address bits" -error "11 ROM address bits" blocks {sserialwab 11}
run "both kinds, the second one short of a bit" -error "11 ROM address bits" blocks {sserialwa 11 sserialwab 11}
run "no block, clock not used" -success "no smart-serial block" blocks {} clock 0
run "no block, clock in use" -error "no block known" blocks {} clock 1
run "block without its clock" -error "expected one clock" clock 0
run "twiddle block" -error "twiddle" blocks {sserialwa 11 twiddle 11}
file delete $report
puts "check_sserial_test: [expr {$fails ? "$fails FAILED" : "all passed"}]"
exit [expr {$fails > 0}]

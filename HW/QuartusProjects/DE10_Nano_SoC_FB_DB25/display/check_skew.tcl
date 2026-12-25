# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Skew check of the display variant (build.sh with VARIANT=display), after the compile:
#     quartus_sta -t display/check_skew.tcl <project> <report file>
# run in the project directory. The set_max_skew bounds of display/display.sdc are the only
# timing bound on the scan-out block's clock-domain crossings, and the Timing Analyzer summary
# that build.sh reads for setup and hold has no max-skew results, so this script checks them in
# every operating condition and fails (exit status not 0) when
#   - a skew slack is negative,
#   - a set_max_skew constraint was ignored (e.g. a pattern that matches nothing),
#   - a set_max_skew constraint was applied but has no path to analyse (it would pass empty), or
#   - there is no set_max_skew constraint at all.
# The report file gets one line per constraint and operating condition and the verdict.

set project [lindex $quartus(args) 0]
set report  [lindex $quartus(args) 1]
if {$project eq "" || $report eq ""} {
    post_message -type error "usage: quartus_sta -t check_skew.tcl <project> <report file>"
    qexit -error
}

project_open $project -revision $project
create_timing_netlist
read_sdc
update_timing_netlist

set tmp "$report.tmp"
set errors {}

# Rows "; set_max_skew ; ..." of a report table written to a file; returns the cells of each.
proc skew_rows {file} {
    set rows {}
    set fh [open $file r]
    while {[gets $fh line] >= 0} {
        if {[regexp {^; set_max_skew +;} $line]} {
            set cells {}
            foreach c [lrange [split $line ";"] 1 end-1] { lappend cells [string trim $c] }
            lappend rows $cells
        }
    }
    close $fh
    return $rows
}

# Applied and ignored set_max_skew constraints.
report_sdc -file $tmp
set applied [llength [skew_rows $tmp]]
report_sdc -ignored -file $tmp
set ignored [llength [skew_rows $tmp]]
file delete $tmp

set out [open $report w]
puts $out "set_max_skew constraints applied: $applied, ignored: $ignored"
if {$applied == 0} { lappend errors "no set_max_skew constraint applied" }
if {$ignored != 0} { lappend errors "$ignored set_max_skew constraint(s) ignored (see report_sdc -ignored)" }

foreach oc [get_available_operating_conditions] {
    set_operating_conditions $oc
    update_timing_netlist
    report_max_skew -detail summary -panel_name "max skew $oc" -file $tmp
    set rows [skew_rows $tmp]
    file delete $tmp
    puts $out "== $oc: [llength $rows] constraint(s) with paths"
    foreach r $rows {
        # cells: command, slack, required skew, actual skew, from, to
        set slack [lindex $r 1]
        puts $out [format "  slack %8s  required %6s  actual %6s  from %s" $slack [lindex $r 2] [lindex $r 3] [lindex $r 4]]
        if {![string is double -strict $slack] || $slack < 0} {
            lappend errors "$oc: skew slack $slack for [lindex $r 4]"
        }
    }
    if {[llength $rows] != $applied} {
        lappend errors "$oc: [llength $rows] of $applied set_max_skew constraints have paths"
    }
}

if {[llength $errors] == 0} {
    puts $out "RESULT: skew check passed"
    close $out
    post_message -type info "display skew check passed, see $report"
    project_close
    qexit -success
}
foreach e $errors { puts $out "ERROR: $e"; post_message -type error "display skew check: $e" }
puts $out "RESULT: skew check FAILED"
close $out
project_close
qexit -error

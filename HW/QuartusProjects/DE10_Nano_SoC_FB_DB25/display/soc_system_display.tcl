# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Platform Designer script of the display variant (build.sh with VARIANT=display):
#     qsys-script --search-path='../../cv-ip/**/*,$' --script=display/soc_system_display.tcl
# run in the project directory. It reads soc_system_core.qsys (not changed) and writes
# soc_system_display_core.qsys (generated, not in git) with three additions for the scan-out
# block (HW/QuartusProjects/Common/scanout) in display/soc_system.v:
#   1. hps_0.f2h_sdram0_data, the FPGA-to-SDRAM port 0 (AXI-3, 128 bit, as configured in
#      soc_system_core.qsys), exported as f2h_sdram0_data: the scan-out read master.
#   2. pll_lcd.outclk0 (130 MHz) exported as sdram_clk and hps_0.f2h_sdram0_clock exported as
#      f2h_sdram0_clock (instead of the internal connection between them): the wrapper feeds the
#      port and the scan-out read master from the same clock.
#   3. an Avalon-MM bridge display_csr_bridge (32 bit, 32 bytes) on mm_bridge_0, i.e. the
#      lightweight HPS-to-FPGA bridge, at offset 0x31000 (physical 0xFF231000), its master
#      exported as display_csr: the scan-out registers. Clock and reset as mm_bridge_0.
# Nothing else changes; the HPS configuration (and with it the U-Boot handoff) is the same.

package require qsys

load_system soc_system_core.qsys

# 1. FPGA-to-SDRAM port 0
add_interface f2h_sdram0_data axi end
set_interface_property f2h_sdram0_data EXPORT_OF hps_0.f2h_sdram0_data

# 2. its clock, through the wrapper
remove_connection pll_lcd.outclk0/hps_0.f2h_sdram0_clock
add_interface sdram_clk clock start
set_interface_property sdram_clk EXPORT_OF pll_lcd.outclk0
add_interface f2h_sdram0_clock clock end
set_interface_property f2h_sdram0_clock EXPORT_OF hps_0.f2h_sdram0_clock

# 3. register window of the scan-out block
add_instance display_csr_bridge altera_avalon_mm_bridge
set_instance_parameter_value display_csr_bridge DATA_WIDTH 32
set_instance_parameter_value display_csr_bridge SYMBOL_WIDTH 8
set_instance_parameter_value display_csr_bridge ADDRESS_UNITS SYMBOLS
set_instance_parameter_value display_csr_bridge USE_AUTO_ADDRESS_WIDTH 0
set_instance_parameter_value display_csr_bridge ADDRESS_WIDTH 5
set_instance_parameter_value display_csr_bridge MAX_BURST_SIZE 1
set_instance_parameter_value display_csr_bridge MAX_PENDING_RESPONSES 4
set_instance_parameter_value display_csr_bridge LINEWRAPBURSTS 0
set_instance_parameter_value display_csr_bridge PIPELINE_COMMAND 1
set_instance_parameter_value display_csr_bridge PIPELINE_RESPONSE 1
set_instance_parameter_value display_csr_bridge USE_RESPONSE 0

set clk_src ""
set rst_srcs {}
foreach c [get_connections] {
    set ends [split $c /]
    if {[string equal [lindex $ends 1] "mm_bridge_0.clk"]} { set clk_src [lindex $ends 0] }
    if {[string equal [lindex $ends 1] "mm_bridge_0.reset"]} { lappend rst_srcs [lindex $ends 0] }
}
if {[string equal $clk_src ""] || [llength $rst_srcs] == 0} {
    error "soc_system_display.tcl: clock or reset of mm_bridge_0 not found"
}
add_connection $clk_src display_csr_bridge.clk
foreach r $rst_srcs { add_connection $r display_csr_bridge.reset }
add_connection mm_bridge_0.m0 display_csr_bridge.s0
set_connection_parameter_value mm_bridge_0.m0/display_csr_bridge.s0 baseAddress 0x00031000
add_interface display_csr avalon start
set_interface_property display_csr EXPORT_OF display_csr_bridge.m0

validate_system
save_system soc_system_display_core.qsys

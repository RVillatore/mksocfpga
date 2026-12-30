# SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
#
# Copyright (C) 2026 MeLLo and contributors
#
# Disjunctive dual licence: you may use this file under either the GNU General Public License,
# version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
# License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
#
# Platform Designer component of hm2_bus_bridge.v: Avalon-MM slave to the HostMot2 register bus.
# Written with the "Component Interface Tcl Reference" of the Platform Designer user guide.

package require qsys

set_module_property NAME hm2_bus_bridge
set_module_property DISPLAY_NAME "HostMot2 bus bridge"
set_module_property DESCRIPTION "Avalon-MM slave to the HostMot2 register bus, with interrupt"
set_module_property GROUP "HostMot2"
set_module_property AUTHOR "MeLLo and contributors"
set_module_property VERSION 1.0
set_module_property EDITABLE false

add_fileset synth QUARTUS_SYNTH
set_fileset_property synth TOP_LEVEL hm2_bus_bridge
add_fileset_file hm2_bus_bridge.v VERILOG PATH hm2_bus_bridge.v TOP_LEVEL_FILE

add_parameter ADDR_WIDTH INTEGER 14 "Width of the word address"
set_parameter_property ADDR_WIDTH DISPLAY_NAME "Word address width"
set_parameter_property ADDR_WIDTH ALLOWED_RANGES 2:28
set_parameter_property ADDR_WIDTH HDL_PARAMETER true

add_interface clock clock end
add_interface_port clock clk clk Input 1

add_interface reset reset end
set_interface_property reset associatedClock clock
set_interface_property reset synchronousEdges DEASSERT
add_interface_port reset reset_n reset_n Input 1

# Bus timing, in clocks. The registered write of the bridge needs holdTime >= 1; HostMot2 gets
# setupTime + 2 clocks for its read decode. Drivers and constraints rely on these values.
add_interface slave avalon end
set_interface_property slave associatedClock clock
set_interface_property slave associatedReset reset
set_interface_property slave addressUnits WORDS
set_interface_property slave bitsPerSymbol 8
set_interface_property slave timingUnits Cycles
set_interface_property slave setupTime 2
set_interface_property slave readWaitTime 2
set_interface_property slave readLatency 0
set_interface_property slave writeWaitTime 0
set_interface_property slave holdTime 2
set_interface_property slave isMemoryDevice true
add_interface_port slave avs_address address Input ADDR_WIDTH
add_interface_port slave avs_chipselect chipselect Input 1
add_interface_port slave avs_read read Input 1
add_interface_port slave avs_write write Input 1
add_interface_port slave avs_writedata writedata Input 32
add_interface_port slave avs_readdata readdata Output 32

add_interface slv_irq interrupt end
set_interface_property slv_irq associatedClock clock
set_interface_property slv_irq associatedReset reset
set_interface_property slv_irq associatedAddressablePoint slave
add_interface_port slv_irq ins_irq irq Output 1

add_interface pins conduit end
set_interface_property pins associatedClock clock
set_interface_property pins associatedReset reset
add_interface_port pins hm2_address hm2_address Output ADDR_WIDTH
add_interface_port pins hm2_chipsel hm2_chipsel Output 1
add_interface_port pins hm2_read hm2_read Output 1
add_interface_port pins hm2_write hm2_write Output 1
add_interface_port pins hm2_dataout hm2_dataout Output 32
add_interface_port pins hm2_datain hm2_datain Input 32
add_interface_port pins hm2_int_in hm2_int_in Input 1

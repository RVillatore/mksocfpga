# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# HPS-to-FPGA user clock constraints of DE10_Nano_SoC_FB_DB25. Listed in the qsf after the
# soc_system_core qip: the generated soc_system_core_hps_0_fpga_interfaces.sdc creates the HPS user
# clocks from the Platform Designer settings and is read after DE10_Nano_SoC_FB_DB25.sdc, so a
# create_clock for them has to come later still to take effect.

# h2f_user2_clk is HostMot2 clkhigh (PWM). The IP sdc gives it 5 ns (200 MHz). Under our U-Boot
# handoff it is the HPS SDRAM PLL (VCO 800 MHz) divided down to 800/6 = 133.33 MHz (7.5 ns), the
# frequency the IDROM reports as ClockHigh. The FPGA design does not set this frequency:
# the period below is valid only while the U-Boot handoff gives h2f_user2 133.33 MHz or less. A
# faster handoff (e.g. 200 MHz) needs this create_clock period and the four set_max_delay /
# set_min_delay bounds below (7.5 and -7.5 ns, one clkhigh period) changed to the new period, and a
# rebuild; a build made for 7.5 ns is not checked against a shorter period.
create_clock -period 7.5 [get_pins -compatibility_mode *|fpga_interfaces|clocks_resets|h2f_user2_clk]

# h2f_user2_clk comes from an HPS PLL and has no phase relation to the 50 MHz board clocks, so the
# clklow <-> clkhigh crossings of HostMot2 are asynchronous. They are built for that (pwmrefh /
# pwmpdmgenh / dpwmpdmgenh with the request/acknowledge handshake of patch P5 in HW/hm2-mesa, same
# change in HW/hm2): the bus side writes a pre-register and sets a request; clkhigh takes the
# request through two flip-flops, loads the pre-register only when both are set and then sets an
# acknowledge; the bus side takes the acknowledge through two flip-flops and only then clears the
# request; clkhigh clears the acknowledge when the synchronised request is gone. The bus side
# writes the pre-register only while its request and its synchronised copy of the acknowledge are
# both clear. Instead of a cut, every crossing path
# is bounded to one clkhigh period (7.5 ns): data launched with the request has then settled before
# the synchronised request loads it; the clkhigh -> clklow paths are the acknowledge levels into
# their two-flop synchronisers. No hold requirement applies to these paths (the data is
# quasi-static, request and acknowledge are synchronised), hence the negative minimum. A
# set_clock_groups -asynchronous would override these bounds, so it is not used.
set_max_delay -from [get_clocks FPGA_CLK1_50] -to [get_clocks *h2f_user2_clk] 7.5
set_max_delay -from [get_clocks *h2f_user2_clk] -to [get_clocks FPGA_CLK1_50] 7.5
set_min_delay -from [get_clocks FPGA_CLK1_50] -to [get_clocks *h2f_user2_clk] -7.5
set_min_delay -from [get_clocks *h2f_user2_clk] -to [get_clocks FPGA_CLK1_50] -7.5

# HostMot2 clkmed (the SSerial processors) is not an HPS clock: sserial_clk.v makes it with an FPGA PLL
# from FPGA_CLK1_50. derive_pll_clocks (DE10_Nano_SoC_FB_DB25.sdc) creates it, related to FPGA_CLK1_50,
# and every clklow <-> clkmed path is analysed as an ordinary path: setup, hold, recovery and removal.
# Do not relax these paths (set_min_delay, set_false_path, set_clock_groups, a set_max_delay above the
# clock relation): sserialwa.vhd has no synchronisers for them and relies on this analysis.
#
# One kind of path is not in it: a clkmed register clears a clklow register asynchronously, and the output of that
# register goes on to clkmed registers, among them the address of the firmware ROM. Both parts together must fit
# in one clkmed period (10 ns), but the Timing Analyzer does not follow a path through a clear. So each
# part gets a bound tighter than its clock relation of 10 ns. The bounds include the clock skew. They are
# guides for the Fitter; README.md (SSerial) says how they were chosen. They only
# tighten setup and recovery; hold and removal stay as they are. check_sserial.tcl checks the sum
# after the compile.
# *sserialwa*:* is sserialwa and, in the Mesa tree, sserialwab.
set ss_cleared [get_registers -nowarn {*sserialwa*:*|hcommandreg[*] *sserialwa*:*|hdoorbell*}]
if {[get_collection_size $ss_cleared] > 0} {
    set_max_delay -from [get_registers {*sserialwa*:*|lloadcommand1* *sserialwa*:*|clrhdoorbellreq2*}] -to $ss_cleared 5.0
    set_max_delay -from $ss_cleared -to [get_clocks {ss_clk|*divclk}] 6.8
}

# sserial_clk.v shifts clkmed by 417 ps against clklow. Data launched by clklow is meant for the next but one rising
# edge of clkmed (10.4 ns later); without this line the analysis would take the edge after 0.4 ns. The hold check stays
# at that first edge. The constraint also covers the enable of the clock gate (run in sserial_clk.v): the Timing Analyzer
# models its register on the rising edge, although the falling edge is selected, so the time to that falling edge
# (5.4 ns) is not checked. It does not matter which edge takes the enable: run changes once when the clock starts and
# once if the lock is lost. A falling-edge register changes the gate while the clock is low and has half a period to settle.
if {[get_collection_size [get_clocks -nowarn {ss_clk|*divclk}]] > 0} {
    set_multicycle_path -setup -end 2 -from [get_clocks {FPGA_CLK1_50}] -rise_to [get_clocks {ss_clk|*divclk}]
}

# clkhigh <-> clkmed: HostMot2 has no path between them, and no constraint is set, on purpose: a path
# added later is then analysed against the closest edges (2.5 ns). If it is slower than that it shows as
# negative slack in <project>.<layout>.sta.summary; build.sh only prints a warning for that and still exits 0,
# so read the summary (check_sserial.tcl stops the build only for clklow and clkmed). A short path can meet 2.5 ns and is then not reported at all.
#
# h2f_user0_clk (HPS user clock 0) has no load in this design, so the create_clock of the IP sdc for it
# matches nothing.

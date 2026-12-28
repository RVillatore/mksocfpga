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

# h2f_user0_clk is HostMot2 clkmed: the SSerial processors and, in the Mesa tree, a few more modules
# (twiddle). Under our U-Boot handoff it is the HPS main PLL (VCO 1600 MHz) divided by 16 = 100 MHz,
# the period of 10 ns the IP sdc gives it and the ClockMed of the card files, so it is not redefined
# here. clkmed (main PLL), clkhigh (SDRAM PLL) and clklow (FPGA_CLK1_50, a board oscillator output) come
# from three different PLLs without a known phase between them.
#
# clklow <-> clkmed (sserialwa.vhd): the host writes the command, the data and the interface
# registers, then the processor, which polls the doorbell flag, reads them; the processor writes its
# results, then clears the command register, which the host polls. Every value is held for several
# clocks before the other side uses it, so it only has to settle within one clock period. Without the
# lines below the two clocks are analysed as related, with edges assumed aligned: the setup requirement
# is then one clkmed period, which happens to be the right bound, but it rests on that phase, and the
# hold and removal checks against a coincident edge mean nothing for these clocks. So, as for clkhigh:
# each path is bounded to one clkmed period (10 ns), the setup limit is not relaxed, and hold is
# released. The bound does not make a synchroniser: see README.md, "SSerial: crossings without a
# synchroniser".
#
# clkhigh <-> clkmed: HostMot2 has no path between them, and no constraint is set, on purpose: a path
# added later is then analysed against the closest edges (2.5 ns). If it is slower than that it shows as
# negative slack in <project>.<layout>.sta.summary; build.sh only prints a warning for that and still exits 0,
# so read the summary. A short path can meet 2.5 ns and is then not reported at all.
#
# In a layout without SSerial nothing uses the clock, Quartus removes the pin and the IP sdc's
# create_clock matches nothing: then there is nothing to constrain.
if {[get_collection_size [get_clocks -nowarn *h2f_user0_clk]] > 0} {
    post_message -type info "hps_clocks sdc: h2f_user0_clk (HostMot2 clkmed) in use, crossings with FPGA_CLK1_50 bounded to 10 ns"
    set_max_delay -from [get_clocks FPGA_CLK1_50] -to [get_clocks *h2f_user0_clk] 10
    set_max_delay -from [get_clocks *h2f_user0_clk] -to [get_clocks FPGA_CLK1_50] 10
    set_min_delay -from [get_clocks FPGA_CLK1_50] -to [get_clocks *h2f_user0_clk] -10
    set_min_delay -from [get_clocks *h2f_user0_clk] -to [get_clocks FPGA_CLK1_50] -10
} else {
    post_message -type info "hps_clocks sdc: h2f_user0_clk (HostMot2 clkmed) not in this design"
}

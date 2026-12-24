#**************************************************************
# This .sdc file is created by Terasic Tool.
# Users are recommended to modify this file to match users logic.
#**************************************************************

#**************************************************************
# Create Clock
#**************************************************************
# FPGA_CLK1_50 clocks soc_system, the ADC block and the other fabric logic, HostMot2 clklow included.
# Not on it: HostMot2 clkhigh (h2f_user2_clk) and the two pll_lcd outputs: outclk1 (65 MHz) only
# drives HDMI_TX_CLK; outclk0 (130 MHz) clocks the HPS f2h_sdram0 port, enabled but with no master.
# FPGA_CLK2_50 and FPGA_CLK3_50 clock nothing; they stay declared so that logic added on them later
# is timed. They come from the same CDCE937 as FPGA_CLK1_50 but with no guaranteed phase, so such
# logic must not exchange data with FPGA_CLK1_50 logic without a synchroniser.
# HPS user clocks (HostMot2 clkhigh): DE10_Nano_SoC_FB_DB25_hps_clocks.sdc.
create_clock -period "50.0 MHz" [get_ports FPGA_CLK1_50]
create_clock -period "50.0 MHz" [get_ports FPGA_CLK2_50]
create_clock -period "50.0 MHz" [get_ports FPGA_CLK3_50]
create_clock -period "65.0 MHz" [get_ports HDMI_TX_CLK]
# for enhancing USB BlasterII to be reliable, 25MHz
create_clock -name {altera_reserved_tck} -period 40 {altera_reserved_tck}
set_input_delay -clock altera_reserved_tck -clock_fall 3 [get_ports altera_reserved_tdi]
set_input_delay -clock altera_reserved_tck -clock_fall 3 [get_ports altera_reserved_tms]
set_output_delay -clock altera_reserved_tck 3 [get_ports altera_reserved_tdo]

#**************************************************************
# Create Generated Clock
#**************************************************************
derive_pll_clocks



#**************************************************************
# Set Clock Latency
#**************************************************************



#**************************************************************
# Set Clock Uncertainty
#**************************************************************
derive_clock_uncertainty



#**************************************************************
# Set Input Delay
#**************************************************************
# LTC2308 ADC (soc_adc_ltc2308, clocked by FPGA_CLK1_50, 20 ns). All four pins are timed
# against FPGA_CLK1_50 at its input port; the block makes SCK, SDI and CONVST in registers of
# that clock and samples SDO in a register of that clock, so the ADC interface is a
# system-synchronous one with SCK as data.
#
# SDO: the ADC changes SDO tdDO after SCK falls. The block launches SCK falling at clock edge k
# and uses the SDO value its input register captured at edge k+3 (60 ns later); the next SCK
# falling is launched at edge k+4. Hence setup multicycle 3 and hold multicycle 3 (hold edge
# = k-1, i.e. the next change, launched at k+4, may not reach the capture at k+3).
#   max = SCK pin time (<= 20 ns after the clock edge, enforced by the SCK output constraint
#         below) + board 1 ns + tdDO + board 1 ns. tdDO is 12.5 ns max in the LTC2308 data
#         sheet (rev C), specified only at OVDD = 5 V. The DE10-Nano runs the ADC interface at
#         3.3 V (user manual Table 3-12; OVDD is not stated, taken as 3.3 V); the output driver
#         is slower there, so 25 ns (2 x the 5 V figure) is assumed. max = 20 + 1 + 25 + 1 = 47.
#   min = SCK pin time >= 0 + thDO 4 ns (data sheet min, CL = 25 pF) + board 0 = 4.
# Timing then checks 47 ns + pin-to-register delay + setup within the 60 ns window.
set_input_delay -clock FPGA_CLK1_50 -max 47.0 [get_ports ADC_SDO]
set_input_delay -clock FPGA_CLK1_50 -min 4.0 [get_ports ADC_SDO]



#**************************************************************
# Set Output Delay
#**************************************************************
# LTC2308 ADC outputs. The ADC has no relation to FPGA_CLK1_50; output delay 0 / 0 makes the
# analysis bound each pin's time after the clock edge (clock insertion + output register +
# buffer) to <= 20 ns (setup) and >= 0 (hold). That bound is the SCK pin time used for ADC_SDO
# above. At the ADC: SDI changes with SCK falling, 40 ns before SCK rises and 40 ns before the
# next change (tSUDI 0 ns, tHD 2.5 ns); CONVST is high 40 ns (tWHCONV 20 ns) and changes >= 340 ns
# from any SCK edge. Both are launched by registers of the same clock as SCK, so their skew to
# SCK is below the 20 ns bound and every ADC requirement keeps >= 17.5 ns margin.
set_output_delay -clock FPGA_CLK1_50 -max 0.0 [get_ports {ADC_CONVST ADC_SCK ADC_SDI}]
set_output_delay -clock FPGA_CLK1_50 -min 0.0 [get_ports {ADC_CONVST ADC_SCK ADC_SDI}]



#**************************************************************
# Set Clock Groups
#**************************************************************



#**************************************************************
# Set False Path
#**************************************************************



#**************************************************************
# Set Multicycle Path
#**************************************************************
# ADC_SDO: captured 3 clocks after the SCK falling edge that changes it (see Set Input Delay)
set_multicycle_path -setup -end -from [get_ports ADC_SDO] 3
set_multicycle_path -hold -end -from [get_ports ADC_SDO] 3



#**************************************************************
# Set Maximum Delay
#**************************************************************



#**************************************************************
# Set Minimum Delay
#**************************************************************



#**************************************************************
# Set Input Transition
#**************************************************************



#**************************************************************
# Set Load
#**************************************************************




# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2026 MeLLo and contributors
#
# Timing constraints of the display variant (build.sh with VARIANT=display), read after
# DE10_Nano_SoC_FB_DB25.sdc and DE10_Nano_SoC_FB_DB25_hps_clocks.sdc. Not yet run through the
# Timing Analyzer: check the reports of the first display build (see README.md, display variant).
#
# Clocks: derive_pll_clocks (project sdc) creates the two pll_lcd outputs, general[0] = outclk0
# 130 MHz (scan-out read master, f2h_sdram0 port) and general[1] = outclk1 65 MHz (pixels,
# HDMI_TX_CLK). The scan-out registers run on FPGA_CLK1_50. All three come from FPGA_CLK1_50, so
# the Timing Analyzer treats them as related; the scan-out block treats them as unrelated and
# crosses between them only through
#   - two-flop synchronisers, first flop *|sync_meta[*] (single bits, FIFO Gray pointers, the
#     two-bit frame-id Gray count),
#   - held values: *|snap_hold[*] -> *|snap_out[*] (scanout_snap; the value is stable for at
#     least two destination clocks before it is taken).
# Instead of the related-clock analysis (whose closest edge pairs, e.g. 50 -> 130 MHz, are much
# shorter than any clock period), every crossing path into a synchroniser and every held-value
# path is bounded to 5 ns: less than the shortest period (7.69 ns), so a Gray pointer has settled before
# the next value can follow and a held value well before it is taken. No hold requirement
# applies to these paths (negative minimum). set_clock_groups -asynchronous is not used: it would
# override the bounds.

set so {*u_scanout|*}

# Sources of the synchroniser inputs, all in another clock domain than their synchroniser:
# scanout_snap request/acknowledge toggles (req, ack), FIFO Gray pointers (wgray, rgray), the
# enable bit (ctrl_enable), the generator state (run_i, id_gray). The -from list keeps the
# same-clock synchronous reset path (scanout_reset rst_q -> sync_meta) under the normal setup and
# hold analysis.
set cdc_src [get_keepers [list "${so}req" "${so}ack" "${so}wgray*" "${so}rgray*" \
                               "${so}ctrl_enable" "${so}run_i" "${so}id_gray*"]]

set_max_delay -from $cdc_src -to [get_keepers "${so}sync_meta*"] 5.0
set_min_delay -from $cdc_src -to [get_keepers "${so}sync_meta*"] -5.0
set_max_delay -from [get_keepers "${so}snap_hold*"] -to [get_keepers "${so}snap_out*"] 5.0
set_min_delay -from [get_keepers "${so}snap_hold*"] -to [get_keepers "${so}snap_out*"] -5.0

# Reset: reset_n (HPS-to-FPGA reset) clears the per-domain reset flops asynchronously; their
# release is synchronous (scanout_reset). The asynchronous clear is not a timed path.
set_false_path -to [get_pins -compatibility_mode "${so}rst_meta|clrn"]
set_false_path -to [get_pins -compatibility_mode "${so}rst_q|clrn"]

# HDMI outputs (HDMI_TX_D, HDMI_TX_DE, HDMI_TX_HS, HDMI_TX_VS) are registers on the 65 MHz pixel
# clock; HDMI_TX_CLK is the same PLL output, driven to its pin by the top level. The generated
# qsf of the display variant sets FAST_OUTPUT_REGISTER ON for them, so all 27 outputs leave from
# I/O-cell registers with nearly equal clock-to-pin delays.
# The ADV7513 samples its video inputs with its input clock; the setup and hold times to use for
# set_output_delay must come from the ADV7513 data sheet (video input timing table), which was
# not available when this file was written. Until then the outputs are not constrained against
# HDMI_TX_CLK (as in the original design). To add, with tSU / tH from the data sheet and the
# board skew between clock and data traces (same board, assumed below 0.5 ns):
#   create_generated_clock -name hdmi_tx_clk -source [get_pins -compatibility_mode \
#       {*pll_lcd*general[1]*|divclk}] [get_ports HDMI_TX_CLK]
#   set_output_delay -clock hdmi_tx_clk -max <tSU + skew> [get_ports {HDMI_TX_D[*] HDMI_TX_DE HDMI_TX_HS HDMI_TX_VS}]
#   set_output_delay -clock hdmi_tx_clk -min <-(tH + skew)> [get_ports {HDMI_TX_D[*] HDMI_TX_DE HDMI_TX_HS HDMI_TX_VS}]
# (the create_clock on HDMI_TX_CLK in the project sdc then has to go). If the window does not fit
# 15.38 ns with the data launched on the rising edge, the transmitter's input clock delay (an
# ADV7513 register, set by the user-space setup) or an inverted HDMI_TX_CLK moves it.

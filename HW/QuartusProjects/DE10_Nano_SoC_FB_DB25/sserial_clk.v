// SPDX-License-Identifier: GPL-2.0-or-later
//
// Copyright (C) 2026 MeLLo and contributors
//
// sserial_clk: the 100 MHz clock of the HostMot2 smart-serial processors (clkmed), made by an FPGA
// PLL from the board clock that also clocks the HostMot2 bus side (clklow).
//
// The bus side writes registers that the smart-serial block (HW/hm2/sserialwa.vhd) uses on clkmed
// without synchronisers; one of them is the address of its firmware ROM, a writable block RAM. Because both
// clocks come from the same input, the Timing Analyzer knows their phase and checks all of
// these paths for setup, hold, recovery and removal.
//
// Start: the block has no reset input, so the clock is held off instead. The global clock buffer passes it only
// after the PLL has reported lock for LOCK_CYCLES bus clocks in a row; the buffer's enable register is set to
// the falling edge, so the first pulse is a full one (the timing report models it on the rising edge, see the hps_clocks sdc). If the lock is lost later, the clock stops and stays
// off until the FPGA is loaded again: the phase of the PLL is then no longer certain, and a wrong clock could
// damage the firmware ROM. The host sees that as a smart-serial command that is never cleared.
//
// In a layout without smart serial clk100 has no load and Quartus removes this block.

module sserial_clk #(
	parameter LOCK_CYCLES = 1024    // clk50 cycles of uninterrupted lock before the clock starts (20.5 us)
) (
	input  wire clk50,      // board clock, 50 MHz: PLL reference and HostMot2 clklow
	output wire clk100      // 100 MHz, related to clk50; low until the PLL is locked
);

	wire pll_clk;
	wire pll_locked;

	reg [1:0]  lock_sync  = 2'b00;  // the lock output has no clock: two flip-flops
	reg [15:0] lock_count = 16'd0;
	reg        run        = 1'b0;   // clock enabled
	reg        lost       = 1'b0;   // lock lost while running: stay off

	always @(posedge clk50) begin
		lock_sync <= {lock_sync[0], pll_locked};
		if (run) begin
			if (!lock_sync[1]) begin
				run  <= 1'b0;
				lost <= 1'b1;
			end
		end else if (!lock_sync[1]) begin
			lock_count <= 16'd0;
		end else if (lock_count != LOCK_CYCLES - 1) begin
			lock_count <= lock_count + 16'd1;
		end else if (!lost) begin
			run <= 1'b1;
		end
	end

	// "normal": the PLL compensates the delay of the global clock network. The phase shift is one step of the PLL
	// (1/8 of the 300 MHz VCO period). In the timing model clkmed can arrive up to 2.3 ns before clklow but only 0.6 ns after
	// it, so the asynchronous clears from clkmed needed long routes for their removal time; the shift centres it.
	// The hps_clocks sdc has the matching multicycle constraint.
	altera_pll #(
		.fractional_vco_multiplier ("false"),
		.reference_clock_frequency ("50.0 MHz"),
		.operation_mode            ("normal"),
		.number_of_clocks          (1),
		.output_clock_frequency0   ("100.000000 MHz"),
		.phase_shift0              ("417 ps"),
		.duty_cycle0               (50),
		.pll_type                  ("General"),
		.pll_subtype               ("General")
	) pll (
		.rst      (1'b0),
		.refclk   (clk50),
		.fbclk    (1'b0),
		.fboutclk (),
		.outclk   (pll_clk),
		.locked   (pll_locked)
	);

	cyclonev_clkena #(
		.clock_type            ("Global Clock"),
		.ena_register_mode     ("falling edge"),
		.ena_register_power_up ("low"),
		.disable_mode          ("low")
	) gate (
		.inclk  (pll_clk),
		.ena    (run),
		.enaout (),
		.outclk (clk100)
	);

endmodule

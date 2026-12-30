// SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
//
// Copyright (C) 2026 MeLLo and contributors
//
// Disjunctive dual licence: you may use this file under either the GNU General Public License,
// version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
// License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
//
// hm2_bus_bridge: Avalon-MM slave (Platform Designer) to the HostMot2 register bus.
//
// Bus timing is set by the component description (hm2_bus_bridge_hw.tcl): the address is valid 2
// clocks before avs_read or avs_write, a read lasts 3 clocks, a write 1 clock, and the address stays
// valid 2 clocks after a write. avs_readdata must be valid in the last clock of a read.
//
//   read:  address, chip select and read strobe go straight through. hm2_datain is registered in
//          every clock of the read, so the master gets the value of the second read clock.
//   write: strobe and data are registered together: hm2_write is 1 clock wide, one clock after
//          avs_write, while the address is still held. The data stays until the next write.
//   irq:   hm2_int_in (active low) sets ins_irq; any read clears it. While hm2_int_in stays low
//          the interrupt stays set.

module hm2_bus_bridge #(
    parameter ADDR_WIDTH = 14                    // word address
) (
    input  wire                  clk,
    input  wire                  reset_n,

    // Avalon-MM slave
    input  wire [ADDR_WIDTH-1:0] avs_address,
    input  wire                  avs_chipselect,
    input  wire                  avs_read,
    input  wire                  avs_write,
    input  wire [31:0]           avs_writedata,
    output reg  [31:0]           avs_readdata,

    // interrupt sender, active high level
    output reg                   ins_irq,

    // HostMot2 bus
    output wire [ADDR_WIDTH-1:0] hm2_address,
    output wire                  hm2_chipsel,
    output wire                  hm2_read,
    output reg                   hm2_write,
    output reg  [31:0]           hm2_dataout,    // to HostMot2
    input  wire [31:0]           hm2_datain,     // from HostMot2
    input  wire                  hm2_int_in
);

    assign hm2_address = avs_address;
    assign hm2_chipsel = avs_chipselect;
    assign hm2_read    = avs_read;

    always @(posedge clk) begin
        if (avs_read)
            avs_readdata <= hm2_datain;
        if (avs_write)
            hm2_dataout <= avs_writedata;
    end

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            hm2_write <= 1'b0;
            ins_irq   <= 1'b0;
        end else begin
            hm2_write <= avs_write;
            if (!hm2_int_in)
                ins_irq <= 1'b1;
            else if (avs_read)
                ins_irq <= 1'b0;
        end
    end

endmodule

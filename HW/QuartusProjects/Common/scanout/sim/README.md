<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) 2026 MeLLo and contributors -->
# Video scan-out block: design note and testbench

`../scanout.vhd` (with `scanout_pkg.vhd`, `scanout_fifo.vhd`, `scanout_reader.vhd`,
`scanout_video.vhd`) reads a frame buffer from HPS SDRAM and sends it to the HDMI transmitter of
the DE10-Nano (ADV7513) as 24-bit RGB with DE, HS and VS. It is our own code. It is used only by
the display variant of `DE10_Nano_SoC_FB_DB25` (`VARIANT=display ./build.sh`, see that project's
README), never by the standard bitfiles.

## Interface

| Port group | Clock | Description |
|---|---|---|
| `csr_*` | `csr_clk` (50 MHz in the project) | Avalon-MM slave, 32 bit, byte address 4..0, read latency by `readdatavalid` (1 clock), `waitrequest` always 0, `byteenable` honoured on writes |
| `axi_*` | `mem_clk` (130 MHz, pll_lcd outclk0) | AXI3 master for the HPS FPGA-to-SDRAM port 0 as configured in `soc_system_core.qsys`: AXI-3, 128-bit data, 32-bit address, 8-bit IDs, 4-bit ARLEN. Read channels only; write channels tied off (AWVALID = WVALID = 0, BREADY = 1) |
| `vid_*` | `pix_clk` (65 MHz, pll_lcd outclk1, also HDMI_TX_CLK) | `vid_r/g/b` 8 bits each, `vid_de`, `vid_hs`, `vid_vs`, all registered; RGB 0 outside DE |
| `reset_n` | asynchronous | active low (the HPS-to-FPGA reset); synchronised into each domain |

Reads are INCR bursts of `BURST_LEN` beats of 16 bytes (ARSIZE 4; ARLEN = BURST_LEN - 1; ARID =
`AXI_ID`; ARLOCK normal; ARCACHE/ARPROT 0). `BURST_LEN` is 1, 2, 4, 8 or 16; the frame buffer
base is 4 KiB aligned, so no burst crosses a 4 KiB boundary. Request pattern: a burst is issued
only when the FIFO has room for it on top of its contents and all outstanding beats, and fewer
than `MAX_OUTSTANDING` bursts are outstanding, so RREADY is always 1. In steady state that is one
burst each time the pixel side has used `BURST_LEN` words (at 32 bpp and burst 16: one 256-byte
read every 64 pixels, about 1 us), pausing in horizontal blanking; at each frame start the FIFO
is filled in back-to-back bursts during vertical blanking (512 words = 8 KiB with the default
FIFO).

Generics: `BPP` 32 (XRGB8888: R bits 23..16, G 15..8, B 7..0 of each little-endian 32-bit word)
or 16 (RGB565, widened to 8 bits per colour by repeating the top bits); `BURST_LEN`;
`MAX_OUTSTANDING` (default 4); `FIFO_ADDR_BITS` (default 9: 512 words of 131 bits = two lines at
32 bpp, four at 16 bpp); the mode `H_ACTIVE/H_FP/H_SYNC/H_BP`, `V_ACTIVE/V_FP/V_SYNC/V_BP`,
`HS_POL/VS_POL`. Defaults: VESA DMT 1024x768 at 60 Hz, 65.000 MHz pixel clock, H 1024 + 24 + 136 +
160 = 1344, V 768 + 3 + 6 + 29 = 806, both syncs negative (60.004 Hz with 65 MHz).

Video timing details: h = 0 is the first active pixel. HS is active for h in [H_ACTIVE + H_FP,
H_ACTIVE + H_FP + H_SYNC). VS changes together with an HS leading edge: V_FP HS leading edges
after the last active line, then VS for V_SYNC lines, then V_BP lines to the first active line.

Clock-domain crossings: two-flop synchronisers (enable, running, the two-bit frame id in Gray
code, the FIFO pointers in Gray code) and held values with request/acknowledge toggles (frame
buffer base into the memory domain, status into the register domain). The three clocks may be
unrelated; in the project they all come from the 50 MHz board clock. Constraints:
`HW/QuartusProjects/DE10_Nano_SoC_FB_DB25/display/display.sdc`.

## Registers

Byte offsets in the window of the display variant: lightweight HPS-to-FPGA bridge offset 0x31000,
physical address 0xFF231000 (the address the original Machinekit frame reader used).

| Offset | Name | Access | Meaning |
|---|---|---|---|
| 0x00 | ID | RO | 0x53434E31 ("SCN1") |
| 0x04 | CONFIG | RO | 7..0 BPP, 15..8 BURST_LEN, 23..16 MAX_OUTSTANDING, 31..24 FIFO_ADDR_BITS |
| 0x08 | MODE | RO | 15..0 H_ACTIVE, 31..16 V_ACTIVE |
| 0x0C | CTRL | RW | bit 0 ENABLE, 0 after reset |
| 0x10 | FB_BASE | RW | frame buffer byte address on the FPGA-to-SDRAM port (expected to equal the physical address, see below); bits 11..0 read as 0. Taken at the next frame start |
| 0x14 | STATUS | RO | bit 0 RUNNING; 31..16 read responses with an error (RRESP not OKAY), saturating at 0xFFFF |
| 0x18 | UNDERRUNS | RO | pixels shown again because no data was there, wraps at 2^32 |
| 0x1C | FRAMES | RO | frames completed (active area done), wraps at 2^32 |

Status registers are copies from their clock domains, at most a few microseconds old.

Behaviour:
- After reset ENABLE is 0: no bus traffic, DE 0, HS and VS inactive, RGB 0.
- ENABLE 0 -> 1: the generator starts at the first line of vertical blanking (a frame start);
  the first frame is fetched from FB_BASE during that blanking and shown after it.
- Frame start (start of vertical blanking): FB_BASE is taken here, so a new base never mixes
  two buffers within a frame (page flipping: write FB_BASE any time during a frame, the next
  frame shows the new buffer; FRAMES tells when).
- ENABLE 1 -> 0: the frame in progress is completed (its active area), then the generator
  stops; no new reads are issued (reads already issued complete, their data is dropped).
- Underrun (no data for an active pixel): the last pixel is shown again and UNDERRUNS counts
  it; the rest of that frame runs late by the missing pixels; the next frame starts aligned.
  An underrun means the SDRAM port did not deliver about 1/60 of a second's share in time; at
  32 bpp the block needs 188.7 MB/s (94.4 MB/s at 16 bpp).

## What Linux will need (not part of this work)

- A `reserved-memory` region for the frame buffer, 4 KiB aligned, below 1 GiB, not used by the
  kernel: 1024 x 768 x 4 = 3 MiB (3145728 bytes) at 32 bpp, 1.5 MiB at 16 bpp. The address is
  written to FB_BASE. The FPGA-to-SDRAM port is expected to address SDRAM from 0, like the
  CPU's physical addresses; not yet checked on the board.
- A `simple-framebuffer` node using that region (`memory-region`), `width = <1024>`,
  `height = <768>`, `stride = <4096>` and `format = "x8r8g8b8"` (32 bpp) or `stride = <2048>`,
  `format = "r5g6b5"` (16 bpp), and the matching kernel option (`CONFIG_DRM_SIMPLEDRM` or
  `CONFIG_FB_SIMPLE`). The driver does not know the block; something must set FB_BASE and ENABLE
  (U-Boot `mw` after loading the FPGA and enabling the bridges, or a boot-time service writing
  0xFF231010 and 0xFF23100C), and the FPGA-to-SDRAM port must be out of reset (`fpgaport_rst`
  in the SDRAM controller; U-Boot's handling of it is an open point of the HDMI study).
- The ADV7513 must be set up over I2C for RGB 4:4:4 input with separate syncs (not part of this
  block). The colour order on HDMI_TX_D (23..16 red, 15..8 green, 7..0 blue) has to match that
  setup.
- Optional: a UIO or `/dev/mem` user of the register window for status (UNDERRUNS, FRAMES) in
  the real-time tests.

## Testbench

`tb_scanout.vhd` (self-checking, VHDL-2008, Questa) with an AXI3 memory model (random ARREADY
and RVALID gaps, fixed latency, content = hash of the byte address), a video checker (timing and
pixels) and a register scenario: reset state, ID/CONFIG/MODE, three exact frames, a base change in
the middle of a frame (old base for the whole frame, new base for the whole next frame), an
injected memory stall longer than the FIFO lasts (repeated pixels counted and compared with
UNDERRUNS, next frame exact), disable in the middle of a frame (frame completed, then idle and no
requests), enable again with a new base, one SLVERR response (counted in STATUS), FRAMES. The file
header lists every check.

Run (from anywhere). The RTL is taken from git at `--ref` (default HEAD), never from the working
tree; `tb_scanout.vhd` and `sim.do` are copied from the directory the script is in (the log
records `git describe --dirty` and the sha256 of every compiled file):

    HW/QuartusProjects/Common/scanout/sim/run-scanout.sh --questa-run <questa wrapper> \
        --work <new empty dir> [--ref <commit>] [--runs "vesa32 vesa16 small32 small16 small32b1"] \
        [--log <file>]

`<questa wrapper>` is called as `<wrapper> --work <dir> -- <command>` and must run the command in
`<dir>` with `vlib`, `vcom` and `vsim` available.

Runs: `vesa32` and `vesa16` use the real mode and clocks (65/130/50 MHz, the 130 MHz clock exactly
twice the pixel clock as in the project) and check the timing against the VESA numbers, 32 and
16 bpp, burst 16, FIFO 512. `small32`, `small16` and `small32b1` use a 64x16 mode with unrelated
clocks (drifting against each other), small FIFOs (32 or 16 words) and bursts of 4, 8 and 1 for
broad coverage in little time. Expected: `RESULT: PASS` for every run (exit 0). The VESA runs
simulate ten frames (about 170 ms) each and take much longer than the small ones.

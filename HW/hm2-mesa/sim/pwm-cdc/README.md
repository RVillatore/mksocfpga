<!-- SPDX-License-Identifier: GPL-2.0-or-later -->
<!-- Copyright (C) 2026 MeLLo and contributors -->
# PWM clklow -> clkhigh load testbench (patch P5)

`tb_pwm_cdc.vhd` simulates the register loads of the HostMot2 PWM entities `pwmrefh`,
`pwmpdmgenh` and `dpwmpdmgenh` from the bus clock (clklow, 50 MHz) to clkhigh with unrelated
clocks. The Mesa original (library `pwm_orig`) and the copy under test (library `pwm_new`) run
side by side on the same bus writes; the scenarios S1 to S6 and the capture monitors are described
in the file header. Not part of any Quartus project. Needs Questa (VHDL-2008).

Run (from anywhere). The PWM entities (original and copy under test) are taken from git at the
given commits, never from the working tree; the testbench (`tb_pwm_cdc.vhd`) and `sim.do` are
copied from the directory the script is in, so they are the working-tree files next to it (the
log records the `git describe --dirty` of that tree and the sha256 of both files):

    HW/hm2-mesa/sim/pwm-cdc/run-pwm-cdc.sh --questa-run <questa wrapper> --work <new empty dir> \
        --new-ref <commit> [--tree mesa|legacy] [--runs "7501:0 3001:0"] [--log <file>]

`<questa wrapper>` is called as `<wrapper> --work <dir> -- <command>` and must run the command in
`<dir>` with `vlib`, `vcom` and `vsim` available (in the DE10-Nano LinuxCNC project:
`board/de10-nano/docker/de10-questa/run`, whose work directory must lie below its `QUESTA_WORK`).
Each run is one `HCLK_PS:PHASE_PS` pair; the default set covers clkhigh 133.33 MHz with drift both
ways (7501, 7499 ps) and fixed (7500 ps), 20 MHz (slower than clklow), 333 MHz and about clklow
(19997 ps). One run at 7500 ps takes a few minutes.

Expected: `RESULT: PASS` for every run with the patched files (exit 0). With `--new-ref` at the
commit before P5 (the original, `7a9d6e9`) every default run fails, in S1, S2, S5 (i) or S6
depending on the clock ratio (the original's second-write hazard; also counted in the `REPRO`
line of every run). With `--new-ref 5dad154` (P5 before the staged-value fix) S5 (i) fails at
every ratio but 333 MHz. S4 checks the deadline rule of the version under test.

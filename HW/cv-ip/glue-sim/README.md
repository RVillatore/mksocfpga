<!-- SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause -->
<!-- Copyright (C) 2026 MeLLo and contributors -->
# Testbench of hm2_bus_bridge, hm2_srl16 / SRL16E and reset_pulse

    ./run-glue-sim.sh --questa-run PATH --work DIR [--log FILE] [--seed N] [--relaxed]

`gen_vectors.py` writes one vector file per block (inputs, expected outputs and a mask for every clock, from its own
models of the blocks); `tb_glue.vhd` applies them and compares. `run-glue-sim.sh` shows all options.

To run the same vectors on other implementations of these functions, copy `duts_new.vhd`, keep its three entities
(`dut_bridge`, `dut_srl16`, `dut_pulse`) and put the other blocks inside:

    ./run-glue-sim.sh --questa-run PATH --work DIR --relaxed --duts duts_other.vhd --src other1.v --src other2.vhd ...

`--relaxed` compares only the outputs that the system uses in that clock: read data in the last clock of a read, write data
during the write strobe, the address during an access. Without it, idle values count too. A difference is not
always a fault; these are choices of the new blocks where the use of the old ones left the behaviour open:

- bridge: an interrupt request in the same clock as a read stays pending; the interrupt output follows the
  input by one clock; write data stays on the bus until the next write.
- SRL16E: the HostMot2 sources use INIT 0000 only (output bit 2); bits 1 and 0 test another INIT.
- reset_pulse: exactly WIDTH clocks, from the clock edge that samples the request; edges during a pulse or during reset are
  ignored; a request that stays high through a reset gives no second pulse. The design uses WIDTH 32, 6 and 2.

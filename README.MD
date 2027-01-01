# HostMot2 FPGA firmware for the DE10-Nano and LinuxCNC

This is a fork of Machinekit's mksocfpga. Use the branch **`quartus-25.1`**. It builds the FPGA bitfile for a
Terasic DE10-Nano with a DB25 daughterboard, for use with the `hm2_soc_ol` driver from our LinuxCNC fork (not
public yet, see below), with Quartus Prime Lite 25.1std.

Start with the
[README of the DE10-Nano project](HW/QuartusProjects/DE10_Nano_SoC_FB_DB25/README.md): what differs from
upstream, how to build, the layouts, how to make your own layout, and what has not been tested.

## Build the default layout

The default layout, `4s6p1q_DPLL_GPIO_GPIO_GPIO`, has 4 step generators, 6 PWM generators, 1 encoder and the
DPLL. You need Quartus Prime Lite 25.1std with Cyclone V device support and Python 3, with `quartus_sh` on
`PATH` or `QUARTUS_ROOTDIR` set.

````
git clone -b quartus-25.1 https://github.com/RVillatore/mksocfpga.git
cd mksocfpga/HW/QuartusProjects/DE10_Nano_SoC_FB_DB25
./build.sh 4s6p1q_DPLL_GPIO_GPIO_GPIO
````

The bitfile (`.rbf`) and its reports are written to `output_files/`. No ready-built bitfile is offered here.

The build of commit `925c5ac` of this layout has been run on a DE10-Nano under LinuxCNC, with nothing wired to
the I/O pins. That says nothing about other layouts or about later changes to the design.

## Loading the bitfile, LinuxCNC and the board

This repository ends at the bitfile. The other parts are in two further repositories, which are not public yet:

- How to get the bitfile onto the board and how to change it, with the SD card image:
  the [board repository](https://github.com/RVillatore/de10-nano-linuxcnc) (not public yet).
- The LinuxCNC fork with the `hm2_soc_ol` driver and its example configurations:
  the [driver repository](https://github.com/RVillatore/linuxcnc-hm2-soc-ol) (not public yet).

## Other boards

Only the DE10-Nano DB25 project is maintained on this branch. The other projects in the tree come from
mksocfpga; this fork has not run a build of any of them on hardware.

## Licence

This repository mixes files from several origins and has no single licence.
Read [`LICENSE`](LICENSE) (the scheme), [`NOTICE`](NOTICE) (details, changes to Mesa files, files
without a header) and the header of the file you use.

- Files added by this fork without another header: GPL-2.0-or-later
  (`LICENSES/GPL-2.0.txt`). Other files of this fork state
  "GPL-2.0-or-later OR BSD-3-Clause" in their header; `LICENSE` names them.
- Mesa Electronics HostMot2 VHDL (`HW/hm2-mesa/upstream/`, legacy `HW/hm2/`):
  Mesa's dual licence, GPL-2.0-or-later or 3-clause BSD, your choice. Mesa files
  that have no header are assumed to be under the same dual licence; `NOTICE`
  lists them.
- Altera/Intel and Terasic files keep their own terms, which are more
  restrictive. `NOTICE` lists them.
- `HW/machinetalk-protobuf/` is MIT. `SW/MK/kernel-drivers/hm2reg_uio-module/`
  is GPL version 2 only. Machinekit files without a header have no stated
  licence.

`HW/hm2/` is the HostMot2 copy mksocfpga carried before this fork (first import
2016-01-31, refreshed 2016-03-10, then Machinekit edits). The DE10-Nano build
can also use the current Mesa sources in `HW/hm2-mesa/` (`HM2_TREE=mesa`,
see `HW/hm2-mesa/README.md`). Where each came from is in `NOTICE`, section 6.

---

## Old text from Machinekit's mksocfpga

**Everything below is the old upstream text. It describes Machinekit's flow (Quartus 15.1 Docker images,
Machinekit's repository, driver and Debian packages), not the build of this branch.** It is kept for
reference; nothing in it has been checked by this fork, and some links and services may no longer work.


### Mesanet.com firmware for the CycloneV and Zynq

hostmot2 firmware for Altera and Xilinx SoC/FPGA platforms, works with the Machinekit [hm2_soc_ol driver](http://www.machinekit.io/docs/man/man9/hm2_soc_ol/).

### Building for CycloneV platforms:

build docker images from https://github.com/machinekit/mksocfpga.git

````
docker pull cdsteinkuehler/jessie-quartus-15.1.2

git clone https://github.com/machinekit/mksocfpga.git/
cd mksocfpga
docker run -itv $(pwd):/work cdsteinkuehler/jessie-quartus-15.1.2 /work/build.quartus.sh
````

### Building a single CycloneV bit file:

build docker images from https://github.com/machinekit/mksocfpga.git

#### Launch a Docker build machine with the latest mksocfpga source code
````
docker pull cdsteinkuehler/jessie-quartus-15.1.2

git clone https://github.com/machinekit/mksocfpga.git/
cd mksocfpga
docker run -itv $(pwd):/work cdsteinkuehler/jessie-quartus-15.1.2 /bin/bash

# You should now have a command prompt for the Docker Quartus build image
````

#### Build the firmware-id protobuf bindings
````
# From the Docker Quartus build image command line, run:
cd /work/HW/firmware-tag
make TOPDIR=/work py-proto
````

#### See bitfile configs available in a project
````
# From the Docker Quartus build image command line, run:
cd /work/HW/QuartusProjects/<project>
./build.sh ?
````

#### Build the desired FPGA bit file
````
# From the Docker Quartus build image command line, run:
cd /work/HW/QuartusProjects/<project>
./build.sh <config>

# ie:
cd /work/HW/QuartusProjects/DE0_Nano_SoC_DB25
./build.sh 7I76_7I76_7I76_7I76
````

### Building for Zynq platforms:

build docker images from https://github.com/dkhughes/vivado-docker.

````
docker run -itv $(pwd):/work <maintainer>/jessie-vivado-2015.4 /work/build.vivado.sh
````

### Debian packages

repo: `http://deb.machinekit.io/debian jessie main`

CycloneV: `apt install socfpga-rbf`

Zynq: `apt install socfpga-bit`

~Quartus: build [![Quartus Build Status](https://jenkins.machinekit.io/buildStatus/icon?job=mksocfpga-quartus)](https://jenkins.machinekit.io/job/mksocfpga-quartus)~
~packaging [![Debian Packaging Status](https://jenkins.machinekit.io/buildStatus/icon?job=mksocfpga-packaging-quartus)](https://jenkins.machinekit.io/job/mksocfpga-packaging-quartus)~

~Vivado: build [![Vivado Build Status](https://jenkins.machinekit.io/buildStatus/icon?job=mksocfpga-vivado)](https://jenkins.machinekit.io/job/mksocfpga-vivado)~
~packaging: [![Build Status](https://jenkins.machinekit.io/buildStatus/icon?job=mksocfpga-packaging-vivado)](https://jenkins.machinekit.io/job/mksocfpga-packaging-vivado)~

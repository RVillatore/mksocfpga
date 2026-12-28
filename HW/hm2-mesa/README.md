# HW/hm2-mesa: current Mesa HostMot2 sources for the DE10-Nano build

A second HostMot2 tree beside the legacy `HW/hm2/`, which the DE0-Nano, Cramps and Zynq projects use and which
is also the default of the DE10-Nano build. `HW/hm2/` has a few changes of its own: the PWM load handshake and
the PIN files (NOTICE, section 6). The DE10-Nano `build.sh` selects this tree with `HM2_TREE=mesa`.

| Path | What | Who writes it |
|---|---|---|
| `import-mesa.py` | import script (Python 3, standard library) | us |
| `manifest.txt` | Mesa files to import, source URL/ETag/SHA-256, entity allow-lists | us |
| `patches/series`, `patches/*.patch` | our changes to Mesa files, applied in order | us |
| `local/` | our own sources (UNISIM stub) | us |
| `upstream/` | the manifest files from Mesa's `hostmot2.zip`, after the patches | script |
| `MESA-SOURCE` | zip URL, ETag, SHA-256, per-file SHA-256 before/after patches | script |
| `IMPORT-REPORT.md` | files, patches, checks, skipped entries, comparison with a baseline | script |
| `hm2_mesa.qip` | Quartus file list for `upstream/` and `local/`, dependency order | script |
| `hm2_mesa_socfpga.qip` | project-level qip: HW/cv-megawizard SRL16E/LPM shims + `hm2_mesa.qip` | us |
| `config/DE10_Nano_SoC_FB_DB25/` | card file (ClockHigh 133.33 MHz) and PIN files for this tree, with their qip | us |
| `sim/pwm-cdc/` | Questa testbench of the PWM clklow -> clkhigh loads (patch P5) and its runner | us |

Import or re-import (the script never downloads; fetch the zip first and record it):

    python3 -I HW/hm2-mesa/import-mesa.py --zip /path/to/hostmot2.zip --dry-run
    python3 -I HW/hm2-mesa/import-mesa.py --zip /path/to/hostmot2.zip [--baseline HW/hm2]

The zip's SHA-256 must match `@sha256` in `manifest.txt` (or `--sha256`); a new Mesa zip
means updating `@sha256`, `@last-modified` and `@etag` first. `--print-sha256` prints it.
A second run with the same inputs writes nothing. `--selftest` runs the built-in tests.

Never edit `upstream/` by hand: add a patch to `patches/` or a file to `local/` and re-run.

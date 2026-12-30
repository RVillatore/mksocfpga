#!/bin/bash

# Build hostmot2 PIN layouts for this board with Quartus Prime Lite 25.1std.
#
# Usage:
#     ./build.sh [layout [layout ...]]
#
# A layout is the name of a PIN file in ${CONFIG_DIR} of the selected HostMot2 tree, without PIN_
# and .vhd: HW/hm2/config/DE0_Nano_SoC_DB25/PIN_4s6p1q_GPIO_GPIO_GPIO.vhd -> 4s6p1q_GPIO_GPIO_GPIO.
# Without arguments every PIN file of the card is built. To make a custom layout, add a
# PIN_<name>.vhd file to that directory (see README.md) and run ./build.sh <name>.
# Every layout must contain the blocks of required-blocks.json (README.md "Required blocks"); it is
# checked by check_required_blocks.py before anything is generated.
#
# Quartus: the tools are taken from $QUARTUS_ROOTDIR/bin and $QUARTUS_ROOTDIR/sopc_builder/bin
# if QUARTUS_ROOTDIR is set, else from PATH. Python 3 is taken from python3, else from the
# quartus_py shipped with Quartus.
#
# Environment (optional):
#     HM2_TREE        HostMot2 sources: "legacy" (default) = HW/hm2 with the DE0_Nano_SoC_DB25 card
#                     and PIN files; "mesa" = current Mesa sources in HW/hm2-mesa (imported by
#                     HW/hm2-mesa/import-mesa.py) with HW/hm2-mesa/config/DE10_Nano_SoC_FB_DB25
#     FWID_BUILD_SHA  commit recorded in the firmware ID (default: git rev-parse --short HEAD)
#     BUILD_URL       build id recorded in the firmware ID (default: "local build <build time>")
#     SOURCE_DATE_EPOCH  build time in seconds since 1970 (reproducible-builds.org convention), used
#                     for the default build id and as the system ID timestamp. Default: the commit
#                     time of HEAD in a clean git checkout without FWID_BUILD_SHA; otherwise the
#                     wall clock and Platform Designer's own generation time, so the bitfile then
#                     differs from build to build.
#     VARIANT         empty (default): the standard design. "display": the display variant with
#                     the video scan-out block on the HDMI outputs (README.md, display variant),
#                     built as the separate Quartus project <board>_display generated in this
#                     directory from the standard qsf; outputs <board>_display.<layout>.*
#     DISPLAY_BPP     display variant only: 32 (XRGB8888, default) or 16 (RGB565)
#     DISPLAY_BURST   display variant only: read burst length in 16-byte beats, 1, 2, 4, 8 or 16
#                     (default 16)
#
# Output per layout, in output_files/:
#     <board>.<layout>.rbf          compressed raw binary (FPP x16/x32 compressed, U-Boot "fpga load")
#     <board>.<layout>.rbf.sha256
#     <board>.<layout>.sof
#     <board>.<layout>.idrom.txt    IDROM listing (header, modules, pins) from the compiled design
#     <board>.<layout>.idrom.hex    the 256 IDROM words, word 0 = hostmot2 offset 0x400
#     <board>.<layout>.{fit,sta}.summary, .timing.txt
#     <board>_display.<layout>.skew.txt  VARIANT=display only: the set_max_skew check of
#                                   display/display.sdc (display/check_skew.tcl); a failed check
#                                   stops the script and leaves no rbf for the layout
#     <board>.<layout>.sserial.txt  timing of the smart-serial block (check_sserial.tcl; a note in a layout
#                                   without SSerial). A failed check, or negative slack on one of the
#                                   block's two clocks, stops the script and leaves no rbf for the layout
#
# Builds run one after another in this directory (Quartus cannot run two builds in the same
# project directory). A layout that does not fit the device, fails to compile or fails a later
# step (source file check, skew check, smart-serial check, IDROM listing, conversion) stops the script with an error and leaves no rbf,
# sha256 or sof for it; its reports are kept.

set -euo pipefail

BOARDNAME=DE10_Nano_SoC_FB_DB25
QSYS=soc_system_core
PROJECT=$BOARDNAME
VARIANT=${VARIANT:-}
case $VARIANT in
    "") ;;
    display)
        PROJECT=${BOARDNAME}_display
        QSYS=soc_system_display_core
        DISPLAY_BPP=${DISPLAY_BPP:-32}
        DISPLAY_BURST=${DISPLAY_BURST:-16}
        case $DISPLAY_BPP in 32|16) ;; *)
            echo "build.sh: DISPLAY_BPP must be 32 or 16, not '$DISPLAY_BPP'" >&2; exit 1 ;; esac
        case $DISPLAY_BURST in 1|2|4|8|16) ;; *)
            echo "build.sh: DISPLAY_BURST must be 1, 2, 4, 8 or 16, not '$DISPLAY_BURST'" >&2; exit 1 ;; esac ;;
    *)
        echo "build.sh: VARIANT must be empty or display, not '$VARIANT'" >&2; exit 1 ;;
esac
OUTPUTDIR=output_files
FWID_CONFIG=DE10_Nano_SoC_FB_DB25
HM2_TREE=${HM2_TREE:-legacy}
case $HM2_TREE in
    legacy)
        CONFIG_DIR="../../hm2/config/DE0_Nano_SoC_DB25"
        # hm2_socfpga.qip is shared with other boards. It lists the source files of its SRL16E in
        # HW/cv-megawizard; this project takes hm2_socfpga.qip without them (see hm2_tree.qip below).
        SHARED_QIP=../../hm2/hm2_socfpga.qip
        TREE_QIPS=("../../cv-ip/hm2_srl16/hm2_srl16.qip" "$CONFIG_DIR/hm2_DE0_Nano_SoC_DB25.qip")
        CFG_TEMPLATE=hostmot2_cfg.vhd.in
        CARD_FILE="$CONFIG_DIR/DE0_Nano_SoC_DB25_card.vhd"
        IDROMCONST=../../hm2/config/IDROMConst.vhd ;;
    mesa)
        SHARED_QIP=
        CONFIG_DIR="../../hm2-mesa/config/DE10_Nano_SoC_FB_DB25"
        TREE_QIPS=("../../hm2-mesa/hm2_mesa_socfpga.qip" "$CONFIG_DIR/hm2_DE10_Nano_SoC_FB_DB25.qip")
        CFG_TEMPLATE=hostmot2_cfg_mesa.vhd.in
        CARD_FILE="$CONFIG_DIR/DE10_Nano_SoC_FB_DB25_card.vhd"
        IDROMCONST=../../hm2-mesa/upstream/IDROMConst.vhd ;;
    *)
        echo "build.sh: HM2_TREE must be legacy or mesa, not '$HM2_TREE'" >&2; exit 1 ;;
esac

cd "$(dirname "$(readlink -f "$0")")"

die() { echo "build.sh: $*" >&2; exit 1; }

for f in ${SHARED_QIP:+"$SHARED_QIP"} "${TREE_QIPS[@]}" "$CFG_TEMPLATE" "$IDROMCONST"; do
    [ -r "$f" ] || die "HM2_TREE=$HM2_TREE: missing $f"
done

# ---- tools
if [ -n "${QUARTUS_ROOTDIR:-}" ]; then
    PATH="$QUARTUS_ROOTDIR/bin:$QUARTUS_ROOTDIR/sopc_builder/bin:$PATH"
fi
command -v quartus_sh >/dev/null || die "quartus_sh not found (set QUARTUS_ROOTDIR or PATH)"
qbin=$(dirname "$(readlink -f "$(command -v quartus_sh)")")
QSYS_GENERATE=$(command -v qsys-generate || true)
[ -n "$QSYS_GENERATE" ] || QSYS_GENERATE="$qbin/../sopc_builder/bin/qsys-generate"
[ -x "$QSYS_GENERATE" ] || die "qsys-generate not found"
if [ "$VARIANT" = display ]; then
    QSYS_SCRIPT=$(command -v qsys-script || true)
    [ -n "$QSYS_SCRIPT" ] || QSYS_SCRIPT="$qbin/../sopc_builder/bin/qsys-script"
    [ -x "$QSYS_SCRIPT" ] || die "qsys-script not found"
fi
if command -v python3 >/dev/null; then PY=(python3)
elif command -v quartus_py >/dev/null; then PY=(quartus_py)
else die "neither python3 nor quartus_py found"; fi
quartus_sh --version | grep -q 'Version 25\.1' \
    || echo "build.sh: warning: this project was migrated with Quartus Prime 25.1std" >&2

# ---- layouts
all_layouts() {
    local f
    for f in "$CONFIG_DIR"/PIN_*.vhd; do f=${f##*/PIN_}; echo "${f%.vhd}"; done
}
if [ $# -gt 0 ]; then LAYOUTS=("$@"); else mapfile -t LAYOUTS < <(all_layouts); fi
for L in "${LAYOUTS[@]}"; do
    if [ ! -r "$CONFIG_DIR/PIN_$L.vhd" ]; then
        echo "Unknown layout $L. Try one of:" >&2
        all_layouts >&2
        exit 1
    fi
    case $L in *[!A-Za-z0-9_]*) die "layout name '$L' must be a VHDL identifier" ;; esac
done

# ---- required blocks (required-blocks.json, README "Required blocks"): every layout is checked before
# anything is generated; one that lacks a required block stops the build. No switch skips this.
pins=()
for L in "${LAYOUTS[@]}"; do pins+=("$CONFIG_DIR/PIN_$L.vhd"); done
"${PY[@]}" ./check_required_blocks.py --tree "$HM2_TREE" --variant "${VARIANT:-none}" --cfg "$CFG_TEMPLATE" \
    --card "$CARD_FILE" --idromconst "$IDROMCONST" "${pins[@]}" \
    || die "required-blocks check failed (see the ERROR lines above); nothing built"

# ---- once per board: clean, firmware ID, Platform Designer system
rm -rf db incremental_db "$QSYS" "$QSYS.sopcinfo" hps_isw_handoff .qsys_edit stamp
mkdir -p "$OUTPUTDIR"
# Quartus' own per-run reports; the per-layout copies <board>.<layout>.* are kept.
clean_reports() {
    local s
    for s in map fit sta asm flow; do
        rm -f "$OUTPUTDIR/$PROJECT.$s.rpt" "$OUTPUTDIR/$PROJECT.$s.summary"
    done
    rm -f "$OUTPUTDIR/$PROJECT.sof" "$OUTPUTDIR/$PROJECT.rbf"
}
clean_reports

sha=${FWID_BUILD_SHA:-}
if [ -z "$sha" ] && command -v git >/dev/null && git rev-parse --git-dir >/dev/null 2>&1; then
    sha=$(git rev-parse --short HEAD)
    # Modified, staged or untracked (not ignored) files under the build's sources.
    [ -z "$(git status --porcelain --untracked-files=all -- \
            . ../Common ../../hm2 ../../hm2-mesa ../../firmware-tag ../../cv-ip ../../cv-megawizard)" ] \
        || sha="$sha-dirty"
fi
# Build time (reproducible builds): SOURCE_DATE_EPOCH if set, else the commit time of HEAD in a clean
# git checkout, else none (the wall clock is used, as before). It is the time in the default build
# id and the system ID timestamp (see after qsys-generate), so two builds of one commit give an
# identical .rbf (the .sof differs only in debug metadata, see README.md).
# One line of the log names where the build time came from.
epoch=${SOURCE_DATE_EPOCH:-}
if [ -n "$epoch" ]; then
    time_source="SOURCE_DATE_EPOCH given"
elif [ -n "${FWID_BUILD_SHA:-}" ]; then
    time_source="wall clock: FWID_BUILD_SHA is set and SOURCE_DATE_EPOCH is not"
elif [ -z "$sha" ]; then
    time_source="wall clock: not a git checkout"
elif [ "${sha%-dirty}" != "$sha" ]; then
    time_source="wall clock: the checkout has modified or untracked files (git status)"
else
    epoch=$(git log -1 --format=%ct HEAD)
    time_source="commit time of HEAD $sha"
fi
if [ -n "$epoch" ]; then
    # The system ID timestamp is a 32-bit register.
    if ! [[ $epoch =~ ^[0-9]{1,10}$ ]] || [ "$epoch" -gt 2147483647 ]; then
        die "SOURCE_DATE_EPOCH '$epoch' is not a time in seconds between 0 and 2147483647"
    fi
    build_time=$(date -u -d "@$epoch" +%Y-%m-%dT%H:%M:%SZ)
    echo "Build time: $build_time ($epoch), source: $time_source"
else
    build_time=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    echo "Build time: $build_time, source: $time_source; set SOURCE_DATE_EPOCH for a reproducible build"
fi
build_id=${BUILD_URL:-"local build $build_time"}
echo "HostMot2 tree: $HM2_TREE ($CONFIG_DIR)"
echo "Firmware ID: build_sha=${sha:-unknown} comment=$build_id"
"${PY[@]}" ../../firmware-tag/genfwid3.py --sha "${sha:-unknown}" --build-id "$build_id" \
    "$FWID_CONFIG" > firmware_id.mif

# The project qsf includes hm2_tree.qip: the HostMot2 sources and card/PIN files of HM2_TREE.
{
    echo "# Generated by build.sh for HM2_TREE=$HM2_TREE - do not edit."
    for f in "${TREE_QIPS[@]}"; do echo "set_global_assignment -name QIP_FILE $f"; done
    if [ -n "$SHARED_QIP" ]; then
        echo "# From $SHARED_QIP, without the files of its own SRL16E:"
        grep -v 'cv-megawizard' "$SHARED_QIP"
    fi
} >hm2_tree.qip
! grep -qE '(megawizard|lpm-ip|/SRL16E\.vhd)' hm2_tree.qip || die "hm2_tree.qip still names the old SRL16E"

if [ "$VARIANT" = display ]; then
    # Display variant: Platform Designer system soc_system_display_core.qsys made from
    # soc_system_core.qsys by display/soc_system_display.tcl, and the Quartus project
    # $PROJECT.qpf/.qsf made from the standard qsf: the display wrapper display/soc_system.v
    # instead of soc_system.v, the scan-out block, display/display.sdc after the other sdc files,
    # fast output registers on the HDMI video pins, the build options as Verilog macros. All
    # generated files are listed in .gitignore; the standard project files are not changed.
    rm -f "$QSYS.qsys" "$PROJECT.qpf" "$PROJECT.qsf"
    "$QSYS_SCRIPT" --search-path='../../cv-ip/**/*,$' --script=display/soc_system_display.tcl
    [ -r "$QSYS.qsys" ] || die "qsys-script wrote no $QSYS.qsys"
    for pat in '^set_global_assignment -name QIP_FILE soc_system_core/synthesis/soc_system_core\.qip$' \
               '^set_global_assignment -name VERILOG_FILE soc_system\.v$'; do
        n=$(grep -c "$pat" "$BOARDNAME.qsf") || true
        [ "$n" = 1 ] || die "$BOARDNAME.qsf: expected one line matching $pat, found $n"
    done
    {
        echo "# Generated by build.sh (VARIANT=display) from $BOARDNAME.qsf - do not edit."
        sed -e "s|^set_global_assignment -name QIP_FILE soc_system_core/synthesis/soc_system_core\.qip$|set_global_assignment -name QIP_FILE $QSYS/synthesis/$QSYS.qip|" \
            -e 's|^set_global_assignment -name VERILOG_FILE soc_system\.v$|set_global_assignment -name VERILOG_FILE display/soc_system.v\nset_global_assignment -name QIP_FILE ../Common/scanout/scanout.qip|' \
            "$BOARDNAME.qsf"
        # the standard qsf may end without a newline
        [ -z "$(tail -c 1 "$BOARDNAME.qsf")" ] || echo
        echo "set_global_assignment -name SDC_FILE display/display.sdc"
        echo "set_global_assignment -name VERILOG_MACRO \"SCANOUT_BPP=$DISPLAY_BPP\""
        echo "set_global_assignment -name VERILOG_MACRO \"SCANOUT_BURST=$DISPLAY_BURST\""
        for p in "HDMI_TX_D[*]" HDMI_TX_DE HDMI_TX_HS HDMI_TX_VS; do
            echo "set_instance_assignment -name FAST_OUTPUT_REGISTER ON -to $p"
        done
    } >"$PROJECT.qsf"
    {
        echo "# Generated by build.sh (VARIANT=display) - do not edit."
        echo "QUARTUS_VERSION = \"25.1\""
        echo "PROJECT_REVISION = \"$PROJECT\""
    } >"$PROJECT.qpf"
    echo "Display variant: $PROJECT, $DISPLAY_BPP bpp, burst $DISPLAY_BURST beats"
fi

"$QSYS_GENERATE" "$QSYS.qsys" --synthesis=VERILOG --search-path='../../cv-ip/**/*,$'

# Platform Designer sets the system's generation ID to the time of generation. It is the timestamp
# register of the system ID peripheral (sysid_qsys, a constant in its Verilog) and part of the SLD_INFO
# assignment of the system qip, so every generation would give a different netlist. With a build
# time, replace it by SOURCE_DATE_EPOCH in the generated files (the .qsys stays untouched).
set_generation_id() {
    local new=$1 gen f n v=$QSYS/synthesis/submodules/${QSYS}_sysid_qsys.v q=$QSYS/synthesis/$QSYS.qip
    for f in "$QSYS.sopcinfo" "$v" "$q"; do [ -r "$f" ] || die "qsys-generate wrote no $f"; done
    gen=$(sed -n '/<parameter name="AUTO_GENERATION_ID">/,/<\/parameter>/s|.*<value>\([0-9]*\)</value>.*|\1|p' \
          "$QSYS.sopcinfo")
    [[ $gen =~ ^[0-9]+$ ]] || die "no AUTO_GENERATION_ID in $QSYS.sopcinfo"
    n=$(grep -c "^ *assign readdata = address ? $gen : -\{0,1\}[0-9]*;$" "$v") || true
    [ "$n" = 1 ] || die "$v: expected one 'assign readdata = address ? $gen : <id>;', found $n"
    n=$(grep -c "SLD_INFO \"QSYS_NAME $QSYS HAS_SOPCINFO 1 GENERATION_ID $gen\"" "$q") || true
    [ "$n" = 1 ] || die "$q: expected one SLD_INFO line with GENERATION_ID $gen, found $n"
    [ "$gen" = "$new" ] && return 0
    # Every generated text file that names the ID: the two above, plus sopcinfo, debuginfo, html, xml.
    while IFS= read -r f; do
        sed -i "s/\\b$gen\\b/$new/g" "$f"
    done < <(grep -rlw -- "$gen" "$QSYS.sopcinfo" "$QSYS")
    if ! grep -q "^ *assign readdata = address ? $new : " "$v" || ! grep -q "GENERATION_ID $new\"" "$q"; then
        die "generation ID not replaced"
    fi
    grep -rqw -- "$gen" "$QSYS.sopcinfo" "$QSYS" && die "generation ID $gen still present after replacement"
    echo "Generation ID (system ID timestamp): $gen -> $new"
}
[ -z "$epoch" ] || set_generation_id "$epoch"

# ---- per layout
# The layout being built. Set until its last step is done: when the script ends before that, for
# whatever reason, no bitfile of the layout stays behind (nor the assembler's own sof and rbf).
unfinished=
remove_unfinished() {
    [ -n "$unfinished" ] || return 0
    rm -f "${OUTPUTDIR:?}/${PROJECT:?}.${unfinished:?}".{rbf,rbf.sha256,sof} "${OUTPUTDIR:?}/${PROJECT:?}".{rbf,sof}
    echo "build.sh: layout $unfinished not finished: no rbf or sof left for it" >&2
}
trap remove_unfinished EXIT
pins_applied=0
for L in "${LAYOUTS[@]}"; do
    echo "=== Building layout $L"
    sed "s/%CONFIG%/${L}/g" <"$CFG_TEMPLATE" >hostmot2_cfg.vhd
    # The card's qip lists the stock PIN files; a custom one is added through layout.qip.
    pinfile="$CONFIG_DIR/PIN_$L.vhd"
    if grep -q "PIN_$L\.vhd" "$CONFIG_DIR"/hm2_*.qip; then
        echo "# layout $L: PIN file already listed in the card's qip" >layout.qip
    else
        echo "set_global_assignment -name VHDL_FILE $pinfile" >layout.qip
    fi
    out="$OUTPUTDIR/$PROJECT.$L"
    unfinished=$L
    rm -f "$out".*
    clean_reports
    # The IDROM init file name carries a per-layout hash: remove the previous layout's.
    rm -f db/"$PROJECT".ram0_IDROM_*.hdl.mif

    if [ $pins_applied = 0 ]; then
        # HPS SDRAM I/O assignments, as the original Makefile did: they need a mapped netlist.
        quartus_map "$PROJECT"
        for tcl in "$QSYS"/synthesis/submodules/*_pin_assignments.tcl; do
            quartus_sta -t "$tcl" "$PROJECT"
        done
        pins_applied=1
    fi

    if ! quartus_sh --flow compile "$PROJECT"; then
        if grep -qsiE "can't fit|cannot fit|does not fit|can't place|too many" "$OUTPUTDIR/$PROJECT.fit.rpt"; then
            die "layout $L does not fit the device (see $OUTPUTDIR/$PROJECT.fit.rpt)"
        fi
        die "layout $L: compile failed (see $OUTPUTDIR/*.rpt)"
    fi

    # No old file without a stated licence, however it came into the project (qsf, nested qip, ...).
    ./check_sources.sh "$OUTPUTDIR/$PROJECT.map.rpt" \
        || die "layout $L: source file check failed, see $OUTPUTDIR/$PROJECT.map.rpt"

    if [ "$VARIANT" = display ]; then
        # The set_max_skew bounds of display/display.sdc are not in the sta summary checked below.
        quartus_sta -t display/check_skew.tcl "$PROJECT" "$out.skew.txt" \
            || die "layout $L: clock-domain crossing skew check failed, see $out.skew.txt"
        cat "$out.skew.txt"
    fi
    # Passes with a note when the layout has no SSerial.
    quartus_sta -t check_sserial.tcl "$PROJECT" "$out.sserial.txt" \
        || die "layout $L: smart-serial clock crossing check failed, see $out.sserial.txt"
    grep -qx 'RESULT: smart-serial check passed' "$out.sserial.txt" 2>/dev/null \
        || die "layout $L: check_sserial.tcl wrote no result, see $out.sserial.txt"
    cat "$out.sserial.txt"

    for s in fit sta map; do cp "$OUTPUTDIR/$PROJECT.$s.summary" "$out.$s.summary"; done
    # With smart serial, negative slack on its two clocks is an error, not a warning: it can corrupt the firmware ROM.
    if ! grep -q '^no smart-serial block' "$out.sserial.txt"; then
        neg=$(awk '/^Type/ { t = $0 }
                   /^Slack *: *-/ && t ~ /(Setup|Hold|Recovery|Removal) .(FPGA_CLK1_50|ss_clk\|)/ { print t ": " $0 }' "$out.sta.summary")
        [ -z "$neg" ] || die "layout $L: negative slack on a clock of the smart-serial block, see $out.sta.summary: $neg"
    fi
    # Worst slack per clock and corner, from the Timing Analyzer report.
    sed -n '/; Multicorner Timing Analysis Summary/,/^$/p' "$OUTPUTDIR/$PROJECT.sta.rpt" > "$out.timing.txt" || true

    mifs=()
    for f in db/"$PROJECT".ram0_IDROM_*.hdl.mif; do [ -e "$f" ] && mifs+=("$f"); done
    [ ${#mifs[@]} -eq 1 ] \
        || die "layout $L: expected one IDROM init file db/$PROJECT.ram0_IDROM_*.hdl.mif, found ${#mifs[@]}"
    mif=${mifs[0]}
    "${PY[@]}" ../Common/idrom_list.py --idromconst "$IDROMCONST" --hex "$out.idrom.hex" "$mif" > "$out.idrom.txt"

    # The bitfile comes last, after every check of the layout.
    quartus_cpf -c -o bitstream_compression=on "$OUTPUTDIR/$PROJECT.sof" "$out.rbf"
    mv "$OUTPUTDIR/$PROJECT.sof" "$out.sof"
    rm -f "$OUTPUTDIR/$PROJECT.rbf"    # the assembler's own rbf (GENERATE_RBF_FILE); ours is $out.rbf
    (cd "$OUTPUTDIR" && sha256sum "$PROJECT.$L.rbf" > "$PROJECT.$L.rbf.sha256")
    unfinished=

    if grep -qE '^Slack +: +-' "$out.sta.summary"; then
        echo "build.sh: warning: layout $L: timing requirements not met, see $out.sta.summary" >&2
    fi
    echo "=== Layout $L done: $out.rbf"
done

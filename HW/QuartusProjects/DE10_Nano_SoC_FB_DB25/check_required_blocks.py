#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check PIN layouts against the required-blocks list before a build (build.sh runs it).

Every bitfile built from this project must contain the blocks of required-blocks.json (next to this file):
module rows of the PIN file's ModuleID with exactly the listed instance count ("card" = IOPorts of the card
file; every row is read, a type may appear once and no row may follow an empty row, as hostmot2 counts
instances from the last row of a type), for a block with min_registers a ClockLowTag or ClockHighTag and at
least that many registers in its row (a literal, or a constant of IDROMConst.vhd, whose value is read), and the
design settings (a regular expression that must match the hostmot2 wrapper template, comments removed). A
VHDL-2008 block comment ("/*") in any of these files is refused. The rule is the same for every layout, tree and variant; there are
no exceptions (--tree and --variant only name the build in the output).

Usage: check_required_blocks.py --tree legacy|mesa --variant V --cfg TEMPLATE --card CARD_FILE
                                --idromconst IDROMConst.vhd [--list required-blocks.json] PIN_FILE...
The layout name is the PIN file name without PIN_ and .vhd; the file's package must be PIN_<name>.
Exit status: 0 all layouts pass; 1 a layout lacks a required block or setting (the message names it and how
to add it); 2 usage, an unreadable or malformed list, card, template, IDROMConst or PIN file.
No switch skips the check.
"""

import argparse
import collections
import json
import os
import re
import sys

FORMAT = "de10-required-blocks/2"
HERE = os.path.dirname(os.path.abspath(__file__))


class Error(Exception):
    pass


def strip_comments(text):
    return re.sub(r"--[^\n]*", "", text)


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as e:
        raise Error("cannot read %s: %s" % (path, e))


def read_vhdl(path):
    """Text of a VHDL file. One with a VHDL-2008 block comment ("/*") is refused: this script removes only "--"
    comments, and text inside a block comment must not count (fail closed)."""
    text = read(path).decode("utf-8", "replace")
    if "/*" in text:
        raise Error("%s: contains \"/*\" (a VHDL-2008 block comment); use \"--\" comments in this file" % path)
    return text


BLOCK_KEYS = {"type", "instances", "min_registers", "reason", "evidence", "add"}
DESIGN_KEYS = {"id", "file", "regex", "reason", "evidence", "add"}


def in_range(n):
    return isinstance(n, int) and not isinstance(n, bool) and 1 <= n <= 255


def texts(d, keys):
    return isinstance(d, dict) and all(isinstance(d.get(k), str) and d[k].strip() for k in keys)


def load_list(path):
    try:
        d = json.loads(read(path).decode("utf-8"))
    except ValueError as e:
        raise Error("%s: not valid JSON: %s" % (path, e))
    if not isinstance(d, dict) or d.get("format") != FORMAT:
        raise Error("%s: format must be %r" % (path, FORMAT))
    extra = set(d) - {"format", "about", "blocks", "design"}
    if extra:
        raise Error("%s: unknown key(s) %s" % (path, ", ".join(sorted(extra))))
    for k in ("blocks", "design"):
        if not isinstance(d.get(k), list):
            raise Error("%s: %s must be a list" % (path, k))
    if not d["blocks"]:
        raise Error("%s: blocks is empty" % path)
    types = []
    for b in d["blocks"]:
        if not texts(b, ("type", "reason", "evidence", "add")):
            raise Error("%s: every block needs type, reason, evidence and add" % path)
        extra = set(b) - BLOCK_KEYS
        if extra:
            raise Error("%s: block %s: unknown key(s) %s" % (path, b["type"], ", ".join(sorted(extra))))
        if not (b.get("instances") == "card" or in_range(b.get("instances"))):
            raise Error("%s: block %s: instances must be 1..255 or \"card\"" % (path, b["type"]))
        if "min_registers" in b and not in_range(b["min_registers"]):
            raise Error("%s: block %s: min_registers must be 1..255" % (path, b["type"]))
        types.append(b["type"])
    if len(set(types)) != len(types):
        raise Error("%s: a block type is listed twice" % path)
    for x in d["design"]:
        if not texts(x, DESIGN_KEYS):
            raise Error("%s: every design entry needs id, file, regex, reason, evidence and add" % path)
        extra = set(x) - DESIGN_KEYS
        if extra:
            raise Error("%s: design %s: unknown key(s) %s" % (path, x["id"], ", ".join(sorted(extra))))
        if x["file"] != "cfg":
            raise Error("%s: design %s: unknown file %r" % (path, x["id"], x["file"]))
        try:
            x["_rx"] = re.compile(x["regex"])
        except re.error as e:
            raise Error("%s: design %s: bad regex: %s" % (path, x["id"], e))
    return d


# (<Type>Tag, <version: x"vv" or a constant>, <clock tag>, x"<instances>", <address>, <registers>, ...)
ROW_RE = re.compile(r"\(\s*(\w+?)Tag\s*,\s*(?:x\"[0-9A-Fa-f]{2}\"|\w+)\s*,\s*(\w+)\s*,\s*x\"([0-9A-Fa-f]{2})\"\s*,"
                    r"\s*[^,()]+,\s*(x\"[0-9A-Fa-f]{2}\"|\w+)\s*,", re.I)
Row = collections.namedtuple("Row", "type instances clock registers")    # type None: an empty (NullTag) row
CLOCK_TAGS = ("clocklowtag", "clockhightag")


def pin_modules(text, path):
    """(package name, [Row]) of a PIN file: every ModuleID row, in order."""
    t = strip_comments(text)
    m = re.search(r"\bpackage\s+PIN_(\w+)\s+is\b", t, re.I)
    if not m:
        raise Error("%s: no 'package PIN_<name> is'" % path)
    name = m.group(1)
    m = re.search(r"\bModuleID\s*:\s*ModuleIDType\s*:=\s*\(", t, re.I)
    if not m:
        raise Error("%s: no ModuleID constant" % path)
    # the aggregate: split it into its top-level "( ... )" items; every item must be a row this parser reads
    depth, start, items, i = 1, None, [], m.end()
    while i < len(t) and depth > 0:
        c = t[i]
        if c == "(":
            depth += 1
            if depth == 2:
                start = i
        elif c == ")":
            if depth == 2:
                items.append(t[start:i + 1])
            depth -= 1
        elif depth == 1 and not (c.isspace() or c == ","):
            raise Error("%s: ModuleID: unexpected %r between rows" % (path, c))
        i += 1
    if depth:
        raise Error("%s: ModuleID: unbalanced parentheses" % path)
    rows = []
    for k, item in enumerate(items):
        r = ROW_RE.match(item)
        if not r:
            raise Error("%s: ModuleID row %d not understood: %s" % (path, k, " ".join(item.split())[:80]))
        tag = r.group(1)
        rows.append(Row(None if tag.lower() == "null" else tag, int(r.group(3), 16), r.group(2), r.group(4)))
    if not [x for x in rows if x.type is not None]:
        raise Error("%s: no module rows in ModuleID" % path)
    return name, rows


def card_ioports(text, path):
    m = re.search(r"\bconstant\s+IOPorts\s*:\s*integer\s*:=\s*(\d+)\s*;", strip_comments(text), re.I)
    if not m:
        raise Error("%s: no 'constant IOPorts : integer := N;'" % path)
    return int(m.group(1))


def byte_constants(text, path):
    """{lower-case name: value} of the 8-bit constants of IDROMConst.vhd that are given as x"hh"."""
    out = {n.lower(): int(v, 16) for n, v in re.findall(
        r"\bconstant\s+(\w+)\s*:\s*std_logic_vector\s*\(\s*7\s+downto\s+0\s*\)\s*:=\s*x\"([0-9A-Fa-f]{2})\"\s*;",
        strip_comments(text), re.I)}
    if not out:
        raise Error("%s: no 8-bit constants found; not an IDROMConst.vhd?" % path)
    return out


def check_descriptor(b, row, consts):
    """Error lines for a block with min_registers: the driver cannot use a row without a clock or with fewer registers."""
    errs = []
    if row.clock.lower() not in CLOCK_TAGS:
        errs.append("required block %s: clock tag %s, must be ClockLowTag or ClockHighTag (%s)"
                    % (b["type"], row.clock, b["reason"]))
    r = row.registers
    n = int(r[2:4], 16) if '"' in r else consts.get(r.lower())
    if n is None:
        errs.append("required block %s: register count %s is not a constant of IDROMConst.vhd" % (b["type"], r))
    elif n < b["min_registers"]:
        errs.append("required block %s: %d register(s) (%s), needs at least %d (%s)"
                    % (b["type"], n, r, b["min_registers"], b["reason"]))
    return errs


def check_layout(lst, cfg_text, io_ports, consts, pin_path):
    """-> (name, [error lines])"""
    text = read_vhdl(pin_path)
    base = os.path.basename(pin_path)
    if not (base.startswith("PIN_") and base.endswith(".vhd")):
        raise Error("%s: not a PIN_<name>.vhd file" % pin_path)
    name = base[4:-4]
    pkg, all_rows = pin_modules(text, pin_path)
    errs = []
    if pkg != name:
        errs.append("%s declares package PIN_%s: the file name and the package must agree" % (base, pkg))
    # hostmot2 (NumberOfModules) scans every ModuleID row, empty rows included, and the last row of a type sets
    # its count; the IDROM readers (LinuxCNC) stop at the first empty row and take the first row of a type. A
    # layout where the two differ is refused: a row after an empty row, or a type in two rows.
    have, first, null_at = {}, {}, None
    for i, row in enumerate(all_rows):
        t, n = row.type, row.instances
        if t is None:
            null_at = i if null_at is None else null_at
            continue
        if null_at is not None:
            errs.append("ModuleID row %d (%s x%d) follows the empty row %d: hostmot2 builds it, the IDROM readers "
                        "never see it; remove the empty row" % (i, t, n, null_at))
        k = t.lower()
        if k in first:
            errs.append("module type %s in ModuleID rows %d and %d: hostmot2 builds the count of the last row "
                        "(%d), the IDROM readers use the first; keep one row" % (t, first[k], i, n))
        else:
            first[k] = i
        have[k] = row
    for b in lst["blocks"]:
        want = io_ports if b["instances"] == "card" else b["instances"]
        row = have.get(b["type"].lower())
        if row is None:
            errs.append("required block %s missing (%s); to add it: %s" % (b["type"], b["reason"], b["add"]))
            continue
        if row.instances != want:
            errs.append("required block %s: %d instance(s), must be %d (%s)"
                        % (b["type"], row.instances, want, b["reason"]))
        if "min_registers" in b:
            errs += check_descriptor(b, row, consts)
    for x in lst["design"]:
        if not x["_rx"].search(strip_comments(cfg_text)):
            errs.append("required setting %s missing in the hostmot2 wrapper template (%s); to add it: %s"
                        % (x["id"], x["reason"], x["add"]))
    return name, errs


def main(argv=None):
    p = argparse.ArgumentParser(description="check PIN layouts against required-blocks.json")
    p.add_argument("--list", default=os.path.join(HERE, "required-blocks.json"))
    p.add_argument("--tree", required=True, choices=("legacy", "mesa"))
    p.add_argument("--variant", default="none")
    p.add_argument("--cfg", required=True, help="hostmot2 wrapper template of the tree")
    p.add_argument("--card", required=True, help="card file of the tree (IOPorts)")
    p.add_argument("--idromconst", required=True, help="IDROMConst.vhd of the tree (register counts)")
    p.add_argument("pins", nargs="+")
    a = p.parse_args(argv)
    try:
        lst = load_list(a.list)
        cfg = read_vhdl(a.cfg)
        io_ports = card_ioports(read_vhdl(a.card), a.card)
        consts = byte_constants(read_vhdl(a.idromconst), a.idromconst)
        results = [check_layout(lst, cfg, io_ports, consts, f) for f in a.pins]
    except Error as e:
        print("check_required_blocks: %s" % e, file=sys.stderr)
        return 2
    bad = 0
    for name, errs in results:
        for e in errs:
            print("ERROR   layout %s: %s" % (name, e))
        print("required blocks layout %s: %s [hm2 tree %s, variant %s]" % (name, "FAIL" if errs else "PASS", a.tree,
                                                                            a.variant or "none"))
        bad += bool(errs)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

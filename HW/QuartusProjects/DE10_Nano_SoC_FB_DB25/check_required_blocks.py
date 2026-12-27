#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check PIN layouts against the required-blocks list before a build (build.sh runs it).

Every bitfile built from this project must contain the blocks of required-blocks.json (next to this file):
module rows of the PIN file's ModuleID with exactly the listed instance count ("card" = IOPorts of the card
file; every row is read, a type may appear once and no row may follow an empty row, as hostmot2 counts
instances from the last row of a type), and the design settings (a regular expression that must match the hostmot2 wrapper template, comments
removed). One listed exception may lack the blocks it waives, and only those: the tree, the layout name, the
variant, the whole module list (order and counts) and the sha256 of the PIN file must all match.

Usage: check_required_blocks.py --tree legacy|mesa --variant V --cfg TEMPLATE --card CARD_FILE
                                [--list required-blocks.json] PIN_FILE...
The layout name is the PIN file name without PIN_ and .vhd; the file's package must be PIN_<name>.
Exit status: 0 all layouts pass; 1 a layout lacks a required block or setting (the message names it and how
to add it); 2 usage, an unreadable or malformed list, card, template or PIN file.
No switch skips the check.
"""

import argparse
import hashlib
import json
import os
import re
import sys

FORMAT = "de10-required-blocks/1"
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


def load_list(path):
    try:
        d = json.loads(read(path).decode("utf-8"))
    except ValueError as e:
        raise Error("%s: not valid JSON: %s" % (path, e))
    if not isinstance(d, dict) or d.get("format") != FORMAT:
        raise Error("%s: format must be %r" % (path, FORMAT))
    for k in ("blocks", "design", "exceptions"):
        if not isinstance(d.get(k), list):
            raise Error("%s: %s must be a list" % (path, k))
    if not d["blocks"]:
        raise Error("%s: blocks is empty" % path)
    types = []
    for b in d["blocks"]:
        if not isinstance(b, dict) or not all(isinstance(b.get(k), str) and b[k] for k in ("type", "reason", "add")):
            raise Error("%s: every block needs type, reason and add" % path)
        n = b.get("instances")
        if not (n == "card" or (isinstance(n, int) and not isinstance(n, bool) and 1 <= n <= 255)):
            raise Error("%s: block %s: instances must be 1..255 or \"card\"" % (path, b["type"]))
        types.append(b["type"])
    if len(set(types)) != len(types):
        raise Error("%s: a block type is listed twice" % path)
    for x in d["design"]:
        if not isinstance(x, dict) or not all(isinstance(x.get(k), str) and x[k] for k in ("id", "file", "regex", "reason", "add")):
            raise Error("%s: every design entry needs id, file, regex, reason and add" % path)
        try:
            x["_rx"] = re.compile(x["regex"])
        except re.error as e:
            raise Error("%s: design %s: bad regex: %s" % (path, x["id"], e))
    for e in d["exceptions"]:
        if (not isinstance(e, dict) or not all(isinstance(e.get(k), str) and e[k] for k in ("tree", "layout", "reason"))
                or not re.fullmatch(r"[0-9a-f]{64}", str(e.get("pin_sha256")))
                or not isinstance(e.get("variants"), list) or not e["variants"]
                or not isinstance(e.get("waive"), list) or not e["waive"]
                or not isinstance(e.get("modules"), list) or not e["modules"]):
            raise Error("%s: every exception needs tree, layout, variants, modules, waive, pin_sha256 and reason" % path)
        if [w for w in e["waive"] if w not in types]:
            raise Error("%s: exception %s waives a block that is not required" % (path, e["layout"]))
    return d


# (<Type>Tag, <version: x"vv" or a constant>, <clock tag>, x"<instances>", ...)
ROW_RE = re.compile(r"\(\s*(\w+?)Tag\s*,\s*(x\"[0-9A-Fa-f]{2}\"|\w+)\s*,\s*(\w+)\s*,\s*x\"([0-9A-Fa-f]{2})\"\s*,", re.I)


def pin_modules(text, path):
    """(package name, [(type or None for a NullTag row, instances)]) of a PIN file: every ModuleID row, in order.
    A file with a VHDL-2008 block comment ("/*") is refused: this parser removes only "--" comments, and a row
    inside a block comment must not count (fail closed)."""
    if "/*" in text:
        raise Error("%s: contains \"/*\" (a VHDL-2008 block comment); use \"--\" comments in PIN files" % path)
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
        rows.append((None if tag.lower() == "null" else tag, int(r.group(4), 16)))
    if not [x for x in rows if x[0] is not None]:
        raise Error("%s: no module rows in ModuleID" % path)
    return name, rows


def card_ioports(text, path):
    m = re.search(r"\bconstant\s+IOPorts\s*:\s*integer\s*:=\s*(\d+)\s*;", strip_comments(text), re.I)
    if not m:
        raise Error("%s: no 'constant IOPorts : integer := N;'" % path)
    return int(m.group(1))


def check_layout(lst, tree, variant, cfg_text, io_ports, pin_path):
    """-> (name, [error lines], [note lines])"""
    raw = read(pin_path)
    base = os.path.basename(pin_path)
    if not (base.startswith("PIN_") and base.endswith(".vhd")):
        raise Error("%s: not a PIN_<name>.vhd file" % pin_path)
    name = base[4:-4]
    pkg, all_rows = pin_modules(raw.decode("utf-8", "replace"), pin_path)
    errs, notes = [], []
    if pkg != name:
        errs.append("%s declares package PIN_%s: the file name and the package must agree" % (base, pkg))
    # hostmot2 (NumberOfModules) scans every ModuleID row, empty rows included, and the last row of a type sets
    # its count; the IDROM readers (LinuxCNC) stop at the first empty row and take the first row of a type. A
    # layout where the two differ is refused: a row after an empty row, or a type in two rows.
    have, first, null_at, rows = {}, {}, None, []
    for i, (t, n) in enumerate(all_rows):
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
        have[k] = n
        rows.append((t, n))
    waived = set()
    for e in lst["exceptions"]:
        if e["tree"] == tree and e["layout"] == name and variant in e["variants"]:
            why = []
            if [(t.lower(), n) for t, n in rows] != [(t.lower(), n) for t, n in e["modules"]]:
                why.append("the module list differs from the listed one")
            sha = hashlib.sha256(raw).hexdigest()
            if sha != e["pin_sha256"]:
                why.append("the PIN file sha256 %s is not the listed %s" % (sha, e["pin_sha256"]))
            if why:
                notes.append("NOTE    layout %s: exception for %s layout %s does not apply: %s"
                             % (name, e["tree"], e["layout"], "; ".join(why)))
            else:
                waived = set(e["waive"])
                notes.append("WARNING layout %s: %s missing, waived by the exception for %s layout %s (%s)"
                             % (name, ", ".join(sorted(waived)), e["tree"], e["layout"], e["reason"]))
    for b in lst["blocks"]:
        want = io_ports if b["instances"] == "card" else b["instances"]
        n = have.get(b["type"].lower())
        if n is None:
            if b["type"] not in waived:
                errs.append("required block %s missing (%s); to add it: %s" % (b["type"], b["reason"], b["add"]))
        elif n != want:
            errs.append("required block %s: %d instance(s), must be %d (%s)" % (b["type"], n, want, b["reason"]))
    for x in lst["design"]:
        if x["file"] == "cfg" and not x["_rx"].search(strip_comments(cfg_text)):
            errs.append("required setting %s missing in the hostmot2 wrapper template (%s); to add it: %s"
                        % (x["id"], x["reason"], x["add"]))
        elif x["file"] != "cfg":
            errs.append("required setting %s: unknown file %r in the list" % (x["id"], x["file"]))
    return name, errs, notes


def main(argv=None):
    p = argparse.ArgumentParser(description="check PIN layouts against required-blocks.json")
    p.add_argument("--list", default=os.path.join(HERE, "required-blocks.json"))
    p.add_argument("--tree", required=True, choices=("legacy", "mesa"))
    p.add_argument("--variant", default="none")
    p.add_argument("--cfg", required=True, help="hostmot2 wrapper template of the tree")
    p.add_argument("--card", required=True, help="card file of the tree (IOPorts)")
    p.add_argument("pins", nargs="+")
    a = p.parse_args(argv)
    try:
        lst = load_list(a.list)
        cfg = read(a.cfg).decode("utf-8", "replace")
        io_ports = card_ioports(read(a.card).decode("utf-8", "replace"), a.card)
        results = [check_layout(lst, a.tree, a.variant or "none", cfg, io_ports, f) for f in a.pins]
    except Error as e:
        print("check_required_blocks: %s" % e, file=sys.stderr)
        return 2
    bad = 0
    for name, errs, notes in results:
        for n in notes:
            print(n)
        for e in errs:
            print("ERROR   layout %s: %s" % (name, e))
        print("required blocks layout %s: %s [hm2 tree %s, variant %s]" % (name, "FAIL" if errs else "PASS", a.tree,
                                                                            a.variant or "none"))
        bad += bool(errs)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

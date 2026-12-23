#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Import Mesa HostMot2 VHDL sources from Mesa's hostmot2.zip into HW/hm2-mesa/.

Run with ``python3 -I import-mesa.py --zip PATH [options]``.  Standard library only.

What it does (plan/g4b-plan.md section 3):

  1. Reads the zip once, checks its SHA-256 against ``--sha256`` or the manifest's
     ``@sha256`` line (it refuses to run without an expected value and prints the
     actual one instead).
  2. Refuses the whole zip if any entry is unsafe: absolute path, ``..``, backslash,
     drive letter, control characters, symlink or other special file, encrypted,
     duplicate name, or larger than the size limits.  Nested zips are never opened.
  3. Takes the files listed in ``manifest.txt`` (flat names, no directories) from the
     zip root.  Nothing in the zip is executed or interpreted beyond reading text.
  4. Applies ``patches/series`` in order, in memory.  A hunk that does not match
     stops the run and nothing is written.
  5. Adds the files in ``local/`` (our own sources, e.g. the UNISIM stub).
  6. Runs the static checks: one design unit per file, every name defined once,
     every ``entity work.X`` / ``use work.X`` / component resolved inside the set
     or listed with ``@external-entity`` / ``@unbound-entity``, no ``entity <lib>.X``
     from another library, every instantiated component declared in the same file,
     a ``use``d work package or a local stub package (order and scope not checked),
     UNISIM users covered by a local stub.
  7. Writes ``upstream/`` (the listed Mesa files, after patches), ``hm2_mesa.qip``,
     ``MESA-SOURCE`` and ``IMPORT-REPORT.md``.  Only files that change are written;
     a second run with the same inputs writes nothing.

``--dry-run`` does steps 1-6 and prints what would be copied, patched and skipped.
``--selftest`` runs the built-in tests on a synthetic fixture zip.
The script never uses the network.
"""

import argparse
import difflib
import hashlib
import io
import os
import re
import shutil
import stat
import sys
import tempfile
import warnings
import zipfile
import zlib

SCRIPT_VERSION = "1"

MAX_ENTRY_BYTES = 32 * 1024 * 1024
MAX_TOTAL_BYTES = 256 * 1024 * 1024
MAX_ENTRIES = 10000
MAX_HUNK_OFFSET = 20  # lines; larger offsets need --allow-offset

SAFE_NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.+-]*$")
SAFE_PATH_CHAR = re.compile(r"^[\x21-\x7e ]+$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")

GENERATED = ("upstream", "hm2_mesa.qip", "MESA-SOURCE", "IMPORT-REPORT.md")
CMP_BEGIN = "<!-- compare:begin -->"
CMP_END = "<!-- compare:end -->"

# Names of common Xilinx primitives, only used to word the error message.
XILINX_PRIMITIVES = {
    "srl16", "srl16e", "srlc16e", "srlc32e", "bufg", "bufgce", "bufgmux", "ibufg",
    "ibuf", "obuf", "iobuf", "obufds", "ibufds", "dcm", "dcm_sp", "dcm_clkgen",
    "pll_base", "pll_adv", "mmcm_base", "icap_spartan3a", "icap_spartan6",
    "icap_virtex5", "icape2", "dsp48a1", "dsp48e1", "oddr2", "iddr2", "oddr",
    "iddr", "bufio2", "bufpll", "startup_spartan6", "fdre", "fdce", "fdpe", "fdse",
    "lut1", "lut2", "lut3", "lut4", "lut5", "lut6", "muxf5", "muxf6", "muxf7",
    "ramb16_s9", "ramb16_s18", "ramb16_s36", "ramb16bwer", "ramb8bwer",
    "ram16x1d", "ram32x1d", "ram64x1d", "ram16x1s", "ram32x1s", "ram64x1s",
}


class ImportFailure(Exception):
    """A refusal or failed step.  code 2 = refused input, 1 = patch/check failure."""

    def __init__(self, msg, code=1):
        super().__init__(msg)
        self.code = code


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


# --------------------------------------------------------------------------- manifest

class Manifest:
    def __init__(self):
        self.files = []
        self.meta = {}
        self.external = set()
        self.unbound = set()
        self.top = None
        self.raw = b""


def read_manifest(path):
    m = Manifest()
    try:
        with open(path, "rb") as f:
            m.raw = f.read()
    except OSError as e:
        raise ImportFailure("cannot read manifest %s: %s" % (path, e), 2)
    seen = set()
    seen_ci = {}
    for no, line in enumerate(m.raw.decode("utf-8").splitlines(), 1):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("@"):
            key, _, val = line[1:].partition(" ")
            key, val = key.strip().lower(), val.strip()
            if key in ("external-entity", "unbound-entity"):
                for name in val.split():
                    (m.external if key == "external-entity" else m.unbound).add(name.lower())
            elif key == "top":
                m.top = val.lower()
            elif key in ("url", "last-modified", "etag", "sha256"):
                m.meta[key] = val
            else:
                raise ImportFailure("manifest line %d: unknown directive @%s" % (no, key), 2)
            continue
        if not SAFE_NAME.match(line) or line in (".", ".."):
            raise ImportFailure("manifest line %d: unsafe file name %r (flat names only)" % (no, line), 2)
        if line.lower().endswith(".zip"):
            raise ImportFailure("manifest line %d: %s is a nested zip; nested zips are never imported" % (no, line), 2)
        if line in seen:
            raise ImportFailure("manifest line %d: %s listed twice" % (no, line), 2)
        if line.lower() in seen_ci:
            raise ImportFailure("manifest line %d: %s differs from %s only by case" % (no, line, seen_ci[line.lower()]), 2)
        seen.add(line)
        seen_ci[line.lower()] = line
        m.files.append(line)
    if "sha256" in m.meta:
        m.meta["sha256"] = m.meta["sha256"].lower()
    return m


# --------------------------------------------------------------------------- zip

def unsafe_reason(info):
    name = info.filename
    if not name or "\x00" in name:
        return "empty name or NUL"
    if not SAFE_PATH_CHAR.match(name):
        return "control or non-ASCII character in name"
    if "\\" in name:
        return "backslash in name"
    if name.startswith("/") or re.match(r"^[A-Za-z]:", name):
        return "absolute path"
    parts = name.rstrip("/").split("/")
    if any(p in ("", ".", "..") for p in parts):
        return "'.', '..' or empty path component"
    if info.flag_bits & 0x1:
        return "encrypted entry"
    mode = (info.external_attr >> 16) & 0xFFFF
    if info.create_system == 3 and stat.S_IFMT(mode):
        if stat.S_ISLNK(mode):
            return "symlink"
        if not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
            return "special file (mode %o)" % mode
    if info.file_size > MAX_ENTRY_BYTES:
        return "entry larger than %d bytes" % MAX_ENTRY_BYTES
    return None


def open_zip(path, expected_sha):
    """Return (zip bytes sha256, size, ZipFile on an in-memory copy, entries)."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as e:
        raise ImportFailure("cannot read zip %s: %s" % (path, e), 2)
    actual = sha256_bytes(data)
    if not expected_sha:
        raise ImportFailure("no expected SHA-256 (give --sha256 or @sha256 in manifest.txt); "
                            "the zip's SHA-256 is %s" % actual, 2)
    if not HEX64.match(expected_sha):
        raise ImportFailure("expected SHA-256 %r is not 64 lowercase hex digits" % expected_sha, 2)
    if actual != expected_sha:
        raise ImportFailure("SHA-256 mismatch: expected %s, zip is %s" % (expected_sha, actual), 2)
    try:
        zf = zipfile.ZipFile(io.BytesIO(data))
    except zipfile.BadZipFile as e:
        raise ImportFailure("not a valid zip: %s" % e, 2)
    infos = zf.infolist()
    if len(infos) > MAX_ENTRIES:
        raise ImportFailure("zip has %d entries, limit %d" % (len(infos), MAX_ENTRIES), 2)
    problems = []
    names = {}
    total = 0
    for info in infos:
        why = unsafe_reason(info)
        if why:
            problems.append("%r: %s" % (info.filename, why))
            continue
        if info.filename in names:
            problems.append("%r: duplicate entry" % info.filename)
            continue
        names[info.filename] = info
        total += info.file_size
    if total > MAX_TOTAL_BYTES:
        problems.append("total uncompressed size %d exceeds %d" % (total, MAX_TOTAL_BYTES))
    if problems:
        raise ImportFailure("zip refused, %d unsafe entr%s:\n  %s" % (
            len(problems), "y" if len(problems) == 1 else "ies", "\n  ".join(problems)), 2)
    return actual, len(data), zf, names


def read_entry(zf, info):
    try:
        with zf.open(info) as f:
            data = f.read(MAX_ENTRY_BYTES + 1)
    except (zipfile.BadZipFile, zlib.error, NotImplementedError, EOFError, ValueError) as e:
        raise ImportFailure("zip refused, corrupt or unsupported entry %r: %s" % (info.filename, e), 2)
    if len(data) > MAX_ENTRY_BYTES or len(data) != info.file_size:
        raise ImportFailure("%s: size differs from its header" % info.filename, 2)
    return data


# --------------------------------------------------------------------------- patches

class Hunk:
    def __init__(self, old_start, lines):
        self.old_start = old_start
        self.lines = lines  # list of (tag, text) with tag in ' -+'


class FilePatch:
    def __init__(self, target):
        self.target = target
        self.hunks = []


HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def strip_prefix(path):
    path = path.split("\t", 1)[0].strip()
    if path.startswith(("a/", "b/")):
        path = path[2:]
    return path


def parse_patch(name, text):
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    patches = []
    cur = None
    i = 0
    while i < len(lines):
        line = lines[i].rstrip("\r")
        if line.startswith("--- ") and i + 1 < len(lines) and lines[i + 1].startswith("+++ "):
            target = strip_prefix(lines[i + 1][4:])
            if not SAFE_NAME.match(target):
                raise ImportFailure("%s: unsafe patch target %r (flat upstream names only)" % (name, target), 2)
            cur = FilePatch(target)
            patches.append(cur)
            i += 2
            continue
        m = HUNK_RE.match(line)
        if m:
            if cur is None:
                raise ImportFailure("%s: hunk before file header" % name, 2)
            old_n = int(m.group(2) if m.group(2) is not None else 1)
            new_n = int(m.group(4) if m.group(4) is not None else 1)
            body = []
            i += 1
            o = n = 0
            while i < len(lines) and (o < old_n or n < new_n):
                b = lines[i].rstrip("\r")
                if b.startswith("\\"):
                    i += 1
                    continue
                tag, txt = (b[:1] or " "), b[1:]
                if tag not in " -+":
                    raise ImportFailure("%s: bad hunk line %r" % (name, b), 2)
                if tag in " -":
                    o += 1
                if tag in " +":
                    n += 1
                body.append((tag, txt))
                i += 1
            if o != old_n or n != new_n:
                raise ImportFailure("%s: hunk line counts do not match its header" % name, 2)
            while i < len(lines) and lines[i].startswith("\\"):
                i += 1
            cur.hunks.append(Hunk(int(m.group(1)), body))
            continue
        i += 1
    if not patches or not all(p.hunks for p in patches):
        raise ImportFailure("%s: no file patches or hunks found" % name, 2)
    return patches


def split_lines(data):
    """bytes -> list of [text, eol] (latin-1, lossless)."""
    text = data.decode("latin-1")
    out = []
    for m in re.finditer(r"([^\n]*)(\n|$)", text):
        body, nl = m.group(1), m.group(2)
        if not body and not nl:
            continue
        if nl and body.endswith("\r"):
            out.append([body[:-1], "\r\n"])
        else:
            out.append([body, nl])
    return out


def join_lines(lines):
    return "".join(t + e for t, e in lines).encode("latin-1")


def apply_file_patch(pname, fp, data, allow_offset=False):
    """Return (new bytes, list of applied offsets).  Raises ImportFailure on mismatch."""
    lines = split_lines(data)
    offsets = []
    delta = 0
    floor = 0
    for hno, h in enumerate(fp.hunks, 1):
        old = [t for tag, t in h.lines if tag in " -"]
        want = max(0, h.old_start - 1 + delta) if old else h.old_start + delta
        cands = []
        for pos in range(floor, len(lines) - len(old) + 1):
            if all(lines[pos + k][0] == old[k] for k in range(len(old))):
                cands.append(pos)
        if not cands:
            raise ImportFailure("%s: hunk %d does not apply to %s (context not found)" % (pname, hno, fp.target))
        if len(cands) > 1:
            raise ImportFailure("%s: hunk %d is ambiguous in %s (context matches at lines %s)" % (
                pname, hno, fp.target, ", ".join(str(c + 1) for c in cands)))
        pos = cands[0]
        if abs(pos - want) > MAX_HUNK_OFFSET and not allow_offset:
            raise ImportFailure("%s: hunk %d applies to %s at offset %d (limit %d; use --allow-offset "
                                "after checking the place)" % (pname, hno, fp.target, pos - want, MAX_HUNK_OFFSET))
        ctx_eols = [lines[pos + k][1] for k in range(len(old)) if lines[pos + k][1]]
        if ctx_eols:
            eol = ctx_eols[0]
        else:
            crlf = sum(1 for _, e in lines if e == "\r\n")
            eol = "\r\n" if crlf * 2 > len(lines) else "\n"
        new = []
        k = 0
        for tag, t in h.lines:
            if tag == " ":
                new.append(list(lines[pos + k]))
                k += 1
            elif tag == "-":
                k += 1
            else:
                new.append([t, eol])
        # A line appended after a last line without newline needs one.
        for idx in range(len(new) - 1):
            if not new[idx][1]:
                new[idx][1] = eol
        lines[pos:pos + len(old)] = new
        offsets.append(pos - want)
        delta += len(new) - len(old)
        floor = pos + len(new)
    return join_lines(lines), offsets


def load_series(dest):
    pdir = os.path.join(dest, "patches")
    series_path = os.path.join(pdir, "series")
    if not os.path.exists(series_path):
        return [], b""
    out = []
    with open(series_path, "rb") as f:
        series_raw = f.read()
    for line in series_raw.decode("utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        if not SAFE_NAME.match(line):
            raise ImportFailure("patches/series: unsafe patch name %r" % line, 2)
        p = os.path.join(pdir, line)
        try:
            with open(p, "rb") as f:
                raw = f.read()
        except OSError as e:
            raise ImportFailure("patches/series names %s: %s" % (line, e), 2)
        out.append((line, raw, parse_patch(line, raw.decode("utf-8"))))
    return out, series_raw


# --------------------------------------------------------------------------- VHDL scan

COMMENT_RE = re.compile(r"--[^\n]*")
ENTITY_RE = re.compile(r"^\s*entity\s+(\w+)\s+is\b", re.M)
PACKAGE_RE = re.compile(r"^\s*package\s+(?!body\b)(\w+)\s+is\b", re.M)
ENT_INST_RE = re.compile(r"\bentity\s+(\w+)\s*\.\s*(\w+)")
USE_RE = re.compile(r"\buse\s+work\s*\.\s*(\w+)")
COMP_DECL_RE = re.compile(r"^\s*component\s+(\w+)", re.M)
COMP_INST_RE = re.compile(r"\b\w+\s*:\s*(?:component\s+)?(\w+)\s+(?:generic|port)\s+map\b")
LIB_RE = re.compile(r"\blibrary\s+([\w\s,]+);")
USE_LIB_RE = re.compile(r"\buse\s+(\w+)\s*\.\s*(\w+)")
VHDL_KEYWORDS = {"entity", "component", "configuration", "block", "process", "generate"}


def scan_vhdl(data):
    text = COMMENT_RE.sub("", data.decode("latin-1").replace("\r", "")).lower()
    libs = set()
    for m in LIB_RE.finditer(text):
        libs.update(x.strip() for x in m.group(1).split(",") if x.strip())
    lib_uses = {(a, b) for a, b in USE_LIB_RE.findall(text) if a not in ("work", "ieee", "std")}
    return {
        "entities": ENTITY_RE.findall(text),
        "packages": PACKAGE_RE.findall(text),
        "ent_refs": set(e for lib, e in ENT_INST_RE.findall(text) if lib == "work"),
        "lib_ent_refs": set((lib, e) for lib, e in ENT_INST_RE.findall(text) if lib != "work"),
        "pkg_refs": set(USE_RE.findall(text)),
        "comp_decls": set(COMP_DECL_RE.findall(text)),
        "comp_insts": set(n for n in COMP_INST_RE.findall(text) if n not in VHDL_KEYWORDS),
        "libs": libs - {"ieee", "std", "work"},
        "lib_uses": lib_uses,
    }


def run_checks(files, local_names, manifest):
    """files: dict relpath -> bytes (upstream/X and local/X).  Returns (errors, info dict)."""
    errors = []
    scans = {p: scan_vhdl(d) for p, d in sorted(files.items()) if p.lower().endswith(".vhd")}
    defined = {}
    for p, s in scans.items():
        units = s["entities"] + s["packages"]
        is_local = p.startswith("local/")
        if not is_local and len(units) != 1:
            errors.append("%s: %d design units (%s), expected exactly one" % (p, len(units), ", ".join(units) or "none"))
        if is_local and s["libs"]:
            continue  # library-specific stubs (e.g. UNISIM) are not in work
        for u in units:
            defined.setdefault(u, []).append(p)
    for u, ps in sorted(defined.items()):
        if len(ps) > 1:
            errors.append("design unit %s defined in several files: %s" % (u, ", ".join(ps)))
    stub_libs = {}
    stub_comps = {}
    for p, s in scans.items():
        if p.startswith("local/") and s["libs"]:
            for lib in s["libs"]:
                for pk in s["packages"]:
                    stub_libs.setdefault(lib, set()).add(pk)
                    stub_comps.setdefault((lib, pk), set()).update(s["comp_decls"])
    external_used = set()
    unbound_used = {}
    lib_users = {}
    for p, s in scans.items():
        for e in sorted(s["ent_refs"]):
            if e not in defined:
                errors.append("%s: entity work.%s not defined by any imported file" % (p, e))
        for lib, e in sorted(s["lib_ent_refs"]):
            errors.append("%s: entity %s.%s: entities from libraries other than work are not "
                          "provided (stubs hold component declarations only)" % (p, lib, e))
        for pk in sorted(s["pkg_refs"]):
            if pk not in defined:
                errors.append("%s: use work.%s: package not defined by any imported file" % (p, pk))
        # component names visible in this file at analysis time
        visible = set(s["comp_decls"])
        for pk in s["pkg_refs"]:
            if pk in defined:
                visible |= scans[defined[pk][0]]["comp_decls"]
        for lp in s["lib_uses"]:
            visible |= stub_comps.get(lp, set())
        for c in sorted(s["comp_insts"] - visible):
            errors.append("%s: component %s is instantiated but not declared (analysis error); "
                          "declare it in a local/ stub" % (p, c))
        for c in sorted(s["comp_decls"] | s["comp_insts"]):
            if c in defined:
                continue
            if c in manifest.external:
                external_used.add(c)
                continue
            if c in manifest.unbound:
                unbound_used.setdefault(c, []).append(p)
                continue
            kind = "Xilinx primitive" if c in XILINX_PRIMITIVES else "component"
            errors.append("%s: %s %s has no entity in the import and is not listed with "
                          "@external-entity or @unbound-entity" % (p, kind, c))
        if p.startswith("local/"):
            continue
        for lib in sorted(s["libs"]):
            lib_users.setdefault(lib, []).append(p)
            if lib not in stub_libs:
                errors.append("%s: library %s is not provided by a file in local/" % (p, lib))
        for lib, pk in sorted(s["lib_uses"]):
            if lib in stub_libs and pk not in stub_libs[lib]:
                errors.append("%s: use %s.%s: package not provided by the local stub" % (p, lib, pk))
    # reachability from the top entity (info only)
    unreached = []
    if manifest.top:
        if manifest.top not in defined:
            errors.append("@top %s is not defined by any imported file" % manifest.top)
        else:
            unit_file = {u: ps[0] for u, ps in defined.items()}
            seen = set()
            todo = [manifest.top]
            while todo:
                u = todo.pop()
                if u in seen or u not in unit_file:
                    continue
                seen.add(u)
                s = scans[unit_file[u]]
                todo.extend(s["ent_refs"] | s["pkg_refs"] | s["comp_decls"] | s["comp_insts"])
            reached_files = {unit_file[u] for u in seen}
            unreached = sorted(p for p in scans if p not in reached_files and p.startswith("upstream/"))
    entities = sorted(u for p, s in scans.items() for u in s["entities"])
    packages = sorted(u for p, s in scans.items() for u in s["packages"])
    info = {
        "entities": len(entities), "packages": len(packages),
        "external_used": sorted(external_used),
        "unbound_used": {k: sorted(v) for k, v in sorted(unbound_used.items())},
        "lib_users": {k: sorted(v) for k, v in lib_users.items()},
        "unreached": unreached, "scans": scans, "defined": defined,
    }
    return errors, info


def compile_order(info):
    """Deterministic dependency order: units a file uses come before it."""
    scans, defined = info["scans"], info["defined"]
    unit_file = {u: ps[0] for u, ps in defined.items()}
    deps = {}
    for p, s in scans.items():
        refs = s["ent_refs"] | s["pkg_refs"] | s["comp_decls"] | s["comp_insts"]
        deps[p] = sorted({unit_file[r] for r in refs if r in unit_file and unit_file[r] != p})
    order, state = [], {}

    def visit(p):
        if state.get(p) == 2:
            return
        if state.get(p) == 1:
            return  # cycle (component-declared mutual refs); keep first seen
        state[p] = 1
        for d in deps[p]:
            visit(d)
        state[p] = 2
        order.append(p)

    local_libs = sorted(p for p in scans if p.startswith("local/") and scans[p]["libs"])
    for p in local_libs:
        state[p] = 2
    for p in sorted(scans, key=lambda x: (not scans[x]["packages"], x.lower())):
        visit(p)
    return local_libs + [p for p in order if p not in local_libs]


# --------------------------------------------------------------------------- comparison

CONST_RE = re.compile(r"^\s*constant\s+(\w+)\s*:\s*std_logic_vector\s*\([^)]*\)\s*:=\s*x\"([0-9a-fA-F]+)\"", re.M)


def idrom_constants(data):
    text = COMMENT_RE.sub("", data.decode("latin-1").replace("\r", ""))
    return {n: v.upper() for n, v in CONST_RE.findall(text)}


def entity_interface(data, entity):
    text = COMMENT_RE.sub("", data.decode("latin-1").replace("\r", ""))
    m = re.search(r"\bentity\s+%s\s+is\b(.*?)\bend\b" % re.escape(entity), text, re.S | re.I)
    if not m:
        return None
    body = m.group(1)
    out = {}
    for sect in ("generic", "port"):
        sm = re.search(r"\b%s\s*\((.*?)\)\s*;\s*(?=\bport\b|$)" % sect, body, re.S | re.I)
        names = []
        if sm:
            for decl in sm.group(1).split(";"):
                if ":" in decl:
                    names.extend(n.strip().lower() for n in decl.split(":", 1)[0].split(",") if n.strip())
        out[sect] = names
    return out


def find_baseline_file(base_dir, name):
    direct = os.path.join(base_dir, name)
    if os.path.isfile(direct):
        return direct
    hits = []
    for root, dirs, fnames in os.walk(base_dir):
        dirs.sort()
        for f in fnames:
            if f == name:
                hits.append(os.path.join(root, f))
    hits.sort(key=lambda p: (p.count(os.sep), p))
    return hits[0] if hits else None


def text_lines(data):
    return data.decode("latin-1").replace("\r", "").split("\n")


def compare_section(base_dir, base_label, new_files):
    out = ["Compared with: %s" % base_label, ""]
    if base_dir is None:
        out.append("No baseline (first import and no --baseline given).")
        return out
    added, changed, same, rows = [], [], 0, []
    for name in sorted(new_files, key=str.lower):
        bp = find_baseline_file(base_dir, name)
        if bp is None:
            added.append(name)
            continue
        with open(bp, "rb") as f:
            old = f.read()
        if old == new_files[name]:
            same += 1
            continue
        a, b = text_lines(old), text_lines(new_files[name])
        plus = minus = 0
        for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes():
            if op != "equal":
                minus += i2 - i1
                plus += j2 - j1
        if plus == minus == 0:
            same += 1  # line-ending-only change
            continue
        changed.append(name)
        rows.append("| %s | %s | +%d | -%d |" % (name, os.path.relpath(bp, base_dir), plus, minus))
    out.append("- identical (ignoring line endings): %d" % same)
    out.append("- changed: %d" % len(changed))
    out.append("- not in baseline: %d%s" % (len(added), (": " + ", ".join(added)) if added else ""))
    if rows:
        out += ["", "| File | Baseline file | Lines added | Lines removed |", "|---|---|---|---|"] + rows
    bi = find_baseline_file(base_dir, "IDROMConst.vhd")
    if bi and "IDROMConst.vhd" in new_files:
        with open(bi, "rb") as f:
            oc = idrom_constants(f.read())
        nc = idrom_constants(new_files["IDROMConst.vhd"])
        for kind in ("Tag", "Addr"):
            o = {k: v for k, v in oc.items() if k.endswith(kind)}
            n = {k: v for k, v in nc.items() if k.endswith(kind)}
            new_k = sorted(set(n) - set(o))
            gone = sorted(set(o) - set(n))
            chg = sorted(k for k in set(o) & set(n) if o[k] != n[k])
            out += ["", "IDROMConst `*%s` constants: %d new, %d removed, %d changed value" % (kind, len(new_k), len(gone), len(chg))]
            for k in new_k:
                out.append("- new %s = x\"%s\"" % (k, n[k]))
            for k in gone:
                out.append("- removed %s (was x\"%s\")" % (k, o[k]))
            for k in chg:
                out.append("- changed %s: x\"%s\" -> x\"%s\"" % (k, o[k], n[k]))
    bh = find_baseline_file(base_dir, "hostmot2.vhd")
    if bh and "hostmot2.vhd" in new_files:
        with open(bh, "rb") as f:
            oi = entity_interface(f.read(), "HostMot2")
        ni = entity_interface(new_files["hostmot2.vhd"], "HostMot2")
        if oi and ni:
            for sect in ("generic", "port"):
                a, r = sorted(set(ni[sect]) - set(oi[sect])), sorted(set(oi[sect]) - set(ni[sect]))
                out += ["", "HostMot2 %ss: added %s; removed %s" % (sect, ", ".join(a) or "none", ", ".join(r) or "none")]
    return out


# --------------------------------------------------------------------------- outputs

def classify_skipped(name):
    low = name.lower()
    if name.endswith("/"):
        return "directories"
    if low.endswith(".zip"):
        return "nested zips (never opened)"
    if low.startswith("pin_"):
        return "PIN_*.vhd layouts"
    if "card" in low and low.endswith(".vhd"):
        return "*card*.vhd card files"
    for ext in (".ucf", ".xise", ".ise"):
        if low.endswith(ext):
            return "%s Xilinx project/constraint files" % ext
    return "other"


def build_qip(order):
    lines = ["# Generated by import-mesa.py - do not edit; re-run the script.",
             "# Mesa HostMot2 sources (upstream/) and local stubs (local/), in dependency order.",
             "# The SRL16E/LPM shims (HW/cv-megawizard) and the card/PIN/config files are added by",
             "# the project qip, not here."]
    for p in order:
        lib = ""
        if p.startswith("local/"):
            m = re.search(r"\blibrary\s+(\w+)\s*;", COMMENT_RE.sub("", p_cache[p].decode("latin-1")), re.I)
            if m and m.group(1).lower() not in ("ieee", "std", "work"):
                lib = " -library %s" % m.group(1).upper()
        lines.append("set_global_assignment -name VHDL_FILE [file join $::quartus(qip_path) %s]%s" % (p, lib))
    return ("\n".join(lines) + "\n").encode("ascii")


p_cache = {}


def read_mesa_source(path):
    meta = {}
    if not os.path.isfile(path):
        return meta
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            k, _, v = line.partition(":")
            if not line.startswith("#") and v and k.strip() not in ("file", "patch", "local"):
                meta[k.strip()] = v.strip()
    return meta


def existing_compare_section(path):
    if not os.path.isfile(path):
        return None
    with open(path, "r", encoding="utf-8") as f:
        txt = f.read()
    i, j = txt.find(CMP_BEGIN), txt.find(CMP_END)
    if i < 0 or j < i:
        return None
    return txt[i + len(CMP_BEGIN):j].strip("\n").split("\n")


def write_atomic(path, data):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=d)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def run_import(args, out=print):
    dest = os.path.abspath(args.dest)
    for g in GENERATED:
        if os.path.islink(os.path.join(dest, g)):
            raise ImportFailure("%s is a symlink; refusing to write through it" % g, 2)
    manifest = read_manifest(os.path.join(dest, "manifest.txt"))
    expected = (args.sha256 or manifest.meta.get("sha256") or "").lower()
    zip_sha, zip_size, zf, entries = open_zip(args.zip, expected)
    out("zip %s sha256 %s OK, %d entries, all safe" % (os.path.basename(args.zip), zip_sha, len(entries)))

    # 3. manifest files
    mesa = {}
    ci = {n.lower(): n for n in entries}
    missing = []
    for name in manifest.files:
        info = entries.get(name)
        if info is None:
            alt = ci.get(name.lower())
            missing.append(name + (" (zip has %s)" % alt if alt else ""))
            continue
        if name.endswith("/"):
            missing.append(name + " (is a directory)")
            continue
        mesa[name] = read_entry(zf, info)
    if missing:
        raise ImportFailure("manifest files not in the zip root:\n  " + "\n  ".join(missing), 1)

    # 4. patches
    series, series_raw = load_series(dest)
    final = dict(mesa)
    patch_log = []
    patched_by = {}
    for pname, raw, fps in series:
        for fp in fps:
            if fp.target not in final:
                raise ImportFailure("%s: target %s is not in the manifest" % (pname, fp.target))
            final[fp.target], offs = apply_file_patch(pname, fp, final[fp.target], getattr(args, "allow_offset", False))
            patched_by.setdefault(fp.target, []).append(pname)
            patch_log.append((pname, sha256_bytes(raw), fp.target, len(fp.hunks), offs))
    hunks_total = sum(x[3] for x in patch_log)

    # 5. local files
    local = {}
    ldir = os.path.join(dest, "local")
    if os.path.isdir(ldir):
        for f in sorted(os.listdir(ldir)):
            fp = os.path.join(ldir, f)
            if f.startswith(".") or not os.path.isfile(fp) or os.path.islink(fp):
                continue
            if not SAFE_NAME.match(f):
                raise ImportFailure("local/%s: unsafe name" % f, 2)
            with open(fp, "rb") as fh:
                local[f] = fh.read()

    # 6. checks
    all_files = {"upstream/" + n: d for n, d in final.items()}
    all_files.update({"local/" + n: d for n, d in local.items()})
    errors, info = run_checks(all_files, set(local), manifest)

    skipped = sorted(n for n in entries if n not in mesa)
    cats = {}
    for n in skipped:
        cats.setdefault(classify_skipped(n), []).append(n)

    # input key: everything that determines the output
    key = hashlib.sha256()
    for part in (SCRIPT_VERSION.encode(), zip_sha.encode(), manifest.raw, series_raw,
                 b"".join(r for _, r, _ in series)):
        key.update(sha256_bytes(part).encode())
    for n in sorted(local):
        key.update(n.encode() + sha256_bytes(local[n]).encode())
    input_key = key.hexdigest()

    # listing (dry run and normal run)
    out("manifest: %d files to copy (%d patched, %d verbatim); %d local files; %d zip entries skipped"
        % (len(final), len(patched_by), len(final) - len(patched_by), len(local), len(skipped)))
    if args.dry_run or args.verbose:
        for n in manifest.files:
            out("  %-8s %s %s" % ("patch" if n in patched_by else "copy", sha256_bytes(mesa[n]), n))
        for n in sorted(local):
            out("  %-8s %s local/%s" % ("local", sha256_bytes(local[n]), n))
    for pname, psha, tgt, nh, offs in patch_log:
        out("patch %s -> %s: %d hunk(s) applied, offsets %s" % (pname, tgt, nh, offs))
    out("patch hunks in total: %d" % hunks_total)
    for c in sorted(cats):
        out("skipped %-40s %d" % (c, len(cats[c])))
        if args.dry_run and c == "other":
            for n in cats[c]:
                out("    %s" % n)
    out("checks: %d entities, %d packages, external entities used: %s" % (
        info["entities"], info["packages"], ", ".join(info["external_used"]) or "none"))
    for c, users in info["unbound_used"].items():
        out("unbound entity %s (no implementation; must not be elaborated) used by: %s" % (c, ", ".join(users)))
    for lib, users in sorted(info["lib_users"].items()):
        out("library %s used by: %s" % (lib, ", ".join(users)))
    out("not reachable from @top %s: %d file(s)%s" % (manifest.top, len(info["unreached"]),
        (": " + ", ".join(p[len("upstream/"):] for p in info["unreached"])) if info["unreached"] else ""))
    if errors:
        raise ImportFailure("%d check error(s):\n  %s" % (len(errors), "\n  ".join(errors)), 1)
    out("checks: PASS")
    if args.dry_run:
        order = compile_order(info)
        out("qip compile order (%d files): %s" % (len(order), " ".join(order)))
        if args.baseline:
            bdir = os.path.abspath(args.baseline)
            for line in compare_section(bdir, "`%s` (--baseline)" % os.path.relpath(bdir, dest), final):
                out("compare: " + line)
        out("dry run: nothing written")
        return 0

    # 7. outputs
    p_cache.clear()
    p_cache.update(all_files)
    qip = build_qip(compile_order(info))

    prev = read_mesa_source(os.path.join(dest, "MESA-SOURCE"))
    cmp_lines = None
    if args.baseline:
        bdir = os.path.abspath(args.baseline)
        if not os.path.isdir(bdir):
            raise ImportFailure("baseline %s is not a directory" % args.baseline, 2)
        cmp_lines = compare_section(bdir, "`%s` (--baseline)" % os.path.relpath(bdir, dest), final)
    elif prev.get("input-key") == input_key:
        cmp_lines = existing_compare_section(os.path.join(dest, "IMPORT-REPORT.md"))
    if cmp_lines is None:
        up = os.path.join(dest, "upstream")
        if os.path.isdir(up) and prev.get("zip-sha256"):
            cmp_lines = compare_section(up, "previous import (zip sha256 %s)" % prev["zip-sha256"], final)
        else:
            cmp_lines = compare_section(None, "nothing", final)

    meta = manifest.meta
    src = ["# MESA-SOURCE - generated by import-mesa.py, do not edit.",
           "script-version: %s" % SCRIPT_VERSION,
           "url: %s" % meta.get("url", "unknown"),
           "last-modified: %s" % meta.get("last-modified", "unknown"),
           "etag: %s" % meta.get("etag", "unknown"),
           "zip-sha256: %s" % zip_sha,
           "zip-size: %d" % zip_size,
           "input-key: %s" % input_key,
           "manifest-sha256: %s" % sha256_bytes(manifest.raw)]
    for pname, raw, _ in series:
        src.append("patch: %s %s" % (sha256_bytes(raw), pname))
    for n in sorted(local):
        src.append("local: %s local/%s" % (sha256_bytes(local[n]), n))
    src.append("# file: <sha256 in zip> <sha256 in upstream/> <name>")
    for n in sorted(final, key=str.lower):
        src.append("file: %s %s %s" % (sha256_bytes(mesa[n]), sha256_bytes(final[n]), n))
    mesa_source = ("\n".join(src) + "\n").encode("utf-8")

    rep = ["# Mesa HostMot2 import report", "",
           "Generated by `import-mesa.py` (version %s). Do not edit; re-run the script." % SCRIPT_VERSION, "",
           "## Source", "",
           "- URL: %s" % meta.get("url", "unknown"),
           "- Last-Modified: %s" % meta.get("last-modified", "unknown"),
           "- ETag: %s" % meta.get("etag", "unknown"),
           "- zip SHA-256: `%s` (%d bytes, %d entries)" % (zip_sha, zip_size, len(entries)),
           "- Mesa publishes no checksum; the SHA-256 is trust-on-first-use.", "",
           "## Inputs", "",
           "- `manifest.txt` SHA-256 `%s`, %d files" % (sha256_bytes(manifest.raw), len(manifest.files))]
    rep += ["- patch `%s` SHA-256 `%s`" % (pname, sha256_bytes(raw)) for pname, raw, _ in series]
    rep += ["- local `local/%s` SHA-256 `%s`" % (n, sha256_bytes(local[n])) for n in sorted(local)]
    rep += ["", "## Patches applied (%d hunks in total)" % hunks_total, ""]
    rep += ["- `%s` -> `upstream/%s`: %d hunk(s), offsets %s" % (p, t, nh, offs) for p, _, t, nh, offs in patch_log] or ["- none"]
    rep += ["", "## Files in upstream/ (%d)" % len(final), "",
            "| File | SHA-256 in zip | SHA-256 in upstream/ | Note |", "|---|---|---|---|"]
    for n in sorted(final, key=str.lower):
        note = "patched: " + ", ".join(patched_by[n]) if n in patched_by else "verbatim"
        rep.append("| %s | `%s` | `%s` | %s |" % (n, sha256_bytes(mesa[n]), sha256_bytes(final[n]), note))
    rep += ["", "## Checks", "",
            "- PASS: every file holds one design unit and every name is defined once "
            "(%d entities, %d packages incl. local)." % (info["entities"], info["packages"]),
            "- PASS: every `entity work.X`, `use work.X` and component resolves inside the import "
            "or to an `@external-entity` (%s); no `entity <lib>.X` outside work; every instantiated component "
            "has a declaration in the same file, a `use`d work package or a local stub package (declaration "
            "order and scope are not checked)." % (", ".join(info["external_used"]) or "none used")]
    for c, users in info["unbound_used"].items():
        rep.append("- NOTE: `%s` is declared but has no implementation (`@unbound-entity`); a layout that "
                   "elaborates %s fails in Quartus elaboration." % (c.upper(), ", ".join(users)))
    for lib, users in sorted(info["lib_users"].items()):
        rep.append("- PASS: library %s (used by %s) is provided by a stub in local/." % (lib.upper(), ", ".join(users)))
    rep.append("- Not reachable from top entity `%s` (kept on purpose, full set): %s" % (
        manifest.top, ", ".join(p[len("upstream/"):] for p in info["unreached"]) or "none"))
    rep += ["", "## Zip entries skipped (%d)" % len(skipped), ""]
    for c in sorted(cats):
        if c == "other":
            rep.append("- %s (%d): %s" % (c, len(cats[c]), ", ".join(cats[c])))
        else:
            rep.append("- %s: %d" % (c, len(cats[c])))
    rep += ["", "## Comparison", "", CMP_BEGIN] + cmp_lines + [CMP_END, ""]
    report = "\n".join(rep).encode("utf-8")

    # write only what changed
    changes = []
    up = os.path.join(dest, "upstream")
    cur = {}
    if os.path.isdir(up):
        for f in os.listdir(up):
            fp = os.path.join(up, f)
            if os.path.isfile(fp) and not os.path.islink(fp):
                with open(fp, "rb") as fh:
                    cur[f] = fh.read()
            else:
                changes.append("upstream/%s (not a regular file)" % f)
    stale = sorted(set(cur) - set(final))
    diff_up = sorted(n for n in final if cur.get(n) != final[n])
    others = {"hm2_mesa.qip": qip, "IMPORT-REPORT.md": report, "MESA-SOURCE": mesa_source}
    diff_other = []
    for n, d in others.items():
        p = os.path.join(dest, n)
        old = None
        if os.path.isfile(p):
            with open(p, "rb") as fh:
                old = fh.read()
        if old != d:
            diff_other.append(n)
    if not (stale or diff_up or diff_other or changes):
        out("up to date: nothing written (input key %s)" % input_key[:16])
        return 0
    if stale or changes or not os.path.isdir(up):
        tmp = tempfile.mkdtemp(prefix=".upstream-new-", dir=dest)
        try:
            for n, d in final.items():
                with open(os.path.join(tmp, n), "wb") as fh:
                    fh.write(d)
                os.chmod(os.path.join(tmp, n), 0o644)
            os.chmod(tmp, 0o755)
            old_dir = None
            if os.path.lexists(up):
                old_dir = tempfile.mkdtemp(prefix=".upstream-old-", dir=dest)
                os.rmdir(old_dir)
                os.rename(up, old_dir)
            os.rename(tmp, up)
            if old_dir:
                shutil.rmtree(old_dir)
        except BaseException:
            if os.path.isdir(tmp):
                shutil.rmtree(tmp)
            raise
    else:
        for n in diff_up:
            write_atomic(os.path.join(up, n), final[n])
    for n in ("hm2_mesa.qip", "IMPORT-REPORT.md", "MESA-SOURCE"):  # MESA-SOURCE last
        if n in diff_other:
            write_atomic(os.path.join(dest, n), others[n])
    out("written: %d upstream file(s) changed, %d stale removed, %s" % (
        len(diff_up), len(stale), ", ".join(diff_other) or "no metadata change"))
    return 0


# --------------------------------------------------------------------------- selftest

FIX_PKG = b"""library IEEE;\r\nuse IEEE.std_logic_1164.all;\r\npackage IDROMConst is\r
\tconstant LEDTag : std_logic_vector(7 downto 0) := x"80";\r
\tconstant LEDAddr : std_logic_vector(7 downto 0) := x"02";\r
\r
end package IDROMConst;\r\n"""
FIX_LEAF = b"""library IEEE;
use IEEE.std_logic_1164.all;
entity leaf is
  port (clk : in std_logic);
end leaf;
architecture a of leaf is
  component SRL16E
    generic (INIT : bit_vector := x"0000");
    port (Q : out std_logic; D, CLK, CE, A0, A1, A2, A3 : in std_logic);
  end component;
begin
  sr: SRL16E generic map (x"0000") port map (Q => open, D => '0', CLK => clk, CE => '1',
      A0 => '0', A1 => '0', A2 => '0', A3 => '0');
end a;
"""
FIX_TOP = b"""library IEEE;
use IEEE.std_logic_1164.all;
use work.IDROMConst.all;
library UNISIM;
use UNISIM.VComponents.all;
entity HostMot2 is
  generic (ClockHigh : integer);
  port (clklow : in std_logic);
end HostMot2;
architecture a of HostMot2 is
begin
  u0: entity work.leaf port map (clk => clklow);
end a;
"""
FIX_EXTRA = b"entity extra is end extra;\narchitecture a of extra is begin end a;\n"
FIX_STUB = b"library UNISIM;\nlibrary IEEE;\nuse IEEE.std_logic_1164.all;\npackage VComponents is\nend package VComponents;\n"
FIX_PATCH = b"""--- a/IDROMConst.vhd
+++ b/IDROMConst.vhd
@@ -5,3 +5,5 @@
 \tconstant LEDAddr : std_logic_vector(7 downto 0) := x"02";

+\tconstant FWIDTag : std_logic_vector(7 downto 0) := x"F8";
+
 end package IDROMConst;
"""
FIX_MANIFEST = b"""# fixture
@url https://example.invalid/hostmot2.zip
@top hostmot2
@external-entity SRL16E
IDROMConst.vhd
leaf.vhd
hostmot2.vhd
"""


def _mkzip(path, entries, encrypt=None):
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
            for e in entries:
                if isinstance(e, zipfile.ZipInfo):
                    z.writestr(e, b"x")
                else:
                    z.writestr(e[0], e[1])
    data = open(path, "rb").read()
    if encrypt:
        # set the encryption flag of the named entry in local and central headers
        nb = encrypt.encode()
        buf = bytearray(data)
        for sig, flag_off, name_len_off, name_off in ((b"PK\x03\x04", 6, 26, 30), (b"PK\x01\x02", 8, 28, 46)):
            i = buf.find(sig)
            while i >= 0:
                nl = int.from_bytes(buf[i + name_len_off:i + name_len_off + 2], "little")
                if bytes(buf[i + name_off:i + name_off + nl]) == nb:
                    buf[i + flag_off] |= 1
                i = buf.find(sig, i + 4)
        data = bytes(buf)
        open(path, "wb").write(data)
    return sha256_bytes(data)


def _tree_state(d):
    st = {}
    for root, dirs, files in os.walk(d):
        for f in files:
            p = os.path.join(root, f)
            s = os.stat(p)
            st[os.path.relpath(p, d)] = (open(p, "rb").read(), s.st_mtime_ns)
    return st


def selftest():
    base = tempfile.mkdtemp(prefix="import-mesa-selftest-")
    try:
        return _selftest(base)
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _selftest(base):
    results = []

    def check(name, cond, detail=""):
        results.append((name, bool(cond)))
        print("%s  %s%s" % ("PASS" if cond else "FAIL", name, (" -- " + detail) if detail and not cond else ""))

    def mkdest(tag, patch=FIX_PATCH, manifest=FIX_MANIFEST, stub=True):
        d = os.path.join(base, tag)
        os.makedirs(os.path.join(d, "patches"))
        os.makedirs(os.path.join(d, "local"))
        open(os.path.join(d, "manifest.txt"), "wb").write(manifest)
        if patch is not None:
            open(os.path.join(d, "patches", "P1-test.patch"), "wb").write(patch)
            open(os.path.join(d, "patches", "series"), "wb").write(b"# test\nP1-test.patch\n")
        if stub:
            open(os.path.join(d, "local", "unisim_stub.vhd"), "wb").write(FIX_STUB)
        return d

    def run(dest, zp, sha=None, dry=False, baseline=None, allow_offset=False):
        a = argparse.Namespace(zip=zp, dest=dest, sha256=sha, dry_run=dry, baseline=baseline, verbose=False,
                               allow_offset=allow_offset)
        msgs = []
        try:
            rc = run_import(a, out=msgs.append)
        except ImportFailure as e:
            msgs.append(str(e))
            rc = e.code
        return rc, "\n".join(msgs)

    good = [("IDROMConst.vhd", FIX_PKG), ("leaf.vhd", FIX_LEAF), ("hostmot2.vhd", FIX_TOP),
            ("extra.vhd", FIX_EXTRA), ("PIN_TEST_34.vhd", b"-- pin\n"), ("nested.zip", b"PK"), ("t/", b"")]
    zgood = os.path.join(base, "good.zip")
    sgood = _mkzip(zgood, good)

    # 1. manifest copy + patch apply + local + outputs
    d = mkdest("copy")
    rc, log = run(d, zgood, sgood)
    up = os.path.join(d, "upstream")
    check("copy: import succeeds", rc == 0, log)
    check("copy: exactly the manifest files in upstream/",
          rc == 0 and sorted(os.listdir(up)) == ["IDROMConst.vhd", "hostmot2.vhd", "leaf.vhd"], log)
    check("copy: verbatim bytes for unpatched files",
          rc == 0 and open(os.path.join(up, "leaf.vhd"), "rb").read() == FIX_LEAF
          and open(os.path.join(up, "hostmot2.vhd"), "rb").read() == FIX_TOP)
    pk = open(os.path.join(up, "IDROMConst.vhd"), "rb").read() if rc == 0 else b""
    check("patch: hunk applied, inserted lines use the file's CRLF",
          b'\tconstant FWIDTag : std_logic_vector(7 downto 0) := x"F8";\r\n\r\nend package IDROMConst;\r\n' in pk
          and b"\n" not in pk.replace(b"\r\n", b""), repr(pk))
    ms = open(os.path.join(d, "MESA-SOURCE")).read() if rc == 0 else ""
    check("outputs: MESA-SOURCE records zip sha and per-file shas",
          ("zip-sha256: " + sgood) in ms and ("file: %s %s leaf.vhd" % (sha256_bytes(FIX_LEAF), sha256_bytes(FIX_LEAF))) in ms)
    rp = open(os.path.join(d, "IMPORT-REPORT.md")).read() if rc == 0 else ""
    check("outputs: report lists patch, local file and skipped entries",
          "P1-test.patch" in rp and "local/unisim_stub.vhd" in rp and "extra.vhd" in rp
          and "nested zips (never opened): 1" in rp and "PIN_*.vhd layouts: 1" in rp, rp)
    qp = open(os.path.join(d, "hm2_mesa.qip")).read() if rc == 0 else ""
    ql = [l for l in qp.splitlines() if l.startswith("set_global")]
    check("outputs: qip has stub in UNISIM first, packages before users",
          len(ql) == 4 and "local/unisim_stub.vhd] -library UNISIM" in ql[0]
          and ql.index([l for l in ql if "IDROMConst" in l][0]) < ql.index([l for l in ql if "hostmot2" in l][0])
          and ql.index([l for l in ql if "leaf" in l][0]) < ql.index([l for l in ql if "hostmot2" in l][0]), qp)

    # 2. idempotency
    before = _tree_state(d)
    rc2, log2 = run(d, zgood, sgood)
    check("idempotent: second run writes nothing", rc2 == 0 and "up to date" in log2 and _tree_state(d) == before, log2)
    open(os.path.join(up, "stale.vhd"), "wb").write(b"x")
    open(os.path.join(up, "leaf.vhd"), "ab").write(b"-- tamper\n")
    rc3, log3 = run(d, zgood, sgood)
    after = {k: v[0] for k, v in _tree_state(d).items()}
    check("idempotent: stale file removed and tampered file restored, outputs byte-identical",
          rc3 == 0 and after == {k: v[0] for k, v in before.items()}, log3)

    # 3. dry run writes nothing
    d2 = mkdest("dry")
    st = _tree_state(d2)
    rc, log = run(d2, zgood, sgood, dry=True)
    check("dry-run: lists copy/patch and writes nothing",
          rc == 0 and "patch " in log and "copy" in log and "dry run: nothing written" in log
          and _tree_state(d2) == st and not os.path.exists(os.path.join(d2, "upstream")), log)

    # 4. sha mismatch / missing
    rc, log = run(mkdest("sha1"), zgood, "0" * 64)
    check("sha: mismatch refused (code 2)", rc == 2 and "mismatch" in log, log)
    rc, log = run(mkdest("sha2"), zgood, None)
    check("sha: no expected value -> refused and actual sha printed", rc == 2 and sgood in log, log)
    d3 = mkdest("sha3", manifest=FIX_MANIFEST + ("@sha256 %s\n" % sgood).encode())
    rc, log = run(d3, zgood, None)
    check("sha: @sha256 in manifest accepted", rc == 0, log)

    # 5. patch failure leaves the tree untouched
    d4 = mkdest("pfail")
    rc, _ = run(d4, zgood, sgood)
    st = _tree_state(d4)
    open(os.path.join(d4, "patches", "P1-test.patch"), "wb").write(FIX_PATCH.replace(b'x"02"', b'x"07"'))
    rc, log = run(d4, zgood, sgood)
    check("patch: non-matching context fails (code 1)", rc == 1 and "does not apply" in log, log)
    st2 = _tree_state(d4)
    del st2["patches/P1-test.patch"]
    st.pop("patches/P1-test.patch")
    check("patch: failed run wrote nothing", st2 == st)
    bad_target = FIX_PATCH.replace(b"a/IDROMConst.vhd", b"a/../x.vhd").replace(b"b/IDROMConst.vhd", b"b/../x.vhd")
    rc, log = run(mkdest("ptarget", patch=bad_target), zgood, sgood)
    check("patch: unsafe target path refused", rc == 2 and "unsafe patch target" in log, log)

    # 6. unsafe zip entries
    sym = zipfile.ZipInfo("link.vhd")
    sym.create_system = 3
    sym.external_attr = (stat.S_IFLNK | 0o777) << 16
    cases = [
        ("dotdot", [("../evil.vhd", b"x")], None, "'..'"),
        ("dotdot2", [("t/../../evil.vhd", b"x")], None, "'..'"),
        ("abs", [("/etc/evil.vhd", b"x")], None, "absolute"),
        ("drive", [("C:evil.vhd", b"x")], None, "absolute"),
        ("bslash", [("..\\evil.vhd", b"x")], None, "backslash"),
        ("ctrl", [("ev\x01il.vhd", b"x")], None, "control"),
        ("symlink", [sym], None, "symlink"),
        ("dup", [("leaf.vhd", b"x"), ("leaf.vhd", b"y")], None, "duplicate"),
        ("crypt", [("secret.vhd", b"x")], "secret.vhd", "encrypted"),
    ]
    for tag, extra, enc, word in cases:
        zp = os.path.join(base, tag + ".zip")
        s = _mkzip(zp, good + extra, encrypt=enc)
        dd = mkdest("u-" + tag)
        st = _tree_state(dd)
        rc, log = run(dd, zp, s)
        check("unsafe: %s entry refuses the whole zip" % tag,
              rc == 2 and word in log and _tree_state(dd) == st, log)

    global MAX_ENTRY_BYTES
    saved = MAX_ENTRY_BYTES
    MAX_ENTRY_BYTES = 1000
    try:
        zp = os.path.join(base, "big.zip")
        s = _mkzip(zp, good + [("big.vhd", b"-" * 5000)])
        rc, log = run(mkdest("u-big"), zp, s)
    finally:
        MAX_ENTRY_BYTES = saved
    check("unsafe: oversize entry refuses the whole zip", rc == 2 and "larger than" in log, log)

    # corrupt entries: CRC error, local header name mismatch, unsupported compression
    def corrupt(tag, mutate):
        zp = os.path.join(base, tag + ".zip")
        _mkzip(zp, good)
        buf = bytearray(open(zp, "rb").read())
        mutate(buf)
        open(zp, "wb").write(bytes(buf))
        dd = mkdest("c-" + tag)
        st = _tree_state(dd)
        rc, log = run(dd, zp, sha256_bytes(bytes(buf)))
        check("corrupt: %s -> clean refusal (code 2), nothing written" % tag,
              rc == 2 and "corrupt or unsupported entry" in log and _tree_state(dd) == st, log)

    def local_hdr(buf, name):
        i = buf.find(b"PK\x03\x04")
        while i >= 0:
            nl = int.from_bytes(buf[i + 26:i + 28], "little")
            if bytes(buf[i + 30:i + 30 + nl]) == name:
                return i, nl
            i = buf.find(b"PK\x03\x04", i + 4)
        raise AssertionError(name)

    def crc_bad(buf):
        i, _ = local_hdr(buf, b"leaf.vhd")
        j = buf.find(b"PK\x01\x02")
        while j >= 0:  # flip the CRC in the central directory entry of leaf.vhd
            nl = int.from_bytes(buf[j + 28:j + 30], "little")
            if bytes(buf[j + 46:j + 46 + nl]) == b"leaf.vhd":
                buf[j + 16] ^= 0xFF
            j = buf.find(b"PK\x01\x02", j + 4)

    def name_bad(buf):
        i, nl = local_hdr(buf, b"leaf.vhd")
        buf[i + 30] = ord("X")

    def method_bad(buf):
        i, _ = local_hdr(buf, b"leaf.vhd")
        j = buf.find(b"PK\x01\x02")
        while j >= 0:
            nl = int.from_bytes(buf[j + 28:j + 30], "little")
            if bytes(buf[j + 46:j + 46 + nl]) == b"leaf.vhd":
                buf[j + 10:j + 12] = (99).to_bytes(2, "little")
            j = buf.find(b"PK\x01\x02", j + 4)
        buf[i + 8:i + 10] = (99).to_bytes(2, "little")

    corrupt("crc", crc_bad)
    corrupt("header-name", name_bad)
    corrupt("compression", method_bad)

    # patch strictness: ambiguous context, large offset
    amb = FIX_PKG.replace(b"\r\nend package", b"\r\n\tconstant LEDAddr : std_logic_vector(7 downto 0) := x\"02\";\r\n\r\nend package")
    ambz = os.path.join(base, "amb.zip")
    s = _mkzip(ambz, [("IDROMConst.vhd", amb), ("leaf.vhd", FIX_LEAF), ("hostmot2.vhd", FIX_TOP)])
    amb_patch = FIX_PATCH.replace(b"@@ -5,3 +5,5 @@", b"@@ -5,2 +5,4 @@").replace(b" end package IDROMConst;\n", b"")
    rc, log = run(mkdest("pamb", patch=amb_patch), ambz, s)
    check("patch: ambiguous context refused", rc == 1 and "ambiguous" in log, log)
    far = FIX_PATCH.replace(b"@@ -5,3 +5,5 @@", b"@@ -40,3 +40,5 @@")
    rc, log = run(mkdest("pfar", patch=far), zgood, sgood)
    check("patch: offset above the limit refused", rc == 1 and "--allow-offset" in log, log)
    rc, log = run(mkdest("pfar2", patch=far), zgood, sgood, allow_offset=True)
    check("patch: large offset accepted with --allow-offset", rc == 0 and "offsets [-35]" in log, log)

    # 7. manifest problems
    rc, log = run(mkdest("mmiss", manifest=FIX_MANIFEST + b"missing.vhd\n"), zgood, sgood)
    check("manifest: file not in zip fails", rc == 1 and "missing.vhd" in log, log)
    rc, log = run(mkdest("mcase", manifest=FIX_MANIFEST + b"Extra.vhd\n"), zgood, sgood)
    check("manifest: case-only match reported, not taken", rc == 1 and "zip has extra.vhd" in log, log)
    rc, log = run(mkdest("mzip", manifest=FIX_MANIFEST + b"nested.zip\n"), zgood, sgood)
    check("manifest: nested zip refused", rc == 2 and "nested zip" in log, log)
    rc, log = run(mkdest("mpath", manifest=FIX_MANIFEST + b"sub/x.vhd\n"), zgood, sgood)
    check("manifest: path with directory refused", rc == 2 and "unsafe file name" in log, log)

    # 8. entity checks
    dupz = os.path.join(base, "dupent.zip")
    s = _mkzip(dupz, good + [("leaf2.vhd", FIX_LEAF)])
    rc, log = run(mkdest("cdup", manifest=FIX_MANIFEST + b"leaf2.vhd\n"), dupz, s)
    check("checks: entity defined twice fails", rc == 1 and "defined in several files" in log, log)
    rc, log = run(mkdest("cext", manifest=FIX_MANIFEST.replace(b"@external-entity SRL16E\n", b"")), zgood, sgood)
    check("checks: undeclared primitive SRL16E fails", rc == 1 and "Xilinx primitive srl16e" in log, log)
    rc, log = run(mkdest("cunb", manifest=FIX_MANIFEST.replace(b"@external-entity SRL16E", b"@unbound-entity SRL16E")), zgood, sgood)
    check("checks: @unbound-entity accepted and reported", rc == 0 and "unbound entity srl16e" in log, log)
    nodecl = FIX_LEAF.replace(b"  component SRL16E", b"  component OTHER")
    ndz = os.path.join(base, "nodecl.zip")
    s = _mkzip(ndz, [("IDROMConst.vhd", FIX_PKG), ("leaf.vhd", nodecl), ("hostmot2.vhd", FIX_TOP)])
    rc, log = run(mkdest("cndecl", manifest=FIX_MANIFEST + b"@unbound-entity OTHER\n"), ndz, s)
    check("checks: component instantiated without declaration fails", rc == 1 and "not declared (analysis error)" in log, log)
    rc, log = run(mkdest("cleaf", manifest=FIX_MANIFEST.replace(b"leaf.vhd\n", b"")), zgood, sgood)
    check("checks: unresolved entity work.leaf fails", rc == 1 and "entity work.leaf not defined" in log, log)
    rc, log = run(mkdest("cstub", stub=False), zgood, sgood)
    check("checks: UNISIM user without local stub fails", rc == 1 and "library unisim is not provided" in log, log)
    twoz = os.path.join(base, "two.zip")
    s = _mkzip(twoz, good + [("two.vhd", FIX_EXTRA + FIX_EXTRA.replace(b"extra", b"extra2"))])
    rc, log = run(mkdest("ctwo", manifest=FIX_MANIFEST + b"two.vhd\n"), twoz, s)
    check("checks: two design units in one file fails", rc == 1 and "2 design units" in log, log)
    libz = os.path.join(base, "libent.zip")
    s = _mkzip(libz, [("IDROMConst.vhd", FIX_PKG), ("leaf.vhd", FIX_LEAF),
                      ("hostmot2.vhd", FIX_TOP.replace(b"end a;", b"  u1: entity unisim.BUFG port map (O => open, I => clklow);\nend a;"))])
    rc, log = run(mkdest("clib"), libz, s)
    check("checks: entity from another library (unisim.BUFG) fails", rc == 1 and "entity unisim.bufg" in log, log)

    # 9. comparison against a baseline
    bdir = os.path.join(base, "baseline", "config")
    os.makedirs(bdir)
    open(os.path.join(bdir, "IDROMConst.vhd"), "wb").write(FIX_PKG.replace(b'x"02"', b'x"40"'))
    open(os.path.join(base, "baseline", "hostmot2.vhd"), "wb").write(
        FIX_TOP.replace(b"port (clklow : in std_logic);", b"port (clklow : in std_logic; ioddrbits : out std_logic);"))
    d5 = mkdest("cmp")
    rc, log = run(d5, zgood, sgood, baseline=os.path.join(base, "baseline"))
    rp = open(os.path.join(d5, "IMPORT-REPORT.md")).read() if rc == 0 else ""
    check("compare: baseline diff lists changed Addr, new Tag, removed port",
          'changed LEDAddr: x"40" -> x"02"' in rp and 'new FWIDTag = x"F8"' in rp
          and "HostMot2 ports: added none; removed ioddrbits" in rp and "not in baseline: 1: leaf.vhd" in rp, rp)
    st = _tree_state(d5)
    rc, log = run(d5, zgood, sgood)
    check("compare: rerun without --baseline keeps the report (idempotent)", rc == 0 and _tree_state(d5) == st, log)

    npass = sum(1 for _, ok in results if ok)
    print("selftest: %d/%d PASS" % (npass, len(results)))
    return 0 if npass == len(results) else 1


# --------------------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--zip", help="path to Mesa's hostmot2.zip (read only)")
    ap.add_argument("--sha256", help="expected SHA-256 of the zip (overrides manifest @sha256)")
    ap.add_argument("--print-sha256", action="store_true", help="print the zip's SHA-256 and exit")
    ap.add_argument("--dest", default=os.path.dirname(os.path.abspath(__file__)),
                    help="the hm2-mesa tree (holds manifest.txt, patches/, local/); default: script dir")
    ap.add_argument("--baseline", help="directory to compare against in the report (e.g. ../hm2); "
                    "default: the previous import in upstream/")
    ap.add_argument("--dry-run", action="store_true", help="check and list only; write nothing")
    ap.add_argument("--allow-offset", action="store_true",
                    help="accept patch hunks more than %d lines from their header position" % MAX_HUNK_OFFSET)
    ap.add_argument("-v", "--verbose", action="store_true", help="list every file also in a normal run")
    ap.add_argument("--selftest", action="store_true", help="run the built-in tests and exit")
    a = ap.parse_args(argv)
    if a.selftest:
        return selftest()
    if not a.zip:
        ap.error("--zip is required")
    if a.print_sha256:
        with open(a.zip, "rb") as f:
            print(sha256_bytes(f.read()))
        return 0
    try:
        return run_import(a)
    except ImportFailure as e:
        print("ERROR: %s" % e, file=sys.stderr)
        return e.code


if __name__ == "__main__":
    sys.exit(main())

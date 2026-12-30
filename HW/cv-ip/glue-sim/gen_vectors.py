#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later OR BSD-3-Clause
#
# Copyright (C) 2026 MeLLo and contributors
#
# Disjunctive dual licence: you may use this file under either the GNU General Public License,
# version 2 or (at your option) any later version (LICENSES/GPL-2.0.txt), or the 3-clause BSD
# License (LICENSES/BSD-3-Clause.txt). It comes WITHOUT ANY WARRANTY; see those files.
#
"""Write the stimulus and expected outputs for tb_glue.vhd: gen_vectors.py OUTDIR [SEED]

Three files, bridge.vec, srl16.vec and pulse.vec. One line per clock: "INPUTS EXPECTED MASK", each a
string of bits in the order of the port lists in duts_new.vhd (left = highest index). EXPECTED '-'
is undefined (never compared). MASK 1 marks a bit that the system around the block uses in that
clock, MASK 0 one it does not (for example read data outside the last clock of a read); the
testbench compares the MASK 0 bits only with STRICT=true. Lines starting with '#' are printed.
A line's inputs are applied after a rising clock edge and the outputs compared before the next one.

The expected values come from the models below, written from the block descriptions and not from the RTL.
"""
import random
import sys


def bits(value, width):
    return format(value, "0%db" % width)


class File:
    def __init__(self, path):
        self.f = open(path, "w", encoding="ascii")

    def note(self, text):
        self.f.write("# %s\n" % text)

    def row(self, inp, exp, mask):
        assert len(exp) == len(mask)
        self.f.write("%s %s %s\n" % (inp, exp, mask))


class Bridge:
    """Inputs reset_n cs read write address(14) writedata(32) datain(32) int_in;
    outputs readdata(32) irq address(14) cs read write dataout(32)."""

    def __init__(self, out, rng):
        self.out, self.rng = out, rng
        self.captured = None      # last bus value taken during a read
        self.written = None       # last data written
        self.write_seen = False   # a write in the previous clock
        self.pending = None       # interrupt; None = before the first reset
        self.irq_line = 1
        self.random_irq = False

    def clock(self, rst=1, cs=0, rd=0, wr=0, adr=None, wdata=None, din=None, last=False):
        r = self.rng
        adr = r.getrandbits(14) if adr is None else adr
        wdata = r.getrandbits(32) if wdata is None else wdata
        din = r.getrandbits(32) if din is None else din
        if self.random_irq:
            self.irq_line = int(r.random() > 0.08)
        if not rst:
            self.pending, self.write_seen = False, False
        exp = "-" * 32 if self.captured is None else bits(self.captured, 32)
        exp += "-" if self.pending is None else str(int(self.pending))
        exp += bits(adr, 14) + str(cs) + str(rd)
        exp += "-" if self.pending is None else str(int(self.write_seen))
        exp += "-" * 32 if self.written is None else bits(self.written, 32)
        mask = "01"[last] * 32 + "1" + "01"[cs or self.write_seen] * 14 + "1" * 3 + "01"[self.write_seen] * 32
        self.out.row("%d%d%d%d" % (rst, cs, rd, wr) + bits(adr, 14) + bits(wdata, 32) + bits(din, 32)
                     + str(self.irq_line), exp, mask)
        # rising edge
        if rd:
            self.captured = din
        if wr:
            self.written = wdata
        if rst:
            self.write_seen = bool(wr)
            if self.irq_line == 0:
                self.pending = True
            elif rd:
                self.pending = False

    def read(self, adr, values=None):
        for _ in range(2):
            self.clock(cs=1, adr=adr)
        for n in range(3):
            self.clock(cs=1, rd=1, adr=adr, din=values[n] if values else None, last=n == 2)

    def write(self, adr, data):
        for _ in range(2):
            self.clock(cs=1, adr=adr, wdata=data)
        self.clock(cs=1, wr=1, adr=adr, wdata=data)
        for _ in range(2):
            self.clock(cs=1, adr=adr, wdata=data)


def bridge(path, rng):
    out = File(path)
    b = Bridge(out, rng)
    out.note("bridge: reset")
    for _ in range(3):
        b.clock(rst=0)
    for _ in range(3):
        b.clock()
    out.note("bridge: single writes and reads, walking bits")
    for n in range(32):
        b.write(1 << n % 14, 1 << n)
        b.read(1 << n % 14, [0xFFFFFFFF, 1 << n, 0])
    b.read(0x100, [1, 0x55AACAFE, 2])
    out.note("bridge: 400 random accesses, gaps of 0 to 3 clocks")
    for _ in range(400):
        if rng.random() < 0.5:
            b.write(rng.getrandbits(14), rng.getrandbits(32))
        else:
            b.read(rng.getrandbits(14))
        for _ in range(rng.randrange(4)):
            b.clock()
    out.note("bridge: interrupt set by a low level, kept, cleared by a read of any address")
    b.irq_line = 0
    b.clock()
    b.irq_line = 1
    for _ in range(5):
        b.clock()
    b.write(3, 4)
    b.read(0x3FFF)
    for _ in range(3):
        b.clock()
    out.note("bridge: interrupt line low for the whole of a read")
    b.irq_line = 0
    b.read(0)
    b.clock()
    b.irq_line = 1
    b.clock()
    b.read(0)
    b.clock()
    out.note("bridge: 400 random accesses with a random interrupt line")
    b.random_irq = True
    for _ in range(400):
        if rng.random() < 0.5:
            b.write(rng.getrandbits(14), rng.getrandbits(32))
        else:
            b.read(rng.getrandbits(14))
        for _ in range(rng.randrange(12)):
            b.clock()
    b.random_irq = False
    b.irq_line = 1
    out.note("bridge: reset clears a pending interrupt and a registered write")
    b.irq_line = 0
    b.clock()
    b.irq_line = 1
    b.clock()
    b.clock(cs=1, wr=1)
    b.clock(rst=0)
    b.clock(rst=0)
    for _ in range(3):
        b.clock()
    b.write(5, 6)
    b.read(5)


def srl16(path, rng):
    """Inputs ce d tap(4); outputs SRL16E with INIT 0000, SRL16E and hm2_srl16 with INIT A5C3."""
    out = File(path)
    accepted = []                 # every bit shifted in, newest last

    def stage(n, init):
        return accepted[-1 - n] if n < len(accepted) else init >> (n - len(accepted)) & 1

    def clock(ce, d, tap):
        a, b = stage(tap, 0), stage(tap, 0xA5C3)
        out.row("%d%d%s" % (ce, d, bits(tap, 4)), "%d%d%d" % (a, b, b), "111")
        if ce:
            accepted.append(d)

    out.note("srl16: initial contents, clock disabled")
    for tap in range(16):
        clock(0, 1, tap)
    out.note("srl16: a table of 16 words loaded, then read at every tap (step generator use)")
    for n in range(16):
        clock(1, 0xB38D >> n & 1, 0)
    for tap in range(16):
        clock(0, tap & 1, tap)
    out.note("srl16: one bit through all stages at a fixed tap")
    for tap in range(16):
        for n in range(18):
            clock(1, int(n == 0), tap)
    out.note("srl16: 4000 random clocks")
    for _ in range(4000):
        clock(rng.getrandbits(1), rng.getrandbits(1), rng.getrandbits(4))


def pulse(path, rng):
    """Inputs rst_n request; outputs pulses of WIDTH 32, 6, 2 and 1."""
    out = File(path)
    widths = (32, 6, 2, 1)
    end = dict.fromkeys(widths, 0)  # clock number at which the pulse is over
    st = {"now": 0, "level": 1, "released": 0}

    def clock(rst, req):
        if not rst:
            st["released"] = 0
        now = st["now"]
        out.row("%d%d" % (rst, req), "".join(str(int(now < end[w])) for w in widths), "1" * len(widths))
        # rising edge: the outputs of the next line follow from it
        if req and not st["level"] and st["released"] >= 2:
            for w in widths:
                if now >= end[w]:
                    end[w] = now + 1 + w
        st["level"] = req
        st["released"] += rst
        st["now"] += 1

    def run(rst, req, n):
        for _ in range(n):
            clock(rst, req)

    out.note("pulse: request high at configuration and through the reset: no pulse")
    run(1, 1, 5)
    run(0, 1, 5)
    run(1, 1, 40)
    run(1, 0, 5)
    out.note("pulse: request for one clock, then long: one pulse each")
    run(1, 1, 1)
    run(1, 0, 60)
    run(1, 1, 80)
    run(1, 0, 60)
    out.note("pulse: HPS answer: reset during the pulse and after it, request still high")
    run(1, 1, 3)
    run(0, 1, 100)
    run(1, 1, 100)
    run(1, 0, 10)
    out.note("pulse: edge during reset is ignored, the next one is not")
    run(0, 0, 5)
    run(0, 1, 5)
    run(1, 1, 50)
    run(1, 0, 5)
    run(1, 1, 50)
    run(1, 0, 40)
    out.note("pulse: 3000 random clocks")
    rst = req = 1
    for _ in range(3000):
        rst = rst ^ (rng.random() < (0.02 if rst else 0.2))
        req = req ^ (rng.random() < 0.15)
        clock(int(rst), int(req))


def main():
    outdir, seed = sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 1
    for name, function in (("bridge", bridge), ("srl16", srl16), ("pulse", pulse)):
        function("%s/%s.vec" % (outdir, name), random.Random("%s%d" % (name, seed)))


main()

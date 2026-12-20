#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""List the hostmot2 IDROM of a compiled design.

Input: the IDROM RAM initialisation file Quartus writes during Analysis & Synthesis,
db/<project>.ram0_IDROM_<hash>.hdl.mif (256 x 32-bit words; IDROMType 3, read by the
host at hostmot2 offset 0x400). Tag names are taken from hm2/config/IDROMConst.vhd.

Output: a readable listing (header, module table, pin table) on stdout and, with --hex,
the 256 words as "0x%08X" lines (word 0 = hostmot2 offset 0x400) for word-by-word compares.

Usage: idrom_list.py [--idromconst IDROMConst.vhd] [--hex out.hex] <db/...IDROM...hdl.mif>
"""

import argparse
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
RADIX = {'BIN': 2, 'OCT': 8, 'DEC': 10, 'UNS': 10, 'HEX': 16}


def read_mif(path):
    text = re.sub(r'--[^\n]*', '', open(path).read())
    hdr = dict(re.findall(r'\b(WIDTH|DEPTH|ADDRESS_RADIX|DATA_RADIX)\s*=\s*(\w+)\s*;', text))
    ar, dr = RADIX[hdr.get('ADDRESS_RADIX', 'HEX')], RADIX[hdr.get('DATA_RADIX', 'HEX')]
    depth = int(hdr['DEPTH'])
    if int(hdr.get('WIDTH', 32)) != 32:
        sys.exit('idrom_list: %s: WIDTH is not 32' % path)
    body = text.split('BEGIN', 1)[1].rsplit('END', 1)[0]
    words = [None] * depth
    for a, b, v in re.findall(r'\[\s*(\w+)\s*\.\.\s*(\w+)\s*\]\s*:\s*(\w+)\s*;', body):
        for i in range(int(a, ar), int(b, ar) + 1):
            words[i] = int(v, dr)
    body = re.sub(r'\[[^\]]*\]\s*:\s*\w+\s*;', '', body)
    for a, vals in re.findall(r'(\w+)\s*:\s*([\w\s]+?)\s*;', body):
        for k, v in enumerate(vals.split()):
            words[int(a, ar) + k] = int(v, dr)
    if None in words:
        sys.exit('idrom_list: %s: word %d not initialised' % (path, words.index(None)))
    return words


def read_tags(path):
    tags = {}
    for name, val in re.findall(r'constant\s+(\w+?)Tag\s*:\s*std_logic_vector\(7 downto 0\)\s*:=\s*x"([0-9A-Fa-f]{2})"',
                                open(path).read()):
        if name not in ('ClockLow', 'ClockHigh', 'Null'):
            tags.setdefault(int(val, 16), name)
    return tags


def listing(w, tags, out):
    def s4(v):
        return v.to_bytes(4, 'little').decode('latin-1')
    names = ['IDROM type', 'Offset to modules', 'Offset to pin descriptors', 'Board name low',
             'Board name high', 'FPGA size', 'FPGA pins', 'IO ports', 'IO width', 'Port width',
             'ClockLow (Hz)', 'ClockHigh (Hz)', 'Instance stride 0', 'Instance stride 1',
             'Register stride 0', 'Register stride 1']
    out.write('IDROM (hostmot2 offset 0x400)\n')
    for i, n in enumerate(names):
        out.write('  %-28s 0x%08X  %d\n' % (n, w[i], w[i]))
    out.write('  Board name                   %s\n' % (s4(w[3]) + s4(w[4])))
    clk = {1: w[10], 2: w[11]}
    mod_tags = tags
    mo, po = w[1] // 4, w[2] // 4
    out.write('Modules:\n   # gtag name           ver clk  clock_hz   inst base   nregs strides mpbitmask\n')
    n = 0
    for k in range(mo, po, 3):
        a, b, c = w[k], w[k + 1], w[k + 2]
        gtag = a & 0xff
        if gtag == 0:
            break
        out.write('  %2d %4d %-14s %3d %3d %10d %4d 0x%04X %5d   0x%02X  0x%08X\n' % (
            n, gtag, mod_tags.get(gtag, '?'), (a >> 8) & 0xff, (a >> 16) & 0xff,
            clk.get((a >> 16) & 0xff, 0), a >> 24, b & 0xffff, (b >> 16) & 0xff, b >> 24, c))
        n += 1
    out.write('Pins (%d):\n     # port bit raw        prim  sec  function       unit  spin dir\n' % w[8])
    for p in range(w[8]):
        v = w[po + p]
        sec = (v >> 8) & 0xff
        spin = v & 0xff
        out.write('  %4d %4d %3d 0x%08X %4d %4d  %-14s %4d %5d %s\n' % (
            p, p // w[9], p % w[9], v, v >> 24, sec, mod_tags.get(sec, '-') if sec else '-',
            (v >> 16) & 0xff, spin & 0x7f, ('out' if spin & 0x80 else 'in') if sec else '-'))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('mif')
    ap.add_argument('--idromconst', default=os.path.join(HERE, '..', '..', 'hm2', 'config', 'IDROMConst.vhd'))
    ap.add_argument('--hex', help='write the 256 words to this file')
    args = ap.parse_args()
    w = read_mif(args.mif)
    if len(w) != 256:
        sys.exit('idrom_list: expected 256 words, found %d' % len(w))
    if args.hex:
        with open(args.hex, 'w') as f:
            f.write(''.join('0x%08X\n' % v for v in w))
    listing(w, read_tags(args.idromconst), sys.stdout)
    return 0


if __name__ == '__main__':
    sys.exit(main())

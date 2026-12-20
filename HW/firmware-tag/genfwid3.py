#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Generate the hostmot2 firmware-ID MIF file with Python 3 only.

Drop-in replacement for genfwid.py (Python 2 + protobuf + generated machinetalk bindings).
The board description files (<config>.py, e.g. DE10_Nano_SoC_FB_DB25.py) are used unchanged:
this script provides the two message classes they import (Firmware, Connector) and the two
helpers from util.py, and encodes the message in protobuf wire format itself. The layout of
the ROM is the same as before: little-endian words, cookie 0xFEEDBABE, message length, message.

Message (machinetalk-protobuf src/machinetalk/protobuf/firmware.proto):
  1 build_sha string (max 40)   2 fpga_part_number string (max 20)   3 connector repeated
  4 num_leds sfixed32           5 board_name string (max 30)          6 comment string (max 80)
  Connector: 1 name string (max 20), 2 pins sfixed32

build_sha: --sha, else $FWID_BUILD_SHA, else `git rev-parse --short HEAD` (+"-dirty").
comment:   --build-id, else $BUILD_URL (as genfwid.py), else "$BUILD_URL unset".

Usage: genfwid3.py [--sha SHA] [--build-id TEXT] [--depth WORDS] <config>  > firmware_id.mif
"""

import argparse
import os
import struct
import subprocess
import sys
import types

HERE = os.path.dirname(os.path.abspath(__file__))
COOKIE = 0xFEEDBABE
MAXSIZE = 2048          # bytes of ROM reserved for the message (hostmot2 FWID region)
MAX_STR = {'build_sha': 40, 'fpga_part_number': 20, 'board_name': 30, 'comment': 80, 'name': 20}


def _varint(n):
    out = bytearray()
    while True:
        b = n & 0x7f
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def _string(field, name, value):
    data = value.encode('utf-8') if isinstance(value, str) else bytes(value)
    if len(data) > MAX_STR[name]:
        raise ValueError('%s too long: %d bytes (max %d)' % (name, len(data), MAX_STR[name]))
    return _varint(field << 3 | 2) + _varint(len(data)) + data


def _sfixed32(field, value):
    return _varint(field << 3 | 5) + struct.pack('<i', value)


class Connector(object):
    def __init__(self):
        self.name = None
        self.pins = None

    def SerializeToString(self):
        out = b''
        if self.name is not None:
            out += _string(1, 'name', self.name)
        if self.pins is not None:
            out += _sfixed32(2, self.pins)
        return out


class _ConnectorList(list):
    def add(self):
        c = Connector()
        self.append(c)
        return c


class Firmware(object):
    def __init__(self):
        self.build_sha = None
        self.fpga_part_number = None
        self.connector = _ConnectorList()
        self.num_leds = None
        self.board_name = None
        self.comment = None

    def SerializeToString(self):
        # Fields in field-number order, as the protobuf library writes them.
        out = b''
        if self.build_sha is not None:
            out += _string(1, 'build_sha', self.build_sha)
        if self.fpga_part_number is not None:
            out += _string(2, 'fpga_part_number', self.fpga_part_number)
        for c in self.connector:
            body = c.SerializeToString()
            out += _varint(3 << 3 | 2) + _varint(len(body)) + body
        if self.num_leds is not None:
            out += _sfixed32(4, self.num_leds)
        if self.board_name is not None:
            out += _string(5, 'board_name', self.board_name)
        if self.comment is not None:
            out += _string(6, 'comment', self.comment)
        return out

    def ByteSize(self):
        return len(self.SerializeToString())


def _git_sha():
    try:
        sha = subprocess.check_output(['git', '-C', HERE, 'rev-parse', '--short', 'HEAD'],
                                      stderr=subprocess.DEVNULL).decode().strip()
        dirty = subprocess.call(['git', '-C', HERE, 'diff', '--quiet', 'HEAD', '--'],
                                stderr=subprocess.DEVNULL)
        return sha + ('-dirty' if dirty else '')
    except (OSError, subprocess.CalledProcessError):
        return 'not a git repo'


def _install_shims(sha, build_id):
    """Make `from machinetalk.protobuf.firmware_pb2 import ...` and `from util import ...` work."""
    pb2 = types.ModuleType('machinetalk.protobuf.firmware_pb2')
    pb2.Firmware = Firmware
    pb2.Connector = Connector
    pkg = types.ModuleType('machinetalk')
    sub = types.ModuleType('machinetalk.protobuf')
    pkg.protobuf = sub
    sub.firmware_pb2 = pb2
    sys.modules.update({'machinetalk': pkg, 'machinetalk.protobuf': sub,
                        'machinetalk.protobuf.firmware_pb2': pb2})
    util = types.ModuleType('util')
    util.get_git_revision_short_hash = lambda: sha
    util.get_build_url = lambda: build_id
    sys.modules['util'] = util


def build_blob(config, sha, build_id):
    _install_shims(sha, build_id)
    sys.path.insert(0, HERE)
    fw = __import__(config).gen_fwid()
    msg = fw.SerializeToString()
    blob = struct.pack('<L', COOKIE) + struct.pack('<L', len(msg)) + msg
    if len(blob) > MAXSIZE:
        raise ValueError('encoded message too large: %d (max %d)' % (len(blob), MAXSIZE))
    return fw, msg, blob


def write_mif(fd, blob, depth, header_lines):
    blob = blob + b'\0' * (-len(blob) % 4)
    words = [struct.unpack('<L', blob[i:i + 4])[0] for i in range(0, len(blob), 4)]
    if depth < len(words):
        raise ValueError('depth %d < %d message words' % (depth, len(words)))
    for line in header_lines:
        fd.write('-- %s\n' % line)
    fd.write('WIDTH=32;\nDEPTH=%d;\n\nADDRESS_RADIX=HEX;\nDATA_RADIX=HEX;\n\nCONTENT BEGIN\n' % depth)
    for addr, w in enumerate(words):
        fd.write('  %04x : %08x;\n' % (addr, w))
    if len(words) < depth:
        fd.write('  [%04x .. %04x] : %08x;\n' % (len(words), depth - 1, 0))
    fd.write('END;\n')


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('config', help='board description module in %s (without .py)' % HERE)
    ap.add_argument('--sha', default=os.environ.get('FWID_BUILD_SHA') or None)
    ap.add_argument('--build-id', default=None)
    ap.add_argument('--depth', type=int, default=512, help='ROM depth in 32-bit words (default 512)')
    args = ap.parse_args()
    sha = args.sha or _git_sha()
    build_id = args.build_id
    if build_id is None:
        build_id = os.environ.get('BUILD_URL') or '$BUILD_URL unset'
    fw, msg, blob = build_blob(args.config, sha, build_id)
    hdr = ['firmware ID for %s, generated by genfwid3.py' % args.config,
           'build_sha: %s' % fw.build_sha,
           'comment: %s' % fw.comment,
           'message %d bytes, ROM image %d bytes' % (len(msg), len(blob))]
    write_mif(sys.stdout, blob, args.depth, hdr)
    return 0


if __name__ == '__main__':
    sys.exit(main())

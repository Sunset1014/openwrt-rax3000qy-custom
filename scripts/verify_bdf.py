#!/usr/bin/env python3
"""Verify board-2.bin using the same outer/inner IE traversal as Linux ath11k core.c."""
import hashlib
import struct
import sys

MAGIC = b"QCA-ATH11K-BOARD\x00"
ML = (len(MAGIC) + 3) & ~3

EXPECTED_NAMES = [
    "bus=ahb,qmi-chip-id=0,qmi-board-id=255,variant=CMCC-RAX3000Q",
    "bus=ahb,qmi-chip-id=0,qmi-board-id=255",
    "bus=ahb,qmi-chip-id=0,qmi-board-id=36,variant=CMCC-RAX3000Q",
    "bus=ahb,qmi-chip-id=0,qmi-board-id=36",
    "bus=ahb,qmi-chip-id=0",
]

def align4(x):
    return (x + 3) & ~3

def parse_outer(buf):
    out = []
    off = 0
    while off + 8 <= len(buf):
        ie_id, ie_len = struct.unpack_from("<II", buf, off)
        off += 8
        if off + align4(ie_len) > len(buf):
            raise SystemExit(f"FAIL: truncated outer IE id={ie_id} len={ie_len}")
        out.append((ie_id, buf[off:off + ie_len]))
        off += align4(ie_len)
    return out

def fetch_api_n(buf, boardname):
    for ie_id, body in parse_outer(buf[ML:]):
        if ie_id != 0:
            continue
        name_match = False
        off = 0
        while off + 8 <= len(body):
            iid, ilen = struct.unpack_from("<II", body, off)
            off += 8
            data = body[off:off + ilen]
            if off + align4(ilen) > len(body):
                return None
            off += align4(ilen)
            if iid == 0:
                try:
                    s = data.decode("ascii")
                except UnicodeDecodeError:
                    continue
                if len(s) != len(boardname) or s != boardname:
                    continue
                name_match = True
            elif iid == 1:
                if not name_match:
                    continue
                return data
    return None

def main():
    path = sys.argv[1]
    raw = open(path, "rb").read()
    assert raw[:len(MAGIC)] == MAGIC, "bad board-2.bin magic"
    resolved = []
    for n in EXPECTED_NAMES:
        d = fetch_api_n(raw, n)
        assert d is not None, f"driver emulation failed to find BDF for {n}"
        assert len(d) == 131072, f"unexpected payload length {len(d)} for {n}"
        resolved.append(d)
    for d in resolved[1:]:
        assert d == resolved[0], "names resolve to different payloads"
    assert fetch_api_n(raw, "bus=ahb,qmi-chip-id=0,qmi-board-id=77") is None
    print(f"BDF OK: file_size={len(raw)}, outer_entries={len(parse_outer(raw[ML:]))}, payload_sha256={hashlib.sha256(resolved[0]).hexdigest()}")
    print(f"board-2.bin sha256={hashlib.sha256(raw).hexdigest()}")
    for n in EXPECTED_NAMES:
        print(f"  {n}")

if __name__ == "__main__":
    main()

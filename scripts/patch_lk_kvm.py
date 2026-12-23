#!/usr/bin/env python3
"""Reproducible 4-byte KVM EL2 patcher for Coolpad CPDAY11 stock MediaTek LK.

Disables LK's EL2 hyp_unmap call (replaces `b hyp_unmap` `0x17ffffb7` with
AArch64 `ret` `0xd65f03c0`) so Mainline Linux boots at EL2 with full KVM VHE
hardware virtualization support.
"""

import argparse
import hashlib
import struct
import sys
from pathlib import Path

KNOWN_STOCK_SHA256 = {
    "21636b27752823846c4d29e0370036a4bac63df59cd58b2d455b5f3d07b625e3",  # live OTA lk_a.img
    "de42dc679af085d84f6ae361a9adcd52ccf8ebf59de480a9d3025d5f2826e7ac",  # factory stock lk_a.img
}

# Unique 24-byte AArch64 instruction context around the hyp_unmap tail-branch:
#   ldp x29, x30, [sp, #0x30]   (fd7b43a9)
#   add sp, sp, #0x40           (ffc30191)
#   ret                         (c0035fd6)
#   b   <hyp_unmap>             (b7ffff17)  <-- patched to ret (c0035fd6)
#   ret                         (c0035fd6)
#   mov x8, #0x400              (088081d2)
SIG_BEFORE = bytes.fromhex("fd7b43a9ffc30191c0035fd6b7ffff17c0035fd6088081d2")
SIG_AFTER  = bytes.fromhex("fd7b43a9ffc30191c0035fd6c0035fd6c0035fd6088081d2")
PATCH_REL_OFF = 12


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    p = argparse.ArgumentParser(description="Patch stock Coolpad CPDAY11 LK image for EL2 KVM support")
    p.add_argument("input_lk", type=Path, help="Input stock lk_a.img")
    p.add_argument("output_lk", type=Path, help="Output patched lk_kvm.img")
    p.add_argument("--allow-unknown-hash", action="store_true", help="Allow patching unknown LK revisions if the exact 24-byte signature matches uniquely")
    args = p.parse_args()

    data = bytearray(args.input_lk.read_bytes())
    in_hash = sha256_bytes(data)

    if data[:4] != struct.pack("<I", 0x58881688):
        print("ERROR: Input file does not start with MediaTek LK magic (0x58881688)", file=sys.stderr)
        return 1

    if in_hash not in KNOWN_STOCK_SHA256 and not args.allow_unknown_hash:
        print(f"ERROR: Unrecognized stock LK SHA-256: {in_hash}", file=sys.stderr)
        print("Pass --allow-unknown-hash only if you have verified this LK revision.", file=sys.stderr)
        return 1

    hits = []
    pos = 0
    while True:
        idx = data.find(SIG_BEFORE, pos)
        if idx == -1:
            break
        hits.append(idx)
        pos = idx + 1

    if len(hits) != 1:
        print(f"ERROR: Expected exactly 1 hyp_unmap signature match, found {len(hits)}", file=sys.stderr)
        return 1

    patch_off = hits[0] + PATCH_REL_OFF
    data[hits[0]:hits[0] + len(SIG_BEFORE)] = SIG_AFTER

    args.output_lk.parent.mkdir(parents=True, exist_ok=True)
    args.output_lk.write_bytes(data)
    out_hash = sha256_bytes(data)

    print(f"Patched LK at offset 0x{patch_off:x}: 0x17ffffb7 -> 0xd65f03c0 (ret)")
    print(f"  Input  SHA-256: {in_hash}")
    print(f"  Output SHA-256: {out_hash}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

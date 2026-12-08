#!/usr/bin/env python3
"""Binary patch for hiboy original mt_7615e.ko (5.0.5.2).

Fixes the PowerUp copy-paste bug by changing the `ori` immediates in the
6 buggy parsing blocks (HT20, HT40, VHT20, VHT40, VHT80, VHT160) inside
RTMPSetProfileParameters so each block writes to its own array instead of
all writing to cPowerUpCckOfdm.

Each block has 6 `ori` instructions using 3 distinct immediates:
  pos1 (ori $s4,$s6) = BAND1, pos2 (ori $s7,$s6) = BAND1+7,
  pos3 (ori $s4,$s5) = BAND0, pos4 (ori $s6,$s5) = BAND1,
  pos5 (ori $s5,$s3) = BAND1, pos6 (ori $s3,$s3) = BAND0.
.text file offset = VMA + 0x60 (verified by spot checks).

Usage: patch_bin.py <orig.ko> <patched.ko>
Aborts without writing if any expected original word mismatches.
"""
import struct
import sys

# (vma, expected_orig_word, new_word)
# Words are the full 32-bit MIPS instruction encoding (ori rt, rs, imm).
PATCHES = []
# (block, base_BAND0, base_BAND1, base_plus7)
BLOCKS = [
    ("HT20",   0x4ce, 0x4d5, 0x4dc),
    ("HT40",   0x4dc, 0x4e3, 0x4ea),
    ("VHT20",  0x4ea, 0x4f1, 0x4f8),
    ("VHT40",  0x4f8, 0x4ff, 0x506),
    ("VHT80",  0x506, 0x50d, 0x514),
    ("VHT160", 0x514, 0x51b, 0x522),
]
# VMAs of the 6 ori instructions per block, in order pos1..pos6.
# Each block's original immediates are (0x4c7, 0x4ce, 0x4c0, 0x4c7, 0x4c7, 0x4c0).
BLOCK_VMAS = {
    "HT20":   [0xc462c, 0xc4630, 0xc46a0, 0xc46a8, 0xc4714, 0xc471c],
    "HT40":   [0xc4918, 0xc491c, 0xc498c, 0xc4994, 0xc4a00, 0xc4a08],
    "VHT20":  [0xc4c04, 0xc4c08, 0xc4c78, 0xc4c80, 0xc4cec, 0xc4cf4],
    "VHT40":  [0xc4ef0, 0xc4ef4, 0xc4f64, 0xc4f6c, 0xc4fd8, 0xc4fe0],
    "VHT80":  [0xc51dc, 0xc51e0, 0xc5250, 0xc5258, 0xc52c4, 0xc52cc],
    "VHT160": [0xc54c8, 0xc54cc, 0xc553c, 0xc5544, 0xc55b0, 0xc55b8],
}
# (rt, rs) register pairs per position, to build the ori encoding.
# ori encoding: 001101 rs rt imm16 -> 0x34000000 | rs<<21 | rt<<16 | imm
POS_REGS = [
    (0x14, 0x16),  # ori $s4, $s6
    (0x17, 0x16),  # ori $s7, $s6
    (0x14, 0x15),  # ori $s4, $s5
    (0x16, 0x15),  # ori $s6, $s5
    (0x15, 0x13),  # ori $s5, $s3
    (0x13, 0x13),  # ori $s3, $s3
]
ORIG_IMMS = [0x4c7, 0x4ce, 0x4c0, 0x4c7, 0x4c7, 0x4c0]


def ori(rt, rs, imm):
    return 0x34000000 | (rs << 21) | (rt << 16) | imm


def main():
    src, dst = sys.argv[1], sys.argv[2]
    with open(src, "rb") as f:
        data = bytearray(f.read())

    changes = []
    for name, b0, b1, b17 in BLOCKS:
        new_imms = [b1, b17, b0, b1, b1, b0]
        for vma, (rt, rs), oimm, nimm in zip(
            BLOCK_VMAS[name], POS_REGS, ORIG_IMMS, new_imms
        ):
            off = vma + 0x60  # .text file offset
            expect = ori(rt, rs, oimm)
            got = struct.unpack("<I", data[off:off + 4])[0]
            if got != expect:
                print(f"ABORT {name} VMA 0x{vma:x} fileoff 0x{off:x}: "
                      f"got 0x{got:08x} expect 0x{expect:08x}")
                sys.exit(1)
            changes.append((name, vma, off, expect, ori(rt, rs, nimm)))

    for name, vma, off, old, new in changes:
        struct.pack_into("<I", data, off, new)
        print(f"{name:7s} VMA 0x{vma:x} off 0x{off:x}: "
              f"0x{old:08x} -> 0x{new:08x}")

    with open(dst, "wb") as f:
        f.write(data)
    print(f"Wrote {dst}: {len(changes)} instructions patched, "
          f"{len(data)} bytes")


if __name__ == "__main__":
    main()

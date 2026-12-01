#!/usr/bin/env python3

import sys
import os

if len(sys.argv) < 2:
    print("Not enough filenames given")
    exit()

in_rom = sys.argv[1]
OUT_DIR = sys.argv[2]


MAIN_CPU_ROMS = [
        (f"{OUT_DIR}/epr-7188a.ic97", 0x00000, 0),
        (f"{OUT_DIR}/epr-7184a.ic84", 0x00000, 1),
        (f"{OUT_DIR}/epr-7189.ic98",  0x10000, 0),
        (f"{OUT_DIR}/epr-7185.ic85",  0x10000, 1),
        (f"{OUT_DIR}/epr-7190.ic99",  0x20000, 0),
        (f"{OUT_DIR}/epr-7186.ic86",  0x20000, 1),
        (f"{OUT_DIR}/epr-7191.ic100", 0x30000, 0),
        (f"{OUT_DIR}/epr-7187.ic87",  0x30000, 1),
        ]

rom_bytes = open(in_rom,'rb').read()
for rom_name, start, offset in MAIN_CPU_ROMS:
    open(rom_name,'wb').write(rom_bytes[start + offset:start + 0x10000:2])


#!/usr/bin/env python3

import sys
import os

if len(sys.argv) < 2:
    print("Not enough filenames given")
    exit()

in_rom = sys.argv[1]
out_dir = sys.argv[2]
rom_list_string = sys.argv[3]

rom_list = rom_list_string.split(',')

rom_bytes = open(in_rom,'rb').read()
for offset,rom_name in enumerate(rom_list):
    offset *= 0x4000
    open(out_dir + rom_name,'wb').write(rom_bytes[offset:offset + 0x4000])


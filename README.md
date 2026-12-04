# Space Harrier by Yu Suzuki

This is the disassembled source code for Space Harrier by Yu Suzuki. It was reverse-engineered from the
games original ROM binaries.

The source code can be compiled into ROMs that you can run in mame.

## Build Instructions

### Build Requirements
```sh
sudo apt install build-essentials wine python3 as31
```

### Build the assembler toolchain

We use three tools to build the source code: `rmac`, `zasm`, and `rln`. If you already have these installed you may have some
luck using them, if not you can build the versions suggested below as they are known to work. 

First clone the Space Harrier repository:

```sh
git clone https://github.com/mwenge/space_harrier.git
```
Next run the following commands to enter the Space Harrier repository and downoad the assembler toolchain:

```sh
cd space_harrier
git clone https://github.com/mwenge/rmac_space_harrier.git rmac  # Modified for space harrier assembler quirks
git clone http://tiddly.mooo.com:5000/rln/rln.git  # Linker
git clone https://github.com/Megatokio/zasm.git    # Z80 assembler for sound cpu
```

Now you can build the toolchain, as follows:

```sh
cd rmac
make
cd ../rln
make 
cd ../zasm
make
cd ..
```

### Build Space Harrier

To build the game:
```sh
make 
```

### Play Space Harrier
Install mame:
```sh
sudo apt install mame
```

To play the game:
```sh
mame -window -rompath roms -skip_gameinfo sharrier

```


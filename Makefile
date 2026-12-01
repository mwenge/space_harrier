.PHONY: all clean

BIN_DIR=bin
ROM_DIR=roms

all: clean roms

space_harrier.bin: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fb -isrc -l* ~o11 src/space_harrier.asm -o bin/space_harrier.o
	./rln/rln -z -n -a 000000 x x bin/space_harrier.o -o bin/space_harrier.rom
	echo "73d9057aba7a7b9593dd95aad48ebba0  bin/space_harrier.rom" | md5sum -c

sources: src/*.asm 

roms: space_harrier.bin
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateROMs.py bin/space_harrier.rom roms

clean:
	-rm bin/*.o
	-rm bin/*.rom
	-rm roms/*

.PHONY: all clean

DIRS=src/bin

all: clean space_harrier.bin

space_harrier.bin: sources 
	$(shell mkdir -p $(DIRS))
	./rmac/rmac -fb -isrc -l* src/space_harrier.asm -o src/bin/space_harrier.bin
	./rln/rln -z -n -a 000000 x x src/bin/space_harrier.bin -o space_harrier.rom

sources: src/*.asm 

clean:
	-rm src/bin/*.o
	-rm src/bin/*.bin
	-rm space_harrier.rom

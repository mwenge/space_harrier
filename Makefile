.PHONY: all clean

BIN_DIR=bin
ROM_DIR=roms/sharrier

all: cpu_roms subcpu_roms sprite_roms soundcpu_roms mcu.rom tile_roms ground_rom sound_sample_roms zoom_table_rom

sources: src/*.asm 

#
# Assemble the sources
#
space_harrier.rom: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fb -isrc -l* ~o11 src/space_harrier.asm -o bin/space_harrier.o
	./rln/rln -z -n -a 000000 x x bin/space_harrier.o -o bin/space_harrier.rom
#	echo "bee877002c79efa5853d48934e17753f  bin/space_harrier.rom" | md5sum -c

sprite_banks: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fr -isrc src/sprite_bank_0.asm -o bin/sprite_bank_0.rom
	./rmac/rmac -fr -isrc src/sprite_bank_1.asm -o bin/sprite_bank_1.rom
	./rmac/rmac -fr -isrc src/sprite_bank_2.asm -o bin/sprite_bank_2.rom
	./rmac/rmac -fr -isrc src/sprite_bank_3.asm -o bin/sprite_bank_3.rom
	./rmac/rmac -fr -isrc src/sprite_bank_4.asm -o bin/sprite_bank_4.rom
	./rmac/rmac -fr -isrc src/sprite_bank_5.asm -o bin/sprite_bank_5.rom
	./rmac/rmac -fr -isrc src/sprite_bank_6.asm -o bin/sprite_bank_6.rom
	./rmac/rmac -fr -isrc src/sprite_bank_7.asm -o bin/sprite_bank_7.rom

space_harrier_subcpu.rom: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fb -isrc -l* ~o11 src/space_harrier_subcpu.asm -o bin/space_harrier_subcpu.o
	./rln/rln -z -n -a 000000 x x bin/space_harrier_subcpu.o -o bin/space_harrier_subcpu.rom
	echo "2013ac06729e0c3fc601953e621eb21d  bin/space_harrier_subcpu.rom" | md5sum -c

soundcpu.rom: sources 
	$(shell mkdir -p $(BIN_DIR))
	./zasm/zasm src/soundcpu.asm bin/
	echo "6283c4a1f66c0ea51985d2aa4b10fb94  bin/soundcpu.rom" | md5sum -c

mcu.rom: sources 
	$(shell mkdir -p $(BIN_DIR))
	as31 -Fbin -Oroms/sharrier/315-5163a.ic32 src/mcu.asm
#	echo "4007f9ca79e697d1b3990a2c7697156c  roms/sharrier/315-5163a.ic32" | md5sum -c

tiles: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fr -isrc src/character_tiles.asm src/background_tiles.asm -o bin/tiles.rom

ground: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fr -isrc src/ground_graphics.asm  -o roms/sharrier/epr-7181.ic2

sound_samples: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fr -isrc src/sound_samples.asm  -o bin/sound_samples.rom

zoom_table: sources 
	$(shell mkdir -p $(BIN_DIR))
	./rmac/rmac -fr -isrc src/zoom_table.asm  -o roms/sharrier/epr-6844.ic123

#
# Generate ROM files from the assembled sources.
#
cpu_roms: space_harrier.rom
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateCPUROMs.py bin/space_harrier.rom roms/sharrier
#	echo "4b96bf436189c526c33a313f15bca297  roms/sharrier/epr-7188a.ic97" | md5sum -c
#	echo "5bc2d5bcf105d9c464e6d383be21dd07  roms/sharrier/epr-7184a.ic84" | md5sum -c
#	echo "dc391af7968c29326d0636a8a90aa266  roms/sharrier/epr-7189.ic98" | md5sum -c
#	echo "139de7e3f4287e3f4c59080f60658f8b  roms/sharrier/epr-7185.ic85" | md5sum -c
#	echo "26e4ce6cc752765969fb9b16fea19fb0  roms/sharrier/epr-7190.ic99" | md5sum -c
#	echo "a0d0b582f5cae31fe48d0f172e75a3fe  roms/sharrier/epr-7186.ic86" | md5sum -c
#	echo "398a42e5ec2ee87b10daa517922b177c  roms/sharrier/epr-7191.ic100" | md5sum -c
#	echo "fb5e63a1dee5a85208cd208e0f30c80e  roms/sharrier/epr-7187.ic87" | md5sum -c

subcpu_roms: space_harrier_subcpu.rom
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateSubCPUROMs.py bin/space_harrier_subcpu.rom roms/sharrier/ epr-7182.ic54,epr-7183.ic67
	echo "32555a2a519655b847e0983900b50754  roms/sharrier/epr-7182.ic54" | md5sum -c
	echo "2627c4b69b0c1e051bb1147ef636f024  roms/sharrier/epr-7183.ic67" | md5sum -c

soundcpu_roms: soundcpu.rom
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateSoundCPUROMs.py bin/soundcpu.rom roms/sharrier/ epr-7234.ic73,epr-7233.ic72
	echo "189d37abea6f1a5d70bb54cadd23a788  roms/sharrier/epr-7234.ic73" | md5sum -c
	echo "59fc82f0a16617b669fae739ec5d7c96  roms/sharrier/epr-7233.ic72" | md5sum -c

sprite_roms: sprite_banks
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateSpriteROMs.py bin/sprite_bank_0.rom roms/sharrier/ epr-7230.ic36,epr-7222.ic28,epr-7214.ic18,epr-7206.ic8 
	echo "87bd8bb8a1463ffb2b56457d40e2f655  roms/sharrier/epr-7230.ic36" | md5sum -c
	echo "b5ebbd7b14a4904c14e67166590e0c01  roms/sharrier/epr-7222.ic28" | md5sum -c
	echo "37956b5ae77a5040a94c0d03b491d983  roms/sharrier/epr-7214.ic18" | md5sum -c
	echo "836a3776048852fa75c16440ee3176d8  roms/sharrier/epr-7206.ic8" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_1.rom roms/sharrier/ epr-7229.ic35,epr-7221.ic27,epr-7213.ic17,epr-7205.ic7
	echo "203ae5f8d44f6684a8d131963ebcd1cb  roms/sharrier/epr-7229.ic35" | md5sum -c
	echo "14e34eed2098b8920aa62b8246fb4219  roms/sharrier/epr-7221.ic27" | md5sum -c
	echo "01702fb378f2a4e909a85c51398fd78f  roms/sharrier/epr-7213.ic17" | md5sum -c
	echo "9a76c93fb1054c0a7ec38a433820bd30  roms/sharrier/epr-7205.ic7" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_2.rom roms/sharrier/ epr-7228.ic34,epr-7220.ic26,epr-7212.ic16,epr-7204.ic6
	echo "65a65b7edfeb5d6e980e88848db6de74  roms/sharrier/epr-7228.ic34" | md5sum -c
	echo "3da3ce9e7fad22929c6cb9eab0376f6c  roms/sharrier/epr-7220.ic26" | md5sum -c
	echo "4a617034d8623455a998773a058374c0  roms/sharrier/epr-7212.ic16" | md5sum -c
	echo "ee07377c6ceba8184999dbda4c3fe8fc  roms/sharrier/epr-7204.ic6" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_3.rom roms/sharrier/ epr-7227.ic33,epr-7219.ic25,epr-7211.ic15,epr-7203.ic5
	echo "c403a82f442d063b21f4d9ffd0e985ad  roms/sharrier/epr-7227.ic33" | md5sum -c
	echo "6c3b59be21d4f537c3549389c8058afc  roms/sharrier/epr-7219.ic25" | md5sum -c
	echo "aa7ecc4e5acd1b9ba8c223164b1fc921  roms/sharrier/epr-7211.ic15" | md5sum -c
	echo "509f509344391ce1af22926cdcafef33  roms/sharrier/epr-7203.ic5" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_4.rom roms/sharrier/ epr-7226.ic32,epr-7218.ic24,epr-7210.ic14,epr-7202.ic4
	echo "df03c174c02727f3994da329c1e0984b  roms/sharrier/epr-7226.ic32" | md5sum -c
	echo "2576a539bbaf93effed3da1122955c99  roms/sharrier/epr-7218.ic24" | md5sum -c
	echo "fcaf3a11e4cf64a3c77d44c08db65289  roms/sharrier/epr-7210.ic14" | md5sum -c
	echo "eedf4c126b0f5eebb561d014c59fe557  roms/sharrier/epr-7202.ic4" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_5.rom roms/sharrier/ epr-7225.ic31,epr-7217.ic23,epr-7209.ic13,epr-7201.ic3
	echo "42027afd146e9bee872f3b96590bbe42  roms/sharrier/epr-7225.ic31" | md5sum -c
	echo "aa898e56d72e350de99c72599fd56ae2  roms/sharrier/epr-7217.ic23" | md5sum -c
	echo "614b4369ba2f6614e90dde88bd95f850  roms/sharrier/epr-7209.ic13" | md5sum -c
	echo "cd8a5cde88c2992dfcc062c98a85c00e  roms/sharrier/epr-7201.ic3" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_6.rom roms/sharrier/ epr-7224.ic30,epr-7216.ic22,epr-7208.ic12,epr-7200.ic2
	echo "545c1813fb27c137cf3c43acc10d63e9  roms/sharrier/epr-7224.ic30" | md5sum -c
	echo "6a4d9105200e82294991cd6d8894fedf  roms/sharrier/epr-7216.ic22" | md5sum -c
	echo "2fde93d1b6eb527dc95ccc9d1ba121b0  roms/sharrier/epr-7208.ic12" | md5sum -c
	echo "4489bae9288104f1c201d6e65ebb8dc1  roms/sharrier/epr-7200.ic2" | md5sum -c
	./utils/CreateSpriteROMs.py bin/sprite_bank_7.rom roms/sharrier/ epr-7223.ic29,epr-7215.ic21,epr-7207.ic11,epr-7199.ic1
	echo "ebac173f0c9e342a36f9d45e77d6121c  roms/sharrier/epr-7223.ic29" | md5sum -c
	echo "880e2f13373d3ec0f1ef45fd1b5fa8cf  roms/sharrier/epr-7215.ic21" | md5sum -c
	echo "a812a65ce5019ef22294fd4f08e8fe13  roms/sharrier/epr-7207.ic11" | md5sum -c
	echo "5be9c1f32e2ade9b4733f901bce7e1cd  roms/sharrier/epr-7199.ic1" | md5sum -c


tile_roms: tiles
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateTileROMs.py bin/tiles.rom roms/sharrier/ epr-7196.ic31,epr-7197.ic46,epr-7198.ic60
	echo "3177b10600e7ebbb62e5a6abb54ca916  roms/sharrier/epr-7196.ic31" | md5sum -c
	echo "e071cb8435ff6c78ae70c99865b2464a  roms/sharrier/epr-7197.ic46" | md5sum -c
	echo "a0207fbed682caf5bd8bde5db75204fa  roms/sharrier/epr-7198.ic60" | md5sum -c

ground_rom: ground
	$(shell mkdir -p $(ROM_DIR))
	echo "e87f43928c40488d62cd9988f51576d6  roms/sharrier/epr-7181.ic2" | md5sum -c

sound_sample_roms: sound_samples
	$(shell mkdir -p $(ROM_DIR))
	./utils/CreateSoundSampleROMs.py bin/sound_samples.rom roms/sharrier/ epr-7231.ic5,epr-7232.ic6
	echo "67705c7cd7c4b8b38a0d68bdbe544672  roms/sharrier/epr-7231.ic5" | md5sum -c
	echo "5ed0a52ba5df8456f4d3d0db05f04b03  roms/sharrier/epr-7232.ic6" | md5sum -c

zoom_table_rom: zoom_table
	$(shell mkdir -p $(ROM_DIR))
	echo "c386123756a4eb678265f3ba488373bf  roms/sharrier/epr-6844.ic123" | md5sum -c

clean:
	-rm bin/*.o
	-rm bin/*.rom
	-rm roms/sharrier/epr-7188a.ic97
	-rm roms/sharrier/epr-7184a.ic84
	-rm roms/sharrier/epr-7189.ic98
	-rm roms/sharrier/epr-7185.ic85
	-rm roms/sharrier/epr-7190.ic99
	-rm roms/sharrier/epr-7186.ic86
	-rm roms/sharrier/epr-7191.ic100
	-rm roms/sharrier/epr-7187.ic87
	-rm roms/sharrier/epr-7230.ic36
	-rm roms/sharrier/epr-7222.ic28
	-rm roms/sharrier/epr-7214.ic18
	-rm roms/sharrier/epr-7206.ic8
	-rm roms/sharrier/epr-7229.ic35
	-rm roms/sharrier/epr-7221.ic27
	-rm roms/sharrier/epr-7213.ic17
	-rm roms/sharrier/epr-7205.ic7
	-rm roms/sharrier/epr-7228.ic34
	-rm roms/sharrier/epr-7220.ic26
	-rm roms/sharrier/epr-7212.ic16
	-rm roms/sharrier/epr-7204.ic6
	-rm roms/sharrier/epr-7227.ic33
	-rm roms/sharrier/epr-7219.ic25
	-rm roms/sharrier/epr-7211.ic15
	-rm roms/sharrier/epr-7203.ic5
	-rm roms/sharrier/epr-7226.ic32
	-rm roms/sharrier/epr-7218.ic24
	-rm roms/sharrier/epr-7210.ic14
	-rm roms/sharrier/epr-7202.ic4
	-rm roms/sharrier/epr-7225.ic31
	-rm roms/sharrier/epr-7217.ic23
	-rm roms/sharrier/epr-7209.ic13
	-rm roms/sharrier/epr-7201.ic3
	-rm roms/sharrier/epr-7224.ic30
	-rm roms/sharrier/epr-7216.ic22
	-rm roms/sharrier/epr-7208.ic12
	-rm roms/sharrier/epr-7200.ic2
	-rm roms/sharrier/epr-7223.ic29
	-rm roms/sharrier/epr-7215.ic21
	-rm roms/sharrier/epr-7207.ic11
	-rm roms/sharrier/epr-7199.ic1
	-rm roms/sharrier/epr-7182.ic54
	-rm roms/sharrier/epr-7183.ic67
	-rm roms/sharrier/epr-7234.ic73
	-rm roms/sharrier/epr-7233.ic72
	-rm roms/sharrier/315-5163a.ic32
	-rm roms/sharrier/epr-7196.ic31
	-rm roms/sharrier/epr-7197.ic46
	-rm roms/sharrier/epr-7198.ic60
	-rm roms/sharrier/epr-7181.ic2
	-rm roms/sharrier/epr-7231.ic5
	-rm roms/sharrier/epr-7232.ic6
	-rm roms/sharrier/epr-6844.ic123

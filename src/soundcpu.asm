; =============================================================================
; SEGA SPACE HARRIER (ARCADE, 1985) - SOUND Z80 CPU DISASSEMBLY
; =============================================================================
; Sound Composer  : Hiroshi Kawaguchi (Hiro, Sega AM2, 1985)
; Source Binary   : soundcpu.rom ($0000 - $7FFF, 32 KB Z80 Sound ROM)
; Processor       : Zilog Z80 @ 4 MHz
; Sound Hardware  : Yamaha YM2203 (OPN: 3 FM + 3 SSG) + Sega PCM (315-5218)
; Syntax          : Zilog Z80 Assembly (Re-assemblable)
;
; -----------------------------------------------------------------------------
; SOUND CPU MEMORY & I/O MAP
; -----------------------------------------------------------------------------
; $0000 - $0033 : Reset Vector, RAM/PCM Clear, Hardware Init & Main Loop
; $0037 - $005B : Init_SoundHardware (YM2203 Cold Init & Timer B Start)
; $0066 - $006E : NMI Vector (Reads Main M68000 Sound Command from Port $40)
; $006F - $062F : Channel Update Engine (19 Slots x 32 Bytes: FM/SSG/Noise/PCM)
; $0630 - $063B : Loop Stack Base Pointer Table ($C490..$C4E0)
; $063C - $0834 : Sequencer Control Command Handlers (Opcodes $C0..$D7)
; $0835 - $08A1 : Stop_AllSound, Silence_YM2203 & Sound Command Dispatcher
; $08A2 - $0C34 : Sound Command Handlers ($81..$FE: PCM Voices, BGM & SFX)
; $0C35 - $0CCF : Tbl_SongBankPtrs (Master Pointer Table to 77 Sound Banks)
; $0CD0 - $0DBD : Sequence Loader, 16-bit Math, YM2203 I/O & Bank Table Lookups
; $0DBE - $0FB0 : FM/SSG Note Tables, Drum Presets & YM2203 Register Streams
; $0FB1 - $0FE0 : JmpTbl_SeqCommands (24 Sequencer Opcode Handlers $C0..$D7)
; $0FE1 - $10DC : JmpTbl_SoundCommands (126 Main CPU Sound Commands $81..$FE)
; $10DD - $1135 : Trigger_SegaPCM_Voice (8-Channel Sega PCM Allocator/Driver)
; $1136 - $1178 : Tbl_SegaPCM_Samples (11 x 6-Byte Sega PCM Voice Descriptors)
; $1179 - $7BC7 : Music/SFX Bank Headers, Sequence Tracks, FM Patches & Envelopes
; $7BC8 - $7FFF : Unused ROM Padding ($FF, 1,080 bytes)
; $C000 - $C7FF : Z80 Sound Work RAM (2 KB; 19 Channel Slots at $C020..$C27F)
; $D000 - $D001 : Yamaha YM2203 (OPN) Address/Status ($D000) & Data ($D001)
; $E000 - $E7FF : Sega PCM (315-5218) Channel RAM (2 KB)
; Port $40      : Main M68000 -> Z80 Sound Command Latch (read in NMI)
;
; -----------------------------------------------------------------------------
; CHANNEL STATE SLOT STRUCTURE ($C020 + Slot * $20, pointed to by IX)
; -----------------------------------------------------------------------------
; +$00 : Flags (bit7=Active, bit5=Portamento, bit3=RawFreq, bit2=MutedBySFX,
;        bit1=Tie/CH3Special, bit0=Rhythm/Hold)
; +$01 : HW Channel (bit7=FM/SSG, bit6=SegaPCM, bit4=SSGNoise, bits1..0=Ch#)
; +$02 : Tempo / Note Duration Multiplier
; +$03 : 16-bit Current Note Tick Counter
; +$05 : 16-bit Target Note Duration (Ticks)
; +$07 : 16-bit Sequence Stream Pointer
; +$09 : Note Transpose Offset (Semitones)
; +$0B : Pitch/Vibrato Envelope ID
; +$0D : Base Volume / Attenuation
; +$0E : Sound Bank ID (Index into Tbl_SongBankPtrs at $0C35)
; +$0F : Volume Envelope Nibble Cursor
; +$10 : Pitch Envelope Nibble Cursor
; +$11 : 16-bit Base Note Frequency / Period
; +$13 : 16-bit Modulated Output Frequency / Period
; +$15 : 16-bit Portamento Target Frequency / Period
; +$17 : Current SSG Output Volume (0..15)
; =============================================================================

; -----------------------------------------------------------------------------
; I/O Ports & Memory-Mapped Sound Chips
; -----------------------------------------------------------------------------
PORT_MAIN_CMD            equ     $40        ; I/O Port $40: Sound command latch from Main M68000 CPU (read in NMI)
YM2203_ADDR              equ     $D000      ; Yamaha YM2203 (OPN) Address Write / Status Read (bit 7=Busy, bit 1=Timer B)
YM2203_DATA              equ     $D001      ; Yamaha YM2203 (OPN) Register Data Write
SEGA_PCM_RAM             equ     $E000      ; Sega PCM (315-5218) 2 KB Channel RAM ($E000..$E7FF)
SEGA_PCM_CH_CTRL         equ     $E0C0      ; Sega PCM Channel 0..7 Control Blocks (8 channels x 8 bytes, $E0C0..$E0FF)

; -----------------------------------------------------------------------------
; Z80 Sound Driver Work RAM ($C000 - $C7FF)
; -----------------------------------------------------------------------------
RAM_WorkBase             equ     $C000      ; Base of 2 KB Z80 Sound Work RAM ($C000..$C7FF)
RAM_CurBankID            equ     $C001      ; Temp bank ID during Load_SoundSequence
RAM_YM_ModeShadow        equ     $C002      ; YM2203 Register $27 (Timer / CH3 Mode) shadow byte
RAM_SSG_MixerShadow      equ     $C003      ; YM2203 Register $07 (SSG Mixer / Tone-Noise Enable) shadow byte
RAM_AutoCmdTimer         equ     $C004      ; 16-bit countdown timer (on reaching 0, triggers Sound Command $82)
RAM_ChSlots_BGM          equ     $C020      ; Channel Slots 0..12 ($C020..$C1BF, 32 bytes/slot): BGM & Percussion tracks
RAM_ChSlots_SFX          equ     $C1C0      ; Channel Slots 13..18 ($C1C0..$C27F, 32 bytes/slot): SFX overlay tracks
RAM_PendingCmd           equ     $C400      ; Pending Main CPU sound command ($80=idle, $00/$FF=stop, $81..$FE=cmd)
RAM_StackTop             equ     $C800      ; Initial Z80 Stack Pointer (top of Work RAM)

                org     $0000

; =============================================================================
; SUBROUTINE: Reset_Entry ($0000)
; Description: Z80 Reset Vector ($0000): disables IRQs, sets IM 1, SP=$C800, zeroes Work RAM ($C000..$C7FF) & Sega PCM RAM ($E000..$E7FF), initializes YM2203, and enters main loop
; XREF: $0CF7 (ref), $0D11 (ref)
; =============================================================================
Reset_Entry:
                di                                  ; Disable maskable interrupts
                im      1                           ; Set Interrupt Mode 1
                ld      sp,RAM_StackTop             ; Initialize stack pointer to top of Work RAM ($C800)
                ld      hl,RAM_WorkBase             ; Zero all 2 KB of Z80 Work RAM ($C000..$C7FF)
                ld      de,RAM_CurBankID
                ld      bc,$07FF
                ld      (hl),$00
                ldir
                ld      hl,SEGA_PCM_RAM             ; Zero all 2 KB of Sega PCM RAM ($E000..$E7FF)
                ld      de,$E001
                ld      bc,$07FF
                ld      (hl),$00
                ldir
                call    Init_SoundHardware          ; Initialize YM2203 FM/SSG hardware and sound latch
loc_0023:                                           ; XREF: $0032 (jump)
                call    Wait_YM2203_TimerB          ; Main Loop: wait for YM2203 Timer B tempo tick
                call    Tick_AutoCmdTimer           ; Tick auto-command countdown timer ($C004)
                call    Process_SoundCommand        ; Check & dispatch pending Main CPU sound command ($C400)
                call    Update_AllChannels          ; Update all 19 sound channels (FM, SSG, Noise, Sega PCM)
                nop
                nop
                nop
                jr      loc_0023                    ; Repeat main loop forever

; --- Zero Padding ($0034..$0036, 3 bytes) ---
                ds      3, $00

; =============================================================================
; SUBROUTINE: Init_SoundHardware ($0037)
; Description: Cold-boots YM2203: silences all channels, loads initial FM register table ($0F5D), enables SSG tone channels ($07=$F8), starts Timer B ($27=$2A), and marks command latch idle ($80)
; XREF: $0020 (call)
; =============================================================================
Init_SoundHardware:
                call    Silence_YM2203              ; Silence YM2203 FM & SSG channels
                ld      hl,Tbl_YM2203_ColdInit      ; Stream cold-boot YM2203 register init table ($0F5D)
                ld      b,$00
                call    Write_YM2203_RegStream
                ld      a,$F8                       ; YM2203 reg $07 = $F8 (enable SSG tone A/B/C, disable noise)
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG
                ld      a,$2A                       ; YM2203 reg $27 = $2A (enable & reset Timer B)
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM
                ld      a,$80                       ; Mark Main CPU command latch idle ($80)
                ld      (RAM_PendingCmd),a
                ret

; --- Zero Padding ($005C..$0065, 10 bytes) ---
                ds      10, $00

; =============================================================================
; SUBROUTINE: NMI_Handler ($0066)
; Description: Non-Maskable Interrupt ($0066): triggered by Main M68000 CPU writing a sound command; reads Port $40 into RAM_PendingCmd ($C400) and returns
; =============================================================================
NMI_Handler:
                push    af                          ; Save AF
                in      a,($40)                     ; Read latched sound command from Main M68000 CPU (Port $40)
                ld      (RAM_PendingCmd),a          ; Store pending command to RAM_PendingCmd ($C400)
                pop     af                          ; Restore AF and return from NMI
                retn

; =============================================================================
; SUBROUTINE: Tick_AutoCmdTimer ($006F)
; Description: Decrements 16-bit countdown timer at RAM_AutoCmdTimer ($C004); when it transitions from 1 to 0, auto-triggers Sound Command $82 (voice follow-up)
; XREF: $0026 (call)
; =============================================================================
Tick_AutoCmdTimer:
                ld      hl,(RAM_AutoCmdTimer)       ; Load 16-bit auto-command countdown timer
                ld      a,h
                or      l
                ret     z                           ; Return immediately if timer == 0 (inactive)
                dec     hl                          ; Decrement timer; return if not yet 0
                ld      (RAM_AutoCmdTimer),hl
                ld      a,h
                or      l
                ret     nz
                ld      a,$82                       ; Timer expired: inject Sound Command $82 and dispatch immediately
                ld      (RAM_PendingCmd),a
                jp      Process_SoundCommand

; =============================================================================
; SUBROUTINE: Update_SFXChannelMask ($0084)
; Description: Scans the 6 SFX overlay slots ($C1C0..$C27F); for each active SFX slot (bit 7 of +$00), sets mute-override bit 2 on the corresponding BGM slot ($C020..$C0DF)
; XREF: $00A8 (call)
; =============================================================================
Update_SFXChannelMask:
                ld      iy,RAM_ChSlots_BGM          ; IY = BGM channel 0 ($C020), IX = SFX overlay channel 0 ($C1C0)
                ld      ix,RAM_ChSlots_SFX
                ld      de,$0020
                ld      b,$06                       ; Check 6 BGM/SFX channel pairs
loc_0091:                                           ; XREF: $00A5 (branch)
                bit     7,(ix+$00)                  ; Is SFX overlay channel active (bit 7)?
                jr      z,loc_009D
                set     2,(iy+$00)                  ; Yes -> set mute-override bit 2 on corresponding BGM channel
                jr      loc_00A1

loc_009D:                                           ; XREF: $0095 (branch)
                res     2,(iy+$00)                  ; No  -> clear mute-override bit 2 on corresponding BGM channel
loc_00A1:                                           ; XREF: $009B (jump)
                add     iy,de
                add     ix,de
                djnz    loc_0091
                ret

; =============================================================================
; SUBROUTINE: Update_AllChannels ($00A8)
; Description: Updates SFX mute masks, then iterates through all 19 ($13) 32-byte sound channel slots ($C020..$C27F), calling Update_SingleChannel for each active slot
; XREF: $002C (call)
; =============================================================================
Update_AllChannels:
                call    Update_SFXChannelMask       ; Refresh SFX-over-BGM mute flags first
                ld      ix,RAM_ChSlots_BGM          ; IX = Channel Slot 0 ($C020), B = 19 ($13) total channels
                ld      b,$13
loc_00B1:                                           ; XREF: $00BF (branch)
                push    bc
                bit     7,(ix+$00)                  ; If channel active (bit 7 of IX+$00), update it
                call    nz,Update_SingleChannel
                ld      de,$0020
                add     ix,de
                pop     bc
                djnz    loc_00B1
                ret

; =============================================================================
; SUBROUTINE: Update_SingleChannel ($00C2)
; Description: Advances one channel slot (IX): increments tick counter, fetches next sequence event when duration expires, then updates FM or SSG pitch/volume envelopes & portamento
; XREF: $00B6 (call)
; =============================================================================
Update_SingleChannel:
                ld      e,(ix+$03)                  ; Increment 16-bit note tick counter (IX+$03..$04)
                ld      d,(ix+$04)
                inc     de
                ld      (ix+$03),e
                ld      (ix+$04),d
                ld      l,(ix+$05)                  ; Compare against target note duration (IX+$05..$06)
                ld      h,(ix+$06)
                or      a
                sbc     hl,de
                call    z,Fetch_SeqEvent            ; Duration reached -> fetch next sequence event
                bit     6,(ix+$01)                  ; Skip continuous modulation for Sega PCM (bit 6) and SSG Noise (bit 4) channels
                ret     nz
                bit     4,(ix+$01)
                ret     nz
                bit     0,(ix+$03)
                ret     nz
                bit     7,(ix+$01)                  ; Bit 7 of (IX+$01): 1 = YM2203 FM channel, 0 = YM2203 SSG channel
                jp      z,Update_SSGChannel
                bit     0,(ix+$00)
                ret     nz
                ld      e,(ix+$11)                  ; Load base FM frequency; if 0 (rest), key-off FM channel via reg $28
                ld      d,(ix+$12)
                ld      a,e
                or      d
                jr      nz,loc_010A
                ld      a,(ix+$01)
                and     $03
                ld      c,$28
                jp      Write_YM2203_FM_Ch

loc_010A:                                           ; XREF: $00FE (branch)
                bit     5,(ix+$00)
                jp      nz,loc_0197
                ld      a,(ix+$0B)
                or      a
                jp      nz,loc_0121
                ld      (ix+$13),e
                ld      (ix+$14),d
                jp      loc_0168

loc_0121:                                           ; XREF: $0115 (branch)
                call    Lookup_PitchEnvPtr
                jr      loc_012A

loc_0126:                                           ; XREF: $0136 (branch)
                ld      (ix+$10),$00
loc_012A:                                           ; XREF: $0124 (jump), $013F (jump), $015A (jump)
                push    hl
                ld      a,(ix+$10)
                ld      c,a
                ld      b,$00
                add     hl,bc
                ld      a,(hl)
                pop     hl
                cp      $FD
                jr      z,loc_0126
                cp      $FE
                jr      nz,loc_0141
                dec     (ix+$10)
                jr      loc_012A

loc_0141:                                           ; XREF: $013A (branch)
                cp      $FC
                jr      nz,loc_015C
                push    hl
                push    hl
                ld      b,$00
                ld      c,(ix+$10)
                add     hl,bc
                inc     hl
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                pop     bc
                or      a
                sbc     hl,bc
                ld      (ix+$10),l
                pop     hl
                jr      loc_012A

loc_015C:                                           ; XREF: $0143 (branch)
                inc     (ix+$10)
                ld      l,a
                ld      h,b
                add     hl,de
                ld      (ix+$13),l
                ld      (ix+$14),h
loc_0168:                                           ; XREF: $011E (jump), $020D (jump)
                ld      a,(ix+$01)
                and     $03
                add     a,$A4
                ld      c,a
                ld      a,(ix+$14)
                call    Write_YM2203_FM_Ch
                dec     c
                dec     c
                dec     c
                dec     c
                ld      a,(ix+$13)
                call    Write_YM2203_FM_Ch
                ld      a,(ix+$03)
                ld      h,(ix+$04)
                or      h
                ret     nz
                ld      a,(ix+$01)
                and     $03
                ld      c,$28
                call    Write_YM2203_FM_Ch
                or      $F0
                jp      Write_YM2203_FM_Ch

loc_0197:                                           ; XREF: $010E (branch)
                ld      l,(ix+$15)
                ld      h,(ix+$16)
                ld      a,d
                and     $38
                ld      d,a
                ld      a,h
                and     $38
                sub     d
                ld      d,(ix+$12)
                jr      z,loc_01ED
                jr      nc,loc_01CD
                neg
                rrca
                rrca
                rrca
                ld      b,a
                ld      c,b
                ld      a,(ix+$16)
                and     $38
loc_01B8:                                           ; XREF: $01BA (branch)
                add     a,$08
                djnz    loc_01B8
                ld      b,c
                ld      c,a
                ld      a,(ix+$16)
                and     $07
loc_01C3:                                           ; XREF: $01C7 (branch)
                srl     a
                rr      l
                djnz    loc_01C3
                or      c
                ld      h,a
                jr      loc_01ED

loc_01CD:                                           ; XREF: $01AA (branch)
                rrca
                rrca
                rrca
                ld      b,a
                ld      c,b
                ld      a,(ix+$12)
                and     $38
loc_01D7:                                           ; XREF: $01D9 (branch)
                add     a,$08
                djnz    loc_01D7
                ld      b,c
                ld      c,a
                ld      a,(ix+$12)
                and     $07
loc_01E2:                                           ; XREF: $01E6 (branch)
                srl     a
                rr      e
                djnz    loc_01E2
                or      c
                ld      d,a
                ld      h,(ix+$16)
loc_01ED:                                           ; XREF: $01A8 (branch), $01CB (jump)
                push    de
                or      a
                sbc     hl,de
                push    af
                call    m,Negate_HL
                ld      a,(ix+$03)
                call    Mul_HL_by_A
                ld      a,(ix+$05)
                call    Div_HL_by_A
                pop     af
                call    m,Negate_HL
                pop     de
                add     hl,de
                ld      (ix+$13),l
                ld      (ix+$14),h
                jp      loc_0168

; =============================================================================
; SUBROUTINE: Negate_HL ($0210)
; Description: Two's complement negation of 16-bit register HL (HL = -HL)
; XREF: $01F2 (call), $0202 (call), $0297 (call), $02A7 (call)
; =============================================================================
Negate_HL:
                ld      a,h
                cpl
                ld      h,a
                ld      a,l
                cpl
                ld      l,a
                inc     hl
                ret

; =============================================================================
; SUBROUTINE: Update_SSGChannel ($0218)
; Description: Updates a YM2203 SSG tone channel: applies portamento, pitch vibrato envelope, and volume envelope, then writes SSG period and amplitude registers
; XREF: $00EE (branch)
; =============================================================================
Update_SSGChannel:
                ld      e,(ix+$11)
                ld      d,(ix+$12)
                ld      a,e
                or      d
                jr      nz,loc_0228
                ld      (ix+$17),$00
                jr      loc_0272

loc_0228:                                           ; XREF: $0220 (branch)
                bit     5,(ix+$00)
                jr      nz,loc_028C
                ld      a,(ix+$0B)
                or      a
                jr      nz,loc_023C
                ld      (ix+$13),e
                ld      (ix+$14),d
                jr      loc_0242

loc_023C:                                           ; XREF: $0232 (branch)
                call    Lookup_PitchEnvPtr
                call    Step_SSG_PitchEnv
loc_0242:                                           ; XREF: $023A (jump), $02B2 (jump)
                ld      a,(ix+$0C)
                or      a
                jr      nz,loc_0252
                ld      a,(ix+$0D)
                and     $0F
                ld      (ix+$17),a
                jr      loc_0258

loc_0252:                                           ; XREF: $0246 (branch)
                call    Lookup_FMPatchPtr
                call    Step_SSG_VolEnv
loc_0258:                                           ; XREF: $0250 (jump)
                bit     1,(ix+$00)
                jr      nz,loc_0281
                ld      a,(ix+$01)
                and     $03
                add     a,a
                ld      c,a
                ld      a,(ix+$13)
                call    Write_YM2203_SSG_Ch
                inc     c
                ld      a,(ix+$14)
                call    Write_YM2203_SSG_Ch
loc_0272:                                           ; XREF: $0226 (jump), $028A (jump)
                ld      a,(ix+$01)
                and     $03
                add     a,$08
                ld      c,a
                ld      a,(ix+$17)
                call    Write_YM2203_SSG_Ch
                ret

loc_0281:                                           ; XREF: $025C (branch)
                ld      c,$06
                ld      a,(ix+$13)
                dec     a
                call    Write_YM2203_SSG_Ch
                jr      loc_0272

loc_028C:                                           ; XREF: $022C (branch)
                ld      l,(ix+$15)
                ld      h,(ix+$16)
                push    de
                or      a
                sbc     hl,de
                push    af
                call    m,Negate_HL
                ld      a,(ix+$03)
                call    Mul_HL_by_A
                ld      a,(ix+$05)
                call    Div_HL_by_A
                pop     af
                call    m,Negate_HL
                pop     de
                add     hl,de
                ld      (ix+$13),l
                ld      (ix+$14),h
                jr      loc_0242

loc_02B4:                                           ; XREF: $02CC (branch)
                ld      (ix+$10),a
; =============================================================================
; SUBROUTINE: Step_SSG_PitchEnv ($02B7)
; Description: Advances 4-bit nibble-packed SSG pitch modulation envelope stream pointed to by HL using cursor (IX+$10); adds offset to base period DE -> (IX+$13..$14)
; XREF: $023F (call), $02D5 (jump), $0305 (jump)
; =============================================================================
Step_SSG_PitchEnv:
                push    hl
                ld      a,(ix+$10)
                srl     a
                push    af
                ld      c,a
                ld      b,$00
                add     hl,bc
                pop     af
                ld      a,(hl)
                pop     hl
                jr      c,loc_02DB
                rrca
                rrca
                rrca
                rrca
                or      a
                jr      z,loc_02B4
                cp      $10
                jr      nz,loc_02D7
                dec     (ix+$10)
                jr      Step_SSG_PitchEnv

loc_02D7:                                           ; XREF: $02D0 (branch)
                cp      $30
                jr      z,loc_02EC
loc_02DB:                                           ; XREF: $02C5 (branch)
                inc     (ix+$10)
                cpl
                and     $0F
                ld      l,a
                ld      h,$00
                add     hl,de
                ld      (ix+$13),l
                ld      (ix+$14),h
                ret

loc_02EC:                                           ; XREF: $02D9 (branch)
                push    hl
                push    hl
                ld      b,$00
                ld      c,(ix+$10)
                srl     c
                add     hl,bc
                inc     hl
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                pop     bc
                or      a
                sbc     hl,bc
                sla     l
                ld      (ix+$10),l
                pop     hl
                jr      Step_SSG_PitchEnv

loc_0307:                                           ; XREF: $031F (branch)
                ld      (ix+$0F),a
; =============================================================================
; SUBROUTINE: Step_SSG_VolEnv ($030A)
; Description: Advances 4-bit nibble-packed SSG volume envelope stream pointed to by HL using cursor (IX+$0F); scales against base volume (IX+$0D) -> (IX+$17)
; XREF: $0255 (call), $0328 (jump), $035B (jump)
; =============================================================================
Step_SSG_VolEnv:
                push    hl
                ld      a,(ix+$0F)
                srl     a
                push    af
                ld      c,a
                ld      b,$00
                add     hl,bc
                pop     af
                ld      a,(hl)
                pop     hl
                jr      c,loc_0332
                rrca
                rrca
                rrca
                rrca
                or      a
                jr      z,loc_0307
                cp      $10
                jr      nz,loc_032A
                dec     (ix+$0F)
                jr      Step_SSG_VolEnv

loc_032A:                                           ; XREF: $0323 (branch)
                cp      $20
                jr      z,loc_033D
                cp      $30
                jr      z,loc_0342
loc_0332:                                           ; XREF: $0318 (branch)
                inc     (ix+$0F)
                or      $F0
                add     a,(ix+$0D)
                inc     a
                jr      c,loc_033E
loc_033D:                                           ; XREF: $032C (branch)
                xor     a
loc_033E:                                           ; XREF: $033B (branch)
                ld      (ix+$17),a
                ret

loc_0342:                                           ; XREF: $0330 (branch)
                push    hl
                push    hl
                ld      b,$00
                ld      c,(ix+$0F)
                srl     c
                add     hl,bc
                inc     hl
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                pop     bc
                or      a
                sbc     hl,bc
                sla     l
                ld      (ix+$0F),l
                pop     hl
                jr      Step_SSG_VolEnv

; =============================================================================
; SUBROUTINE: Fetch_SeqEvent ($035D)
; Description: Reads next byte from channel sequence stream (IX+$07..$08): dispatches opcodes >= $80 to Dispatch_SeqCommand ($05E2), else decodes note/rest/PCM/drum event and duration
; XREF: $00D8 (call)
; =============================================================================
Fetch_SeqEvent:
                ld      e,(ix+$07)
                ld      d,(ix+$08)
loc_0363:                                           ; XREF: $05F6 (jump)
                ld      a,(de)
                inc     de
                or      a
                jp      m,Dispatch_SeqCommand
                bit     6,(ix+$01)
                jp      nz,loc_0483
                bit     4,(ix+$01)
                jp      nz,loc_0413
                bit     0,(ix+$00)
                jp      nz,loc_0589
                bit     1,(ix+$00)
                jp      nz,loc_0532
                bit     3,(ix+$00)
                jp      nz,loc_03F9
                or      a
                jr      z,loc_0392
                add     a,(ix+$09)
loc_0392:                                           ; XREF: $038D (branch)
                bit     7,(ix+$01)
                jr      nz,loc_039D
                ld      hl,Tbl_SSG_NotePeriods
                jr      loc_03A0

loc_039D:                                           ; XREF: $0396 (branch)
                ld      hl,Tbl_FM_NoteFreqs
loc_03A0:                                           ; XREF: $039B (jump)
                ld      c,a
                ld      b,$00
                add     hl,bc
                add     hl,bc
                ld      a,(hl)
                ld      (ix+$11),a
                inc     hl
                ld      a,(hl)
                ld      (ix+$12),a
                bit     5,(ix+$00)
                jr      z,loc_03D5
                ld      a,(de)
                inc     de
                add     a,(ix+$09)
                bit     7,(ix+$01)
                jr      nz,loc_03C4
                ld      hl,Tbl_SSG_NotePeriods
                jr      loc_03C7

loc_03C4:                                           ; XREF: $03BD (branch)
                ld      hl,Tbl_FM_NoteFreqs
loc_03C7:                                           ; XREF: $03C2 (jump)
                ld      c,a
                ld      b,$00
                add     hl,bc
                add     hl,bc
                ld      a,(hl)
                ld      (ix+$15),a
                inc     hl
                ld      a,(hl)
                ld      (ix+$16),a
loc_03D5:                                           ; XREF: $03B2 (branch), $0405 (branch), $0411 (jump), $0414 (branch), $0444 (jump), $0463 (jump), ... (+6 more)
                ld      a,(de)
                ld      h,$00
                ld      l,(ix+$02)
                call    Mul_HL_by_A
                ld      (ix+$05),l
                ld      (ix+$06),h
                inc     de
                ld      (ix+$07),e
                ld      (ix+$08),d
                xor     a
                ld      (ix+$0F),a
                ld      (ix+$10),a
                ld      (ix+$03),a
                ld      (ix+$04),a
                ret

loc_03F9:                                           ; XREF: $0389 (branch)
                ld      (ix+$12),a
                ld      a,(de)
                inc     de
                ld      (ix+$11),a
                bit     5,(ix+$00)
                jr      z,loc_03D5
                ld      a,(de)
                inc     de
                ld      (ix+$16),a
                ld      a,(de)
                inc     de
                ld      (ix+$15),a
                jr      loc_03D5

loc_0413:                                           ; XREF: $0374 (branch)
                or      a
                jr      z,loc_03D5
                ld      hl,Tbl_SSG_DrumNoise
                add     a,(ix+$09)
                add     a,$0A
                ld      b,$00
                cp      $18
                jr      c,loc_0466
                cp      $21
                jr      c,loc_0447
                sub     $11
                ld      c,a
                add     hl,bc
                ld      a,(hl)
                ld      iy,$C480
                ld      hl,$BC00
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$C3
                ld      (iy+$05),a
                call    Trigger_SegaPCM_Voice
                jp      loc_03D5

loc_0447:                                           ; XREF: $0426 (branch)
                sub     $08
                ld      c,a
                add     hl,bc
                ld      a,(hl)
                ld      iy,$C480
                ld      hl,$B400
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$BB
                ld      (iy+$05),a
                call    Trigger_SegaPCM_Voice
                jp      loc_03D5

loc_0466:                                           ; XREF: $0422 (branch)
                ld      c,a
                add     hl,bc
                ld      a,(hl)
                ld      iy,$C480
                ld      hl,$AC00
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$B3
                ld      (iy+$05),a
                call    Trigger_SegaPCM_Voice
                jp      loc_03D5

loc_0483:                                           ; XREF: $036D (branch)
                or      a
                jp      z,loc_03D5
                ld      a,(ix+$01)
                and     $07
                ld      hl,loc_03D5
                push    hl
                cp      $01
                jr      c,loc_04A2
                jr      z,loc_04BA
                cp      $03
                jr      c,loc_04D2
                jr      z,loc_04EA
                cp      $05
                jr      c,loc_0502
                jr      z,loc_051A
loc_04A2:                                           ; XREF: $0492 (branch)
                ld      iy,$C490
                ld      hl,$8000
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$85
                ld      (iy+$05),$44
                jp      Trigger_SegaPCM_Voice

loc_04BA:                                           ; XREF: $0494 (branch)
                ld      iy,$C4E0
                ld      hl,$A400
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$AB
                ld      (iy+$05),$44
                jp      Trigger_SegaPCM_Voice

loc_04D2:                                           ; XREF: $0498 (branch)
                ld      iy,$C4A0
                ld      hl,$8B00
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$93
                ld      (iy+$05),$50
                jp      Trigger_SegaPCM_Voice

loc_04EA:                                           ; XREF: $049A (branch)
                ld      iy,$C4B0
                ld      hl,$8600
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$8A
                ld      (iy+$05),$44
                jp      Trigger_SegaPCM_Voice

loc_0502:                                           ; XREF: $049E (branch)
                ld      iy,$C4D0
                ld      hl,$9C00
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$A3
                ld      (iy+$05),$44
                jp      Trigger_SegaPCM_Voice

loc_051A:                                           ; XREF: $04A0 (branch)
                ld      iy,$C4C0
                ld      hl,$9400
                ld      (iy+$02),l
                ld      (iy+$03),h
                ld      (iy+$04),$9B
                ld      (iy+$05),$44
                jp      Trigger_SegaPCM_Voice

loc_0532:                                           ; XREF: $0382 (branch)
                ld      (ix+$11),a
                ld      (ix+$12),$00
                bit     5,(ix+$00)
                jp      z,loc_03D5
                ld      a,(de)
                inc     de
                ld      (ix+$15),a
                ld      (ix+$16),$00
                jp      loc_03D5

loc_054C:                                           ; XREF: $058D (branch)
                ld      c,$AD
                call    Write_YM2203_FM_Ch
                ld      a,(de)
                ld      c,$A9
                call    Write_YM2203_FM_Ch
                inc     de
                ld      a,(de)
                ld      b,a
                inc     de
                ld      a,(de)
                ld      c,$AE
                call    Write_YM2203_FM_Ch
                ld      a,b
                ld      c,$AA
                call    Write_YM2203_FM_Ch
                inc     de
                ld      a,(de)
                ld      b,a
                inc     de
                ld      a,(de)
                ld      c,$AC
                call    Write_YM2203_FM_Ch
                ld      a,b
                ld      c,$A8
                call    Write_YM2203_FM_Ch
                inc     de
                ld      a,(de)
                ld      b,a
                inc     de
                ld      a,(de)
                ld      c,$A6
                call    Write_YM2203_FM_Ch
                ld      a,b
                ld      c,$A2
                call    Write_YM2203_FM_Ch
                jr      loc_05B4

loc_0589:                                           ; XREF: $037B (branch)
                bit     3,(ix+$00)
                jr      nz,loc_054C
                call    Lookup_FM_NoteFreq
                ld      c,$AD
                call    Write_YM2203_FreqPair
                ld      a,(de)
                call    Lookup_FM_NoteFreq
                ld      c,$AE
                call    Write_YM2203_FreqPair
                inc     de
                ld      a,(de)
                call    Lookup_FM_NoteFreq
                ld      c,$AC
                call    Write_YM2203_FreqPair
                inc     de
                ld      a,(de)
                call    Lookup_FM_NoteFreq
                ld      c,$A6
                call    Write_YM2203_FreqPair
loc_05B4:                                           ; XREF: $0587 (jump)
                ld      c,$28
                ld      a,$02
                call    Write_YM2203_FM_Ch
                or      $F0
                call    Write_YM2203_FM_Ch
                inc     de
                jp      loc_03D5

; =============================================================================
; SUBROUTINE: Lookup_FM_NoteFreq ($05C4)
; Description: Looks up 16-bit YM2203 FM Block/F-Number in Tbl_FM_NoteFreqs ($0DBE) for note A + transpose (IX+$09); returns pointer in HL
; XREF: $058F (call), $0598 (call), $05A2 (call), $05AC (call)
; =============================================================================
Lookup_FM_NoteFreq:
                or      a
                jr      z,loc_05CA
                add     a,(ix+$09)
loc_05CA:                                           ; XREF: $05C5 (branch)
                ld      hl,Tbl_FM_NoteFreqs
                ld      c,a
                ld      b,$00
                add     hl,bc
                add     hl,bc
                ret

; =============================================================================
; SUBROUTINE: Write_YM2203_FreqPair ($05D3)
; Description: Writes YM2203 2-byte FM frequency register pair: high byte (HL+1) to reg C, then low byte (HL) to reg C-4
; XREF: $0594 (call), $059D (call), $05A7 (call), $05B1 (call)
; =============================================================================
Write_YM2203_FreqPair:
                inc     hl
                ld      a,(hl)
                call    Write_YM2203_FM_Ch
                dec     c
                dec     c
                dec     c
                dec     c
                dec     hl
                ld      a,(hl)
                call    Write_YM2203_FM_Ch
                ret

; =============================================================================
; SUBROUTINE: Dispatch_SeqCommand ($05E2)
; Description: Dispatches sequence control opcode $C0..$D7 via JmpTbl_SeqCommands ($0FB1), pushing SeqCmd_AdvanceReturn ($05F5) as return address
; XREF: $0366 (branch)
; =============================================================================
Dispatch_SeqCommand:
                ld      hl,SeqCmd_AdvanceReturn
                push    hl
                and     $3F
                ld      hl,JmpTbl_SeqCommands
                ld      c,a
                ld      b,$00
                add     hl,bc
                add     hl,bc
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                jp      (hl)

; =============================================================================
; SUBROUTINE: SeqCmd_AdvanceReturn ($05F5)
; Description: Common return epilogue for sequencer command handlers: increments stream pointer DE and jumps back to Fetch_SeqEvent ($0363)
; XREF: $05E2 (ref)
; =============================================================================
SeqCmd_AdvanceReturn:
                inc     de
                jp      loc_0363

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C1 ($05F9) [Opcodes: $C1]
; -----------------------------------------------------------------------------
SeqCmd_C1:
                ld      a,(de)
                ld      (ix+$02),a
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C2_D7 ($05FE) [Opcodes: $C2, $D7]
; -----------------------------------------------------------------------------
SeqCmd_C2_D7:
                ld      a,(de)
                ld      (ix+$0D),a
                ld      a,(ix+$01)
                bit     4,a
                jr      nz,loc_060E
                bit     6,a
                jr      nz,loc_0619
                ret

loc_060E:                                           ; XREF: $0607 (branch)
                inc     de
                ld      a,(ix+$0D)
                ld      ($C480),a
                ld      ($C481),a
                ret

loc_0619:                                           ; XREF: $060B (branch)
                and     $07
                ld      hl,Tbl_LoopStackBases
                ld      b,$00
                ld      c,a
                add     hl,bc
                add     hl,bc
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                ld      a,(ix+$0D)
                ld      (hl),a
                inc     hl
                inc     de
                ld      a,(de)
                ld      (hl),a
                ret

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_LoopStackBases ($0630..$063B, 12 bytes)
; 6-entry pointer table to per-channel sequence loop stacks in RAM ($C490..$C4E0)
; XREF: $061B (ref)
; -----------------------------------------------------------------------------
Tbl_LoopStackBases:
                dw      $C490, $C4E0, $C4A0, $C4B0, $C4C0, $C4D0

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C5 ($063C) [Opcodes: $C5]
; -----------------------------------------------------------------------------
SeqCmd_C5:
                set     1,(ix+$00)
                ld      a,(RAM_SSG_MixerShadow)
                and     $DF
                or      $04
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG_Ch
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_D4 ($0651) [Opcodes: $D4]
; -----------------------------------------------------------------------------
SeqCmd_D4:
                res     1,(ix+$00)
                ld      a,(RAM_SSG_MixerShadow)
                and     $FB
                or      $20
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG_Ch
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C6 ($0666) [Opcodes: $C6]
; -----------------------------------------------------------------------------
SeqCmd_C6:
                ld      a,(de)
                ld      (ix+$0C),a
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C7 ($066B) [Opcodes: $C7]
; -----------------------------------------------------------------------------
SeqCmd_C7:
                ld      a,(de)
                ld      (ix+$0B),a
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C8 ($0670) [Opcodes: $C8]
; -----------------------------------------------------------------------------
SeqCmd_C8:
                ld      a,(de)
                ld      c,a
                inc     de
                ld      a,(de)
                ld      b,a
                push    bc
                push    ix
                pop     hl
                dec     (ix+$0A)
                ld      c,(ix+$0A)
                dec     (ix+$0A)
                ld      b,$00
                add     hl,bc
                ld      (hl),d
                dec     hl
                ld      (hl),e
                pop     de
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C9 ($068B) [Opcodes: $C9]
; -----------------------------------------------------------------------------
SeqCmd_C9:
                push    ix
                pop     hl
                ld      c,(ix+$0A)
                ld      b,$00
                add     hl,bc
                ld      e,(hl)
                inc     hl
                ld      d,(hl)
                inc     (ix+$0A)
                inc     (ix+$0A)
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_CA ($069E) [Opcodes: $CA]
; -----------------------------------------------------------------------------
SeqCmd_CA:
                ex      de,hl
                ld      e,(hl)
                inc     hl
                ld      d,(hl)
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_CB ($06A4) [Opcodes: $CB]
; -----------------------------------------------------------------------------
SeqCmd_CB:
                ld      a,(de)
                add     a,(ix+$09)
                ld      (ix+$09),a
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_CC ($06AC) [Opcodes: $CC]
; -----------------------------------------------------------------------------
SeqCmd_CC:
                ld      a,(de)
                inc     de
                add     a,$18
                ld      c,a
                ld      b,$00
                push    ix
                pop     hl
                add     hl,bc
                ld      a,(hl)
                or      a
                jr      nz,loc_06BD
                ld      a,(de)
                ld      (hl),a
loc_06BD:                                           ; XREF: $06B9 (branch)
                inc     de
                dec     (hl)
                jp      nz,SeqCmd_CA
                inc     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_CD ($06C4) [Opcodes: $CD]
; -----------------------------------------------------------------------------
SeqCmd_CD:
                set     5,(ix+$00)
; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C0_C3_D1 ($06C8) [Opcodes: $C0, $C3, $D1, $D2]
; -----------------------------------------------------------------------------
SeqCmd_C0_C3_D1:
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_CE ($06CA) [Opcodes: $CE]
; -----------------------------------------------------------------------------
SeqCmd_CE:
                res     5,(ix+$00)
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_CF ($06D0) [Opcodes: $CF]
; -----------------------------------------------------------------------------
SeqCmd_CF:
                set     3,(ix+$00)
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_D0 ($06D6) [Opcodes: $D0]
; -----------------------------------------------------------------------------
SeqCmd_D0:
                res     3,(ix+$00)
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_D5 ($06DC) [Opcodes: $D5]
; -----------------------------------------------------------------------------
SeqCmd_D5:
                set     0,(ix+$00)
                ld      a,(RAM_YM_ModeShadow)
                and     $3F
                or      $40
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM_Ch
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_D6 ($06F1) [Opcodes: $D6]
; -----------------------------------------------------------------------------
SeqCmd_D6:
                res     0,(ix+$00)
                ld      a,(RAM_YM_ModeShadow)
                and     $3F
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM_Ch
                dec     de
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_C4 ($0704) [Opcodes: $C4]
; -----------------------------------------------------------------------------
SeqCmd_C4:
                push    ix
                pop     hl
                ld      bc,RAM_ChSlots_SFX
                or      a
                sbc     hl,bc
                jr      nc,loc_0758
loc_070F:                                           ; XREF: $0765 (branch)
                ld      a,(ix+$01)
                bit     7,a
                jr      z,loc_0736
                cp      $82
                jr      nz,loc_0727
                ld      a,(RAM_YM_ModeShadow)
                and     $3F
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM
loc_0727:                                           ; XREF: $0718 (branch)
                ld      a,(ix+$01)
                and     $03
                ld      hl,Tbl_YM2203_OpRegsA
                ld      b,a
                call    Write_YM2203_RegStream
                jp      loc_081B

loc_0736:                                           ; XREF: $0714 (branch)
                cp      $22
                jr      nz,loc_0749
                ld      a,(RAM_SSG_MixerShadow)
                and     $F8
                or      $38
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG
loc_0749:                                           ; XREF: $0738 (branch)
                ld      a,(ix+$01)
                and     $03
                add     a,$08
                ld      c,a
                xor     a
                call    Write_YM2203_SSG
                jp      loc_081B

loc_0758:                                           ; XREF: $070D (branch)
                push    ix
                pop     iy
                ld      bc,$FE60
                add     iy,bc
                bit     7,(iy+$01)
                jr      z,loc_070F
                res     2,(iy+$00)
                bit     7,(iy+$01)
                jr      z,loc_07E0
                ld      a,(iy+$01)
                and     $03
                ld      b,a
                ld      hl,Tbl_YM2203_OpRegsB
                call    Write_YM2203_RegStream
                ld      a,b
                ld      c,$28
                call    Write_YM2203_FM
                ld      b,$00
loc_0785:                                           ; XREF: $0785 (branch)
                djnz    loc_0785
                ld      b,$00
loc_0789:                                           ; XREF: $0789 (branch)
                djnz    loc_0789
                push    ix
                push    iy
                pop     ix
                ld      a,(iy+$0C)
                or      a
                jr      z,loc_07A3
                call    Lookup_VolEnvPtr
                ld      a,(iy+$01)
                and     $03
                ld      b,a
                call    Write_YM2203_RegStream
loc_07A3:                                           ; XREF: $0795 (branch)
                pop     ix
                ld      a,b
                cp      $02
                jp      nz,loc_081B
                bit     0,(ix+$00)
                jr      z,loc_07C8
                bit     0,(iy+$00)
                jp      nz,loc_081B
                ld      a,(RAM_YM_ModeShadow)
                and     $3F
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM
                jp      loc_081B

loc_07C8:                                           ; XREF: $07AF (branch)
                bit     0,(iy+$00)
                jp      z,loc_081B
                ld      a,(RAM_YM_ModeShadow)
                and     $3F
                or      $40
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM
                jr      loc_081B

loc_07E0:                                           ; XREF: $076F (branch)
                ld      a,(iy+$01)
                cp      $22
                jr      nz,loc_081B
                bit     1,(ix+$00)
                jr      z,loc_0804
                bit     1,(iy+$00)
                jr      nz,loc_081B
                ld      a,(RAM_SSG_MixerShadow)
                and     $F8
                or      $38
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG
                jr      loc_081B

loc_0804:                                           ; XREF: $07EB (branch)
                bit     1,(iy+$00)
                jr      z,loc_081B
                ld      a,(RAM_SSG_MixerShadow)
                and     $DF
                or      $04
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG
                jr      loc_081B

loc_081B:                                           ; XREF: $0733 (jump), $0755 (jump), $07A8 (branch), $07B5 (branch), $07C5 (jump), $07CC (branch), ... (+6 more)
                ld      (ix+$00),$00
                pop     hl
                pop     hl
                ret

; -----------------------------------------------------------------------------
; Sequencer Command Handler: SeqCmd_D3 ($0822) [Opcodes: $D3]
; -----------------------------------------------------------------------------
SeqCmd_D3:
                ld      a,(de)
                ld      (ix+$0C),a
                or      a
                ret     z
                call    Lookup_VolEnvPtr
                ld      a,(ix+$01)
                and     $03
                ld      b,a
                call    Write_YM2203_RegStream
                ret

; =============================================================================
; SUBROUTINE: Stop_AllSound ($0835)
; Description: Clears all 19 channel state slots ($C020..$C27F) and falls through to Silence_YM2203
; XREF: $0899 (call), $08DD (call), $08EB (call), $08F9 (call), $0907 (call), $0922 (call), ... (+10 more)
; =============================================================================
Stop_AllSound:
                ld      hl,RAM_ChSlots_BGM          ; Zero all 19 channel slots ($C020..$C27F, 608 bytes)
                ld      de,$C021
                ld      bc,$025F
                ld      (hl),$00
                ldir
; =============================================================================
; SUBROUTINE: Silence_YM2203 ($0842)
; Description: Resets YM2203 CH3 mode, keys off and mutes all FM channels via Tbl_YM2203_Silence ($0F86), disables SSG outputs, and zeroes SSG volumes (regs $08..$0A)
; XREF: $0037 (call)
; =============================================================================
Silence_YM2203:
                ld      a,(RAM_YM_ModeShadow)       ; Clear YM2203 CH3 special mode bits in reg $27
                and     $3F
                ld      (RAM_YM_ModeShadow),a
                ld      c,$27
                call    Write_YM2203_FM
                ld      b,$00
                ld      hl,Tbl_YM2203_Silence       ; Stream YM2203 key-off & mute table ($0F86)
                call    Write_YM2203_RegStream
                ld      a,(RAM_SSG_MixerShadow)     ; Disable SSG tone/noise outputs in reg $07
                and     $F8
                or      $38
                ld      (RAM_SSG_MixerShadow),a
                ld      c,$07
                call    Write_YM2203_SSG
                xor     a                           ; Zero SSG channel A/B/C volumes (regs $08, $09, $0A)
                ld      c,$08
                ld      b,$03
loc_086B:                                           ; XREF: $086F (branch)
                call    Write_YM2203_SSG
                inc     c
                djnz    loc_086B
                ret

; =============================================================================
; SUBROUTINE: Process_SoundCommand ($0872)
; Description: Checks RAM_PendingCmd ($C400): $80=idle, $00/$FF=Stop_AllSound, $81..$FE=dispatches via JmpTbl_SoundCommands ($0FE1) and resets latch to $80
; XREF: $0029 (call), $0081 (jump)
; =============================================================================
Process_SoundCommand:
                ld      a,(RAM_PendingCmd)          ; Load pending sound command from RAM_PendingCmd ($C400)
                or      a                           ; Command $00 or $FF -> Stop_AllSound
                jr      z,loc_0899
                cp      $FF
                jr      z,loc_0899
                cp      $80                         ; Command $80 -> idle (nothing to do)
                ret     z
                jr      c,loc_089C                  ; Command < $80 -> ignore and reset latch to $80
                cp      $FF
                jr      nc,loc_089C
                sub     $81                         ; Index = Command - $81 (0..125)
                ld      b,$00
                ld      c,a
                ld      a,$80                       ; Acknowledge command by resetting RAM_PendingCmd to $80
                ld      (RAM_PendingCmd),a
                ld      hl,JmpTbl_SoundCommands     ; Look up handler in JmpTbl_SoundCommands ($0FE1) and jump
                add     hl,bc
                add     hl,bc
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                jp      (hl)

loc_0899:                                           ; XREF: $0876 (branch), $087A (branch)
                call    Stop_AllSound
loc_089C:                                           ; XREF: $087F (branch), $0883 (branch)
                ld      a,$80
                ld      (RAM_PendingCmd),a
                ret

; -----------------------------------------------------------------------------
; Sound Command $81: Trigger Sega PCM voice PCM_Sample_07 + set auto-follow-up timer ($0198 -> Cmd $82)
; XREF: $0FE1 (cmd $81)
; -----------------------------------------------------------------------------
Cmd_81_Handler:
                ld      hl,$0198
                ld      (RAM_AutoCmdTimer),hl
                ld      iy,PCM_Sample_07
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $82: Trigger Sega PCM voice PCM_Sample_08
; XREF: $0FE3 (cmd $82)
; -----------------------------------------------------------------------------
Cmd_82_Handler:
                ld      iy,PCM_Sample_08
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $83, $84, $85: No-op (unused)
; XREF: $0FE5 (cmd $83), $0FE7 (cmd $84), $0FE9 (cmd $85)
; -----------------------------------------------------------------------------
Cmd_83_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $86: Trigger Sega PCM voice PCM_Sample_06
; XREF: $0FEB (cmd $86)
; -----------------------------------------------------------------------------
Cmd_86_Handler:
                ld      iy,PCM_Sample_06
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $87: Trigger Sega PCM voice PCM_Sample_10
; XREF: $0FED (cmd $87)
; -----------------------------------------------------------------------------
Cmd_87_Handler:
                ld      iy,PCM_Sample_10
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $88: No-op (unused)
; XREF: $0FEF (cmd $88)
; -----------------------------------------------------------------------------
Cmd_88_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $89: Trigger Sega PCM voice PCM_Sample_09
; XREF: $0FF1 (cmd $89)
; -----------------------------------------------------------------------------
Cmd_89_Handler:
                ld      iy,PCM_Sample_09
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $8A, $8B, $8C, $8D, $8E, $8F, $90, $91, $92, $93, $94, $95, $96, $97, $98, $99, $9A, $9B, $9C, $9D, $9E, $9F: No-op (unused)
; XREF: $0FF3 (cmd $8A), $0FF5 (cmd $8B), $0FF7 (cmd $8C), $0FF9 (cmd $8D), $0FFB (cmd $8E), $0FFD (cmd $8F), ... (+16 more)
; -----------------------------------------------------------------------------
Cmd_8A_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $A0: Trigger Sega PCM voice PCM_Sample_00
; XREF: $101F (cmd $A0)
; -----------------------------------------------------------------------------
Cmd_A0_Handler:
                ld      iy,PCM_Sample_00
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $A1: No-op (unused)
; XREF: $1021 (cmd $A1)
; -----------------------------------------------------------------------------
Cmd_A1_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $A2: Trigger Sega PCM voice PCM_Sample_00
; XREF: $1023 (cmd $A2)
; -----------------------------------------------------------------------------
Cmd_A2_Handler:
                ld      iy,PCM_Sample_00
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $A3: Stop all sound and start BGM SoundBank_01
; XREF: $1025 (cmd $A3)
; -----------------------------------------------------------------------------
Cmd_A3_Handler:
                call    Stop_AllSound
                ld      a,$01
                ld      hl,SoundBank_01
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $A4: Stop all sound and start BGM SoundBank_02
; XREF: $1027 (cmd $A4)
; -----------------------------------------------------------------------------
Cmd_A4_Handler:
                call    Stop_AllSound
                ld      a,$02
                ld      hl,SoundBank_02
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $A5: Stop all sound and start BGM SoundBank_03
; XREF: $1029 (cmd $A5)
; -----------------------------------------------------------------------------
Cmd_A5_Handler:
                call    Stop_AllSound
                ld      a,$03
                ld      hl,SoundBank_03
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $A6: Stop all sound and start BGM SoundBank_04
; XREF: $102B (cmd $A6)
; -----------------------------------------------------------------------------
Cmd_A6_Handler:
                call    Stop_AllSound
                ld      a,$04
                ld      hl,SoundBank_04
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $A7: Start SFX/Track SoundBank_05 on channel RAM $C200
; XREF: $102D (cmd $A7)
; -----------------------------------------------------------------------------
Cmd_A7_Handler:
                ld      a,$05
                ld      hl,SoundBank_05
                ld      de,$C200
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $A8: No-op (unused)
; XREF: $102F (cmd $A8)
; -----------------------------------------------------------------------------
Cmd_A8_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $A9: No-op (unused)
; XREF: $1031 (cmd $A9)
; -----------------------------------------------------------------------------
Cmd_A9_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $AA: Stop all sound and start BGM SoundBank_07
; XREF: $1033 (cmd $AA)
; -----------------------------------------------------------------------------
Cmd_AA_Handler:
                call    Stop_AllSound
                ld      a,$07
                ld      hl,SoundBank_07
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $AB: Stop all sound and start BGM SoundBank_08
; XREF: $1035 (cmd $AB)
; -----------------------------------------------------------------------------
Cmd_AB_Handler:
                call    Stop_AllSound
                ld      a,$08
                ld      hl,SoundBank_08
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $AC: No-op (unused)
; XREF: $1037 (cmd $AC)
; -----------------------------------------------------------------------------
Cmd_AC_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $AD: Stop all sound and start BGM SoundBank_09
; XREF: $1039 (cmd $AD)
; -----------------------------------------------------------------------------
Cmd_AD_Handler:
                call    Stop_AllSound
                ld      a,$09
                ld      hl,SoundBank_09
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $AE: Stop all sound and start BGM SoundBank_0A
; XREF: $103B (cmd $AE)
; -----------------------------------------------------------------------------
Cmd_AE_Handler:
                call    Stop_AllSound
                ld      a,$0A
                ld      hl,SoundBank_0A
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $AF: Stop all sound and start BGM SoundBank_0B
; XREF: $103D (cmd $AF)
; -----------------------------------------------------------------------------
Cmd_AF_Handler:
                call    Stop_AllSound
                ld      a,$0B
                ld      hl,SoundBank_0B
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B0: Stop all sound and start BGM SoundBank_0C
; XREF: $103F (cmd $B0)
; -----------------------------------------------------------------------------
Cmd_B0_Handler:
                call    Stop_AllSound
                ld      a,$0C
                ld      hl,SoundBank_0C
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B1: Stop all sound and start BGM SoundBank_0D
; XREF: $1041 (cmd $B1)
; -----------------------------------------------------------------------------
Cmd_B1_Handler:
                call    Stop_AllSound
                ld      a,$0D
                ld      hl,SoundBank_0D
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B2: Stop all sound and start BGM SoundBank_0E
; XREF: $1043 (cmd $B2)
; -----------------------------------------------------------------------------
Cmd_B2_Handler:
                call    Stop_AllSound
                ld      a,$0E
                ld      hl,SoundBank_0E
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B3: Start SFX/Track SoundBank_0F on channel RAM $C240
; XREF: $1045 (cmd $B3)
; -----------------------------------------------------------------------------
Cmd_B3_Handler:
                ld      a,$0F
                ld      hl,SoundBank_0F
                ld      de,$C240
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B4: Trigger Sega PCM voice PCM_Sample_04
; XREF: $1047 (cmd $B4)
; -----------------------------------------------------------------------------
Cmd_B4_Handler:
                ld      iy,PCM_Sample_04
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $B5: Trigger Sega PCM voice PCM_Sample_05
; XREF: $1049 (cmd $B5)
; -----------------------------------------------------------------------------
Cmd_B5_Handler:
                ld      iy,PCM_Sample_05
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $B6: Trigger Sega PCM voice PCM_Sample_03
; XREF: $104B (cmd $B6)
; -----------------------------------------------------------------------------
Cmd_B6_Handler:
                ld      iy,PCM_Sample_03
                jp      Trigger_SegaPCM_Voice

; -----------------------------------------------------------------------------
; Sound Command $B7: Stop all sound and start BGM SoundBank_10
; XREF: $104D (cmd $B7)
; -----------------------------------------------------------------------------
Cmd_B7_Handler:
                call    Stop_AllSound
                ld      a,$10
                ld      hl,SoundBank_10
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B8: Stop all sound and start BGM SoundBank_11
; XREF: $104F (cmd $B8)
; -----------------------------------------------------------------------------
Cmd_B8_Handler:
                call    Stop_AllSound
                ld      a,$11
                ld      hl,SoundBank_11
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $B9: Stop all sound and start BGM SoundBank_12
; XREF: $1051 (cmd $B9)
; -----------------------------------------------------------------------------
Cmd_B9_Handler:
                call    Stop_AllSound
                ld      a,$12
                ld      hl,SoundBank_12
                ld      de,RAM_ChSlots_BGM
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $BA, $BB, $BC, $BD: No-op (unused)
; XREF: $1053 (cmd $BA), $1055 (cmd $BB), $1057 (cmd $BC), $1059 (cmd $BD)
; -----------------------------------------------------------------------------
Cmd_BA_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $BE: Start SFX/Track SoundBank_13 on channel RAM $C1C0
; XREF: $105B (cmd $BE)
; -----------------------------------------------------------------------------
Cmd_BE_Handler:
                ld      a,$13
                ld      hl,SoundBank_13
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $BF: Start SFX/Track SoundBank_14 on channel RAM $C1C0
; XREF: $105D (cmd $BF)
; -----------------------------------------------------------------------------
Cmd_BF_Handler:
                ld      a,$14
                ld      hl,SoundBank_14
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C0, $C1: Start SFX/Track SoundBank_16 on channel RAM $C1C0
; XREF: $105F (cmd $C0), $1061 (cmd $C1)
; -----------------------------------------------------------------------------
Cmd_C0_Handler:
                ld      a,$16
                ld      hl,SoundBank_16
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C2, $C3, $C4: Start SFX/Track SoundBank_19 on channel RAM $C1C0
; XREF: $1063 (cmd $C2), $1065 (cmd $C3), $1067 (cmd $C4)
; -----------------------------------------------------------------------------
Cmd_C2_Handler:
                ld      a,$19
                ld      hl,SoundBank_19
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C5: Start SFX/Track SoundBank_1A on channel RAM $C1C0
; XREF: $1069 (cmd $C5)
; -----------------------------------------------------------------------------
Cmd_C5_Handler:
                ld      a,$1A
                ld      hl,SoundBank_1A
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C6: Start SFX/Track SoundBank_1B on channel RAM $C1C0
; XREF: $106B (cmd $C6)
; -----------------------------------------------------------------------------
Cmd_C6_Handler:
                ld      a,$1B
                ld      hl,SoundBank_1B
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C7: Start SFX/Track SoundBank_1C on channel RAM $C1C0
; XREF: $106D (cmd $C7)
; -----------------------------------------------------------------------------
Cmd_C7_Handler:
                ld      a,$1C
                ld      hl,SoundBank_1C
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C8: Start SFX/Track SoundBank_1D on channel RAM $C1C0
; XREF: $106F (cmd $C8)
; -----------------------------------------------------------------------------
Cmd_C8_Handler:
                ld      a,$1D
                ld      hl,SoundBank_1D
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $C9: Start SFX/Track SoundBank_1E on channel RAM $C1C0
; XREF: $1071 (cmd $C9)
; -----------------------------------------------------------------------------
Cmd_C9_Handler:
                ld      a,$1E
                ld      hl,SoundBank_1E
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $CA: Start SFX/Track SoundBank_1F on channel RAM $C1C0
; XREF: $1073 (cmd $CA)
; -----------------------------------------------------------------------------
Cmd_CA_Handler:
                ld      a,$1F
                ld      hl,SoundBank_1F
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $CB: Start SFX/Track SoundBank_20 on channel RAM $C1C0
; XREF: $1075 (cmd $CB)
; -----------------------------------------------------------------------------
Cmd_CB_Handler:
                ld      a,$20
                ld      hl,SoundBank_20
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $CC: No-op (unused)
; XREF: $1077 (cmd $CC)
; -----------------------------------------------------------------------------
Cmd_CC_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $CD: Start SFX/Track SoundBank_21 on channel RAM $C1C0
; XREF: $1079 (cmd $CD)
; -----------------------------------------------------------------------------
Cmd_CD_Handler:
                ld      a,$21
                ld      hl,SoundBank_21
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $CE: Start SFX/Track SoundBank_22 on channel RAM $C1C0
; XREF: $107B (cmd $CE)
; -----------------------------------------------------------------------------
Cmd_CE_Handler:
                ld      a,$22
                ld      hl,SoundBank_22
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $CF: Start SFX/Track SoundBank_23 on channel RAM $C1C0
; XREF: $107D (cmd $CF)
; -----------------------------------------------------------------------------
Cmd_CF_Handler:
                ld      a,$23
                ld      hl,SoundBank_23
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D0: Start SFX/Track SoundBank_24 on channel RAM $C1C0
; XREF: $107F (cmd $D0)
; -----------------------------------------------------------------------------
Cmd_D0_Handler:
                ld      a,$24
                ld      hl,SoundBank_24
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D1: Start SFX/Track SoundBank_25 on channel RAM $C1C0
; XREF: $1081 (cmd $D1)
; -----------------------------------------------------------------------------
Cmd_D1_Handler:
                ld      a,$25
                ld      hl,SoundBank_25
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D2, $D3: No-op (unused)
; XREF: $1083 (cmd $D2), $1085 (cmd $D3)
; -----------------------------------------------------------------------------
Cmd_D2_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $D4: Start SFX/Track SoundBank_26 on channel RAM $C1C0
; XREF: $1087 (cmd $D4)
; -----------------------------------------------------------------------------
Cmd_D4_Handler:
                ld      a,$26
                ld      hl,SoundBank_26
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D5: Start SFX/Track SoundBank_27 on channel RAM $C1C0
; XREF: $1089 (cmd $D5)
; -----------------------------------------------------------------------------
Cmd_D5_Handler:
                ld      a,$27
                ld      hl,SoundBank_27
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D6: Start SFX/Track SoundBank_28 on channel RAM $C1C0
; XREF: $108B (cmd $D6)
; -----------------------------------------------------------------------------
Cmd_D6_Handler:
                ld      a,$28
                ld      hl,SoundBank_28
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D7: Start SFX/Track SoundBank_29 on channel RAM $C1C0
; XREF: $108D (cmd $D7)
; -----------------------------------------------------------------------------
Cmd_D7_Handler:
                ld      a,$29
                ld      hl,SoundBank_29
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D8: Start SFX/Track SoundBank_2A on channel RAM $C1C0
; XREF: $108F (cmd $D8)
; -----------------------------------------------------------------------------
Cmd_D8_Handler:
                ld      a,$2A
                ld      hl,SoundBank_2A
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $D9: Start SFX/Track SoundBank_2B on channel RAM $C1C0
; XREF: $1091 (cmd $D9)
; -----------------------------------------------------------------------------
Cmd_D9_Handler:
                ld      a,$2B
                ld      hl,SoundBank_2B
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $DA: Start SFX/Track SoundBank_2C on channel RAM $C1C0
; XREF: $1093 (cmd $DA)
; -----------------------------------------------------------------------------
Cmd_DA_Handler:
                ld      a,$2C
                ld      hl,SoundBank_2C
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $DB: Start SFX/Track SoundBank_2D on channel RAM $C1C0
; XREF: $1095 (cmd $DB)
; -----------------------------------------------------------------------------
Cmd_DB_Handler:
                ld      a,$2D
                ld      hl,SoundBank_2D
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $DC: Start SFX/Track SoundBank_2E on channel RAM $C1C0
; XREF: $1097 (cmd $DC)
; -----------------------------------------------------------------------------
Cmd_DC_Handler:
                ld      a,$2E
                ld      hl,SoundBank_2E
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $DD: Start SFX/Track SoundBank_2F on channel RAM $C1C0
; XREF: $1099 (cmd $DD)
; -----------------------------------------------------------------------------
Cmd_DD_Handler:
                ld      a,$2F
                ld      hl,SoundBank_2F
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $DE: Start SFX/Track SoundBank_30 on channel RAM $C1C0
; XREF: $109B (cmd $DE)
; -----------------------------------------------------------------------------
Cmd_DE_Handler:
                ld      a,$30
                ld      hl,SoundBank_30
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $DF: Start SFX/Track SoundBank_31 on channel RAM $C1C0
; XREF: $109D (cmd $DF)
; -----------------------------------------------------------------------------
Cmd_DF_Handler:
                ld      a,$31
                ld      hl,SoundBank_31
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E0: Start SFX/Track SoundBank_32 on channel RAM $C1C0
; XREF: $109F (cmd $E0)
; -----------------------------------------------------------------------------
Cmd_E0_Handler:
                ld      a,$32
                ld      hl,SoundBank_32
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E1: No-op (unused)
; XREF: $10A1 (cmd $E1)
; -----------------------------------------------------------------------------
Cmd_E1_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $E2, $E3: No-op (unused)
; XREF: $10A3 (cmd $E2), $10A5 (cmd $E3)
; -----------------------------------------------------------------------------
Cmd_E2_Handler:
                ret

; -----------------------------------------------------------------------------
; Sound Command $E4: Start SFX/Track SoundBank_34 on channel RAM $C1C0
; XREF: $10A7 (cmd $E4)
; -----------------------------------------------------------------------------
Cmd_E4_Handler:
                ld      a,$34
                ld      hl,SoundBank_34
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E5: Start SFX/Track SoundBank_35 on channel RAM $C1C0
; XREF: $10A9 (cmd $E5)
; -----------------------------------------------------------------------------
Cmd_E5_Handler:
                ld      a,$35
                ld      hl,SoundBank_35
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E6: Start SFX/Track SoundBank_36 on channel RAM $C1C0
; XREF: $10AB (cmd $E6)
; -----------------------------------------------------------------------------
Cmd_E6_Handler:
                ld      a,$36
                ld      hl,SoundBank_36
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E7: Start SFX/Track SoundBank_37 on channel RAM $C1C0
; XREF: $10AD (cmd $E7)
; -----------------------------------------------------------------------------
Cmd_E7_Handler:
                ld      a,$37
                ld      hl,SoundBank_37
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E8: Start SFX/Track SoundBank_38 on channel RAM $C1C0
; XREF: $10AF (cmd $E8)
; -----------------------------------------------------------------------------
Cmd_E8_Handler:
                ld      a,$38
                ld      hl,SoundBank_38
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $E9: Start SFX/Track SoundBank_39 on channel RAM $C1C0
; XREF: $10B1 (cmd $E9)
; -----------------------------------------------------------------------------
Cmd_E9_Handler:
                ld      a,$39
                ld      hl,SoundBank_39
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $EA: Start SFX/Track SoundBank_3A on channel RAM $C1C0
; XREF: $10B3 (cmd $EA)
; -----------------------------------------------------------------------------
Cmd_EA_Handler:
                ld      a,$3A
                ld      hl,SoundBank_3A
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $EB: Start SFX/Track SoundBank_3B on channel RAM $C1C0
; XREF: $10B5 (cmd $EB)
; -----------------------------------------------------------------------------
Cmd_EB_Handler:
                ld      a,$3B
                ld      hl,SoundBank_3B
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $EC: Start SFX/Track SoundBank_3C on channel RAM $C1C0
; XREF: $10B7 (cmd $EC)
; -----------------------------------------------------------------------------
Cmd_EC_Handler:
                ld      a,$3C
                ld      hl,SoundBank_3C
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $ED: Start SFX/Track SoundBank_3D on channel RAM $C1C0
; XREF: $10B9 (cmd $ED)
; -----------------------------------------------------------------------------
Cmd_ED_Handler:
                ld      a,$3D
                ld      hl,SoundBank_3D
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $EE: Start SFX/Track SoundBank_3E on channel RAM $C1C0
; XREF: $10BB (cmd $EE)
; -----------------------------------------------------------------------------
Cmd_EE_Handler:
                ld      a,$3E
                ld      hl,SoundBank_3E
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $EF: Start SFX/Track SoundBank_3F on channel RAM $C1C0
; XREF: $10BD (cmd $EF)
; -----------------------------------------------------------------------------
Cmd_EF_Handler:
                ld      a,$3F
                ld      hl,SoundBank_3F
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F0: Start SFX/Track SoundBank_40 on channel RAM $C1C0
; XREF: $10BF (cmd $F0)
; -----------------------------------------------------------------------------
Cmd_F0_Handler:
                ld      a,$40
                ld      hl,SoundBank_40
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F1: Start SFX/Track SoundBank_41 on channel RAM $C1C0
; XREF: $10C1 (cmd $F1)
; -----------------------------------------------------------------------------
Cmd_F1_Handler:
                ld      a,$41
                ld      hl,SoundBank_41
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F2: Start SFX/Track SoundBank_42 on channel RAM $C1C0
; XREF: $10C3 (cmd $F2)
; -----------------------------------------------------------------------------
Cmd_F2_Handler:
                ld      a,$42
                ld      hl,SoundBank_42
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F3: Start SFX/Track SoundBank_43 on channel RAM $C1C0
; XREF: $10C5 (cmd $F3)
; -----------------------------------------------------------------------------
Cmd_F3_Handler:
                ld      a,$43
                ld      hl,SoundBank_43
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F4: Start SFX/Track SoundBank_44 on channel RAM $C1C0
; XREF: $10C7 (cmd $F4)
; -----------------------------------------------------------------------------
Cmd_F4_Handler:
                ld      a,$44
                ld      hl,SoundBank_44
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F5: Start SFX/Track SoundBank_45 on channel RAM $C1C0
; XREF: $10C9 (cmd $F5)
; -----------------------------------------------------------------------------
Cmd_F5_Handler:
                ld      a,$45
                ld      hl,SoundBank_45
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F6: Start SFX/Track SoundBank_46 on channel RAM $C1C0
; XREF: $10CB (cmd $F6)
; -----------------------------------------------------------------------------
Cmd_F6_Handler:
                ld      a,$46
                ld      hl,SoundBank_46
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F7: Start SFX/Track SoundBank_47 on channel RAM $C1C0
; XREF: $10CD (cmd $F7)
; -----------------------------------------------------------------------------
Cmd_F7_Handler:
                ld      a,$47
                ld      hl,SoundBank_47
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F8: Start SFX/Track SoundBank_48 on channel RAM $C1C0
; XREF: $10CF (cmd $F8)
; -----------------------------------------------------------------------------
Cmd_F8_Handler:
                ld      a,$48
                ld      hl,SoundBank_48
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $F9: Start SFX/Track SoundBank_49 on channel RAM $C1C0
; XREF: $10D1 (cmd $F9)
; -----------------------------------------------------------------------------
Cmd_F9_Handler:
                ld      a,$49
                ld      hl,SoundBank_49
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $FA: Start SFX/Track SoundBank_4A on channel RAM $C1C0
; XREF: $10D3 (cmd $FA)
; -----------------------------------------------------------------------------
Cmd_FA_Handler:
                ld      a,$4A
                ld      hl,SoundBank_4A
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $FB: Start SFX/Track SoundBank_4B on channel RAM $C1C0
; XREF: $10D5 (cmd $FB)
; -----------------------------------------------------------------------------
Cmd_FB_Handler:
                ld      a,$4B
                ld      hl,SoundBank_4B
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $FC: Start SFX/Track SoundBank_4C on channel RAM $C1C0
; XREF: $10D7 (cmd $FC)
; -----------------------------------------------------------------------------
Cmd_FC_Handler:
                ld      a,$4C
                ld      hl,SoundBank_4C
                ld      de,RAM_ChSlots_SFX
                jp      Load_SoundSequence

; -----------------------------------------------------------------------------
; Sound Command $FD, $FE: No-op (unused)
; XREF: $10D9 (cmd $FD), $10DB (cmd $FE)
; -----------------------------------------------------------------------------
Cmd_FD_Handler:
                ret

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_SongBankPtrs ($0C35..$0CCF, 155 bytes)
; Master Sound Bank Pointer Table (count byte + 77 x 16-bit pointers to BGM/SFX bank headers)
; XREF: $0DA3 (ref)
; -----------------------------------------------------------------------------
Tbl_SongBankPtrs:
                db      $0D                             ; Header byte / BGM bank count
                dw      Reset_Entry             ; Bank $00 ($0000)
                dw      SoundBank_01            ; Bank $01 ($1179)
                dw      SoundBank_02            ; Bank $02 ($1523)
                dw      SoundBank_03            ; Bank $03 ($355A)
                dw      SoundBank_04            ; Bank $04 ($3998)
                dw      SoundBank_05            ; Bank $05 ($431C)
                dw      Reset_Entry             ; Bank $06 ($0000)
                dw      SoundBank_07            ; Bank $07 ($17C5)
                dw      SoundBank_08            ; Bank $08 ($1A73)
                dw      SoundBank_09            ; Bank $09 ($20EA)
                dw      SoundBank_0A            ; Bank $0A ($21B7)
                dw      SoundBank_0B            ; Bank $0B ($2284)
                dw      SoundBank_0C            ; Bank $0C ($2351)
                dw      SoundBank_0D            ; Bank $0D ($241E)
                dw      SoundBank_0E            ; Bank $0E ($1CAB)
                dw      SoundBank_0F            ; Bank $0F ($34CA)
                dw      SoundBank_10            ; Bank $10 ($4385)
                dw      SoundBank_11            ; Bank $11 ($4649)
                dw      SoundBank_12            ; Bank $12 ($4F8A)
                dw      SoundBank_13            ; Bank $13 ($53C1)
                dw      SoundBank_14            ; Bank $14 ($541D)
                dw      Reset_Entry             ; Bank $15 ($0000)
                dw      SoundBank_16            ; Bank $16 ($5484)
                dw      Reset_Entry             ; Bank $17 ($0000)
                dw      Reset_Entry             ; Bank $18 ($0000)
                dw      SoundBank_19            ; Bank $19 ($5588)
                dw      SoundBank_1A            ; Bank $1A ($55E7)
                dw      SoundBank_1B            ; Bank $1B ($5646)
                dw      SoundBank_1C            ; Bank $1C ($56A8)
                dw      SoundBank_1D            ; Bank $1D ($5708)
                dw      SoundBank_1E            ; Bank $1E ($5766)
                dw      SoundBank_1F            ; Bank $1F ($57CD)
                dw      SoundBank_20            ; Bank $20 ($5850)
                dw      SoundBank_21            ; Bank $21 ($5C08)
                dw      SoundBank_22            ; Bank $22 ($5CC6)
                dw      SoundBank_23            ; Bank $23 ($5D73)
                dw      SoundBank_24            ; Bank $24 ($5E05)
                dw      SoundBank_25            ; Bank $25 ($5E6B)
                dw      SoundBank_26            ; Bank $26 ($6033)
                dw      SoundBank_27            ; Bank $27 ($6099)
                dw      SoundBank_28            ; Bank $28 ($60FF)
                dw      SoundBank_29            ; Bank $29 ($6170)
                dw      SoundBank_2A            ; Bank $2A ($61E1)
                dw      SoundBank_2B            ; Bank $2B ($5F46)
                dw      SoundBank_2C            ; Bank $2C ($5FAC)
                dw      SoundBank_2D            ; Bank $2D ($58C4)
                dw      SoundBank_2E            ; Bank $2E ($5928)
                dw      SoundBank_2F            ; Bank $2F ($598D)
                dw      SoundBank_30            ; Bank $30 ($5A00)
                dw      SoundBank_31            ; Bank $31 ($5ABE)
                dw      SoundBank_32            ; Bank $32 ($5B3B)
                dw      Reset_Entry             ; Bank $33 ($0000)
                dw      SoundBank_34            ; Bank $34 ($6247)
                dw      SoundBank_35            ; Bank $35 ($6382)
                dw      SoundBank_36            ; Bank $36 ($67A0)
                dw      SoundBank_37            ; Bank $37 ($6B3D)
                dw      SoundBank_38            ; Bank $38 ($7ABA)
                dw      SoundBank_39            ; Bank $39 ($7B1E)
                dw      SoundBank_3A            ; Bank $3A ($7B84)
                dw      SoundBank_3B            ; Bank $3B ($6DE7)
                dw      SoundBank_3C            ; Bank $3C ($6E69)
                dw      SoundBank_3D            ; Bank $3D ($6F43)
                dw      SoundBank_3E            ; Bank $3E ($6FA8)
                dw      SoundBank_3F            ; Bank $3F ($7017)
                dw      SoundBank_40            ; Bank $40 ($7096)
                dw      SoundBank_41            ; Bank $41 ($7109)
                dw      SoundBank_42            ; Bank $42 ($71B5)
                dw      SoundBank_43            ; Bank $43 ($7236)
                dw      SoundBank_44            ; Bank $44 ($7384)
                dw      SoundBank_45            ; Bank $45 ($746F)
                dw      SoundBank_46            ; Bank $46 ($74D5)
                dw      SoundBank_47            ; Bank $47 ($7560)
                dw      SoundBank_48            ; Bank $48 ($7612)
                dw      SoundBank_49            ; Bank $49 ($776B)
                dw      SoundBank_4A            ; Bank $4A ($78C3)
                dw      SoundBank_4B            ; Bank $4B ($79D5)
                dw      SoundBank_4C            ; Bank $4C ($7A3D)

; =============================================================================
; SUBROUTINE: Load_SoundSequence ($0CD0)
; Description: Loads a BGM or SFX sequence bank: A=bank ID, HL=bank header ptr, DE=destination channel RAM base. Copies 14-byte channel init records into 32-byte slots
; XREF: $08E8 (jump), $08F6 (jump), $0904 (jump), $0912 (jump), $091D (jump), $092D (jump), ... (+65 more)
; =============================================================================
Load_SoundSequence:
                ld      (RAM_CurBankID),a           ; Save song/SFX bank ID to RAM_CurBankID ($C001)
                ld      a,(hl)                      ; HL = pointer to channel list (first entry of bank header)
                inc     hl
                ld      h,(hl)
                ld      l,a
                ld      b,(hl)                      ; B = number of channels in this sequence
                inc     hl
loc_0CD9:                                           ; XREF: $0CF3 (branch)
                push    bc
                ld      a,(hl)
                inc     hl
                push    hl
                ld      h,(hl)
                ld      l,a
                ld      bc,$000E                    ; Copy 14-byte channel init block into channel RAM (DE)
                ldir
                ld      a,(RAM_CurBankID)           ; Write bank ID to (IX+$0E), zero remaining 17 bytes ($0F..$1F)
                ld      (de),a
                inc     de
                xor     a
                ld      b,$11
loc_0CEC:                                           ; XREF: $0CEE (branch)
                ld      (de),a
                inc     de
                djnz    loc_0CEC
                pop     hl
                inc     hl
                pop     bc
                djnz    loc_0CD9
                ret

; =============================================================================
; SUBROUTINE: Mul_HL_by_A ($0CF6)
; Description: Unsigned 16x8-bit multiplication: HL = HL * A
; XREF: $01F8 (call), $029D (call), $03DB (call)
; =============================================================================
Mul_HL_by_A:
                push    de
                ld      de,Reset_Entry
                ex      de,hl
loc_0CFB:                                           ; XREF: $0D0B (jump)
                or      a
                jp      nz,loc_0D01
                pop     de
                ret

loc_0D01:                                           ; XREF: $0CFC (branch)
                srl     a
                jp      nc,loc_0D07
                add     hl,de
loc_0D07:                                           ; XREF: $0D03 (branch)
                sla     e
                rl      d
                jp      loc_0CFB

; =============================================================================
; SUBROUTINE: Div_HL_by_A ($0D0E)
; Description: Unsigned 16/8-bit division: HL = HL / A (quotient in HL, remainder in DE)
; XREF: $01FE (call), $02A3 (call)
; =============================================================================
Div_HL_by_A:
                push    hl
                push    de
                ex      de,hl
                ld      hl,Reset_Entry
                ld      c,a
                ld      b,$00
                ld      a,$10
loc_0D19:                                           ; XREF: $0D2C (branch)
                add     hl,hl
                ex      de,hl
                add     hl,hl
                ex      de,hl
                jp      nc,loc_0D21
                inc     hl
loc_0D21:                                           ; XREF: $0D1D (branch)
                or      a
                sbc     hl,bc
                inc     de
                jp      p,loc_0D2B
                add     hl,bc
                res     0,e
loc_0D2B:                                           ; XREF: $0D25 (branch)
                dec     a
                jp      nz,loc_0D19
                ex      de,hl
                pop     de
                pop     bc
                ret

; =============================================================================
; SUBROUTINE: Wait_YM2203_TimerB ($0D33)
; Description: Polls YM2203 status ($D000) bit 1 until Timer B overflows (driver tempo tick), then reloads Timer B ($26=$F2) and resets flag ($27)
; XREF: $0023 (call), $0D38 (branch)
; =============================================================================
Wait_YM2203_TimerB:
                ld      a,(YM2203_ADDR)             ; Poll YM2203 status ($D000) bit 1 until Timer B overflows
                bit     1,a
                jp      z,Wait_YM2203_TimerB
                ld      c,$2D                       ; Select YM2203 prescaler (reg $2D)
                call    Write_YM2203_FM
                ld      c,$26                       ; Reload Timer B period = $F2 (reg $26)
                ld      a,$F2
                call    Write_YM2203_FM
                ld      a,(RAM_YM_ModeShadow)       ; Reset & re-enable Timer B (reg $27 |= $2A)
                or      $2A
                ld      c,$27
                call    Write_YM2203_FM
                ret

; =============================================================================
; SUBROUTINE: Write_YM2203_FM_Ch ($0D52)
; Description: Writes YM2203 FM register C = data A unless channel (IX) is muted by an SFX overlay (bit 2 of IX+$00)
; XREF: $0107 (jump), $0173 (call), $017D (call), $018F (call), $0194 (jump), $054E (call), ... (+14 more)
; =============================================================================
Write_YM2203_FM_Ch:
                bit     2,(ix+$00)                  ; Abort YM2203 FM write if channel muted by SFX (bit 2 of IX+$00)
                ret     nz
; =============================================================================
; SUBROUTINE: Write_YM2203_FM ($0D57)
; Description: Waits for YM2203 Busy flag ($D000 bit 7) to clear, then writes register C to $D000 and data A to $D001
; XREF: $0053 (call), $0724 (call), $0780 (call), $07C2 (call), $07DB (call), $084C (call), ... (+3 more)
; =============================================================================
Write_YM2203_FM:
                push    af
loc_0D58:                                           ; XREF: $0D5D (branch)
                ld      a,(YM2203_ADDR)             ; Wait for YM2203 Busy flag ($D000 bit 7) == 0
                bit     7,a
                jp      nz,loc_0D58
                ld      a,c                         ; Write register index C to YM2203_ADDR, data A to YM2203_DATA
                ld      (YM2203_ADDR),a
                pop     af
                nop
                ld      (YM2203_DATA),a
                ret

; =============================================================================
; SUBROUTINE: Write_YM2203_SSG_Ch ($0D6A)
; Description: Writes YM2203 SSG register C = data A unless channel (IX) is muted by an SFX overlay (bit 2 of IX+$00)
; XREF: $0268 (call), $026F (call), $027D (call), $0287 (call), $064C (call), $0661 (call)
; =============================================================================
Write_YM2203_SSG_Ch:
                bit     2,(ix+$00)
                ret     nz
; =============================================================================
; SUBROUTINE: Write_YM2203_SSG ($0D6F)
; Description: Direct YM2203 write (no busy-wait): writes register C to $D000 and data A to $D001
; XREF: $0049 (call), $0746 (call), $0752 (call), $07FF (call), $0816 (call), $0863 (call), ... (+1 more)
; =============================================================================
Write_YM2203_SSG:
                push    af
                ld      a,c
                ld      (YM2203_ADDR),a
                pop     af
                ld      (YM2203_DATA),a
                ret

; =============================================================================
; SUBROUTINE: Write_YM2203_RegStream ($0D79)
; Description: Streams (reg, val) pairs from (HL) to YM2203 with channel register offset B ($02=end, $03=jump to 16-bit ptr)
; XREF: $003F (call), $0730 (call), $077A (call), $07A0 (call), $0831 (call), $0854 (call), ... (+2 more)
; =============================================================================
Write_YM2203_RegStream:
                ld      a,(hl)
                cp      $02
                ret     z
                cp      $03
                jp      z,loc_0D8D
                add     a,b
                ld      c,a
                inc     hl
                ld      a,(hl)
                call    Write_YM2203_FM_Ch
                inc     hl
                jp      Write_YM2203_RegStream

loc_0D8D:                                           ; XREF: $0D7F (branch)
                inc     hl
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                jp      Write_YM2203_RegStream

; =============================================================================
; SUBROUTINE: Lookup_VolEnvPtr ($0D95)
; Description: Looks up SSG/FM volume envelope pointer #A from current song bank (offset +6 in bank header) -> HL
; XREF: $0797 (call), $0828 (call)
; =============================================================================
Lookup_VolEnvPtr:
                ld      c,$06
                jr      loc_0D9F

; =============================================================================
; SUBROUTINE: Lookup_PitchEnvPtr ($0D99)
; Description: Looks up pitch/vibrato envelope pointer #A from current song bank (offset +4 in bank header) -> HL
; XREF: $0121 (call), $023C (call)
; =============================================================================
Lookup_PitchEnvPtr:
                ld      c,$04
                jr      loc_0D9F

; =============================================================================
; SUBROUTINE: Lookup_FMPatchPtr ($0D9D)
; Description: Looks up FM instrument patch pointer #A from current song bank (offset +2 in bank header) -> HL
; XREF: $0252 (call)
; =============================================================================
Lookup_FMPatchPtr:
                ld      c,$02
loc_0D9F:                                           ; XREF: $0D97 (jump), $0D9B (jump)
                ld      b,$00
                push    bc
                dec     a
                ld      hl,Tbl_SongBankPtrs
                inc     hl
                ld      c,(ix+$0E)
                add     hl,bc
                add     hl,bc
                ld      c,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,c
                pop     bc
                add     hl,bc
                ld      c,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,c
                ld      c,a
                add     hl,bc
                add     hl,bc
                ld      a,(hl)
                inc     hl
                ld      h,(hl)
                ld      l,a
                ret

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_FM_NoteFreqs ($0DBE..$0E67, 170 bytes)
; YM2203 FM Block/F-Number Note Frequency Table (85 words)
; XREF: $039D (ref), $03C4 (ref), $05CA (ref)
; -----------------------------------------------------------------------------
Tbl_FM_NoteFreqs:
                dw      $0000, $0A69, $0A8D, $0AB4, $0ADD, $0B09, $0B37, $0B68
                dw      $0B9C, $0BD3, $0C0D, $0C4B, $0C8C, $1269, $128D, $12B4
                dw      $12DD, $1309, $1337, $1368, $139C, $13D3, $140D, $144B
                dw      $148C, $1A69, $1A8D, $1AB4, $1ADD, $1B09, $1B37, $1B68
                dw      $1B9C, $1BD3, $1C0D, $1C4B, $1C8C, $2269, $228D, $22B4
                dw      $22DD, $2309, $2337, $2368, $239C, $23D3, $240D, $244B
                dw      $248C, $2A69, $2A8D, $2AB4, $2ADD, $2B09, $2B37, $2B68
                dw      $2B9C, $2BD3, $2C0D, $2C4B, $2C8C, $3269, $328D, $32B4
                dw      $32DD, $3309, $3337, $3368, $339C, $33D3, $340D, $344B
                dw      $348C, $3A69, $3A8D, $3AB4, $3ADD, $3B09, $3B37, $3B68
                dw      $3B9C, $3BD3, $3C0D, $3C4B, $3C8C

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_SSG_NotePeriods ($0E68..$0F2B, 196 bytes)
; YM2203 SSG 12-bit Tone Period Table (98 words)
; XREF: $0398 (ref), $03BF (ref)
; -----------------------------------------------------------------------------
Tbl_SSG_NotePeriods:
                dw      $0000, $0EED, $0E17, $0D4C, $0C8D, $0BD9, $0B2F, $0A8D
                dw      $09F6, $0967, $08E0, $0860, $07E8, $0777, $070B, $06A6
                dw      $0647, $05EC, $0597, $0547, $04FB, $04B4, $0470, $0430
                dw      $03F4, $03BB, $0386, $0353, $0323, $02F6, $02CC, $02A3
                dw      $027E, $025A, $0238, $0218, $01FA, $01DD, $01C3, $01A9
                dw      $0192, $017B, $0166, $0152, $013F, $012D, $011C, $010C
                dw      $00FD, $00EF, $00E1, $00D5, $00C9, $00BE, $00B3, $00A9
                dw      $009F, $0096, $008E, $0086, $007F, $0077, $0071, $006A
                dw      $0064, $005F, $0059, $0054, $0050, $004B, $0047, $0043
                dw      $003F, $003C, $0038, $0035, $0032, $002F, $002D, $002A
                dw      $0028, $0026, $0024, $0022, $0020, $001E, $001C, $001B
                dw      $0019, $0018, $0016, $0015, $0014, $0013, $0012, $0011
                dw      $0010, $000F

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_SSG_DrumNoise ($0F2C..$0F5C, 49 bytes)
; YM2203 SSG Noise/Percussion Preset Table (49 bytes)
; XREF: $0416 (ref)
; -----------------------------------------------------------------------------
Tbl_SSG_DrumNoise:
                db      $10, $11, $12, $13, $14, $15, $16, $18, $19, $1A, $1C, $1E, $1F, $21, $23, $25
                db      $28, $2A, $2C, $2F, $32, $35, $38, $3C, $3F, $42, $46, $4B, $4F, $54, $59, $5E
                db      $64, $6A, $70, $76, $7E, $85, $8D, $95, $9E, $A8, $B1, $BC, $C7, $D3, $E0, $ED
                db      $FB

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_YM2203_ColdInit ($0F5D..$0F85, 41 bytes)
; YM2203 Cold-Boot Register Initialization Stream ($02 terminated)
; XREF: $003A (ref)
; -----------------------------------------------------------------------------
Tbl_YM2203_ColdInit:
                db      $21, $00, $24, $00, $25, $00, $26, $F2, $27, $30, $28, $00, $28, $01, $28, $02
                db      $90, $00, $91, $00, $92, $00, $94, $00, $95, $00, $96, $00, $98, $00, $99, $00
                db      $9A, $00, $9C, $00, $9D, $00, $9E, $00, $02

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_YM2203_Silence ($0F86..$0F9E, 25 bytes)
; YM2203 Key-Off & Mute Register Stream ($02 terminated)
; XREF: $0851 (ref)
; -----------------------------------------------------------------------------
Tbl_YM2203_Silence:
                db      $40, $7F, $41, $7F, $42, $7F, $44, $7F, $45, $7F, $46, $7F, $48, $7F, $49, $7F
                db      $4A, $7F, $4C, $7F, $4D, $7F, $4E, $7F, $02

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_YM2203_OpRegsA ($0F9F..$0FA7, 9 bytes)
; YM2203 FM Operator Register Offset Table A (9 bytes)
; XREF: $072C (ref)
; -----------------------------------------------------------------------------
Tbl_YM2203_OpRegsA:
                db      $40, $7F, $44, $7F, $48, $7F, $4C, $7F, $02

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_YM2203_OpRegsB ($0FA8..$0FB0, 9 bytes)
; YM2203 FM Operator Register Offset Table B (9 bytes)
; XREF: $0777 (ref)
; -----------------------------------------------------------------------------
Tbl_YM2203_OpRegsB:
                db      $80, $FF, $84, $FF, $88, $FF, $8C, $FF, $02

; -----------------------------------------------------------------------------
; JUMP TABLE: JmpTbl_SeqCommands ($0FB1..$0FE0, 24 entries)
; Sequencer Opcode Jump Table (24 entries: opcodes $C0..$D7)
; XREF: $05E8 (ref)
; -----------------------------------------------------------------------------
JmpTbl_SeqCommands:
                dw      SeqCmd_C0_C3_D1             ; Opcode $C0
                dw      SeqCmd_C1                   ; Opcode $C1
                dw      SeqCmd_C2_D7                ; Opcode $C2
                dw      SeqCmd_C0_C3_D1             ; Opcode $C3
                dw      SeqCmd_C4                   ; Opcode $C4
                dw      SeqCmd_C5                   ; Opcode $C5
                dw      SeqCmd_C6                   ; Opcode $C6
                dw      SeqCmd_C7                   ; Opcode $C7
                dw      SeqCmd_C8                   ; Opcode $C8
                dw      SeqCmd_C9                   ; Opcode $C9
                dw      SeqCmd_CA                   ; Opcode $CA
                dw      SeqCmd_CB                   ; Opcode $CB
                dw      SeqCmd_CC                   ; Opcode $CC
                dw      SeqCmd_CD                   ; Opcode $CD
                dw      SeqCmd_CE                   ; Opcode $CE
                dw      SeqCmd_CF                   ; Opcode $CF
                dw      SeqCmd_D0                   ; Opcode $D0
                dw      SeqCmd_C0_C3_D1             ; Opcode $D1
                dw      SeqCmd_C0_C3_D1             ; Opcode $D2
                dw      SeqCmd_D3                   ; Opcode $D3
                dw      SeqCmd_D4                   ; Opcode $D4
                dw      SeqCmd_D5                   ; Opcode $D5
                dw      SeqCmd_D6                   ; Opcode $D6
                dw      SeqCmd_C2_D7                ; Opcode $D7

; -----------------------------------------------------------------------------
; JUMP TABLE: JmpTbl_SoundCommands ($0FE1..$10DC, 126 entries)
; Main CPU Sound Command Jump Table (126 entries: commands $81..$FE)
; XREF: $088F (ref)
; -----------------------------------------------------------------------------
JmpTbl_SoundCommands:
                dw      Cmd_81_Handler          ; Cmd $81: Trigger Sega PCM voice PCM_Sample_07 + set auto-follow-up timer ($0198 -> Cmd $82)
                dw      Cmd_82_Handler          ; Cmd $82: Trigger Sega PCM voice PCM_Sample_08
                dw      Cmd_83_Handler          ; Cmd $83: No-op (unused)
                dw      Cmd_83_Handler          ; Cmd $84: No-op (unused)
                dw      Cmd_83_Handler          ; Cmd $85: No-op (unused)
                dw      Cmd_86_Handler          ; Cmd $86: Trigger Sega PCM voice PCM_Sample_06
                dw      Cmd_87_Handler          ; Cmd $87: Trigger Sega PCM voice PCM_Sample_10
                dw      Cmd_88_Handler          ; Cmd $88: No-op (unused)
                dw      Cmd_89_Handler          ; Cmd $89: Trigger Sega PCM voice PCM_Sample_09
                dw      Cmd_8A_Handler          ; Cmd $8A: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $8B: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $8C: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $8D: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $8E: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $8F: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $90: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $91: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $92: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $93: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $94: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $95: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $96: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $97: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $98: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $99: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $9A: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $9B: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $9C: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $9D: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $9E: No-op (unused)
                dw      Cmd_8A_Handler          ; Cmd $9F: No-op (unused)
                dw      Cmd_A0_Handler          ; Cmd $A0: Trigger Sega PCM voice PCM_Sample_00
                dw      Cmd_A1_Handler          ; Cmd $A1: No-op (unused)
                dw      Cmd_A2_Handler          ; Cmd $A2: Trigger Sega PCM voice PCM_Sample_00
                dw      Cmd_A3_Handler          ; Cmd $A3: Stop all sound and start BGM SoundBank_01
                dw      Cmd_A4_Handler          ; Cmd $A4: Stop all sound and start BGM SoundBank_02
                dw      Cmd_A5_Handler          ; Cmd $A5: Stop all sound and start BGM SoundBank_03
                dw      Cmd_A6_Handler          ; Cmd $A6: Stop all sound and start BGM SoundBank_04
                dw      Cmd_A7_Handler          ; Cmd $A7: Start SFX/Track SoundBank_05 on channel RAM $C200
                dw      Cmd_A8_Handler          ; Cmd $A8: No-op (unused)
                dw      Cmd_A9_Handler          ; Cmd $A9: No-op (unused)
                dw      Cmd_AA_Handler          ; Cmd $AA: Stop all sound and start BGM SoundBank_07
                dw      Cmd_AB_Handler          ; Cmd $AB: Stop all sound and start BGM SoundBank_08
                dw      Cmd_AC_Handler          ; Cmd $AC: No-op (unused)
                dw      Cmd_AD_Handler          ; Cmd $AD: Stop all sound and start BGM SoundBank_09
                dw      Cmd_AE_Handler          ; Cmd $AE: Stop all sound and start BGM SoundBank_0A
                dw      Cmd_AF_Handler          ; Cmd $AF: Stop all sound and start BGM SoundBank_0B
                dw      Cmd_B0_Handler          ; Cmd $B0: Stop all sound and start BGM SoundBank_0C
                dw      Cmd_B1_Handler          ; Cmd $B1: Stop all sound and start BGM SoundBank_0D
                dw      Cmd_B2_Handler          ; Cmd $B2: Stop all sound and start BGM SoundBank_0E
                dw      Cmd_B3_Handler          ; Cmd $B3: Start SFX/Track SoundBank_0F on channel RAM $C240
                dw      Cmd_B4_Handler          ; Cmd $B4: Trigger Sega PCM voice PCM_Sample_04
                dw      Cmd_B5_Handler          ; Cmd $B5: Trigger Sega PCM voice PCM_Sample_05
                dw      Cmd_B6_Handler          ; Cmd $B6: Trigger Sega PCM voice PCM_Sample_03
                dw      Cmd_B7_Handler          ; Cmd $B7: Stop all sound and start BGM SoundBank_10
                dw      Cmd_B8_Handler          ; Cmd $B8: Stop all sound and start BGM SoundBank_11
                dw      Cmd_B9_Handler          ; Cmd $B9: Stop all sound and start BGM SoundBank_12
                dw      Cmd_BA_Handler          ; Cmd $BA: No-op (unused)
                dw      Cmd_BA_Handler          ; Cmd $BB: No-op (unused)
                dw      Cmd_BA_Handler          ; Cmd $BC: No-op (unused)
                dw      Cmd_BA_Handler          ; Cmd $BD: No-op (unused)
                dw      Cmd_BE_Handler          ; Cmd $BE: Start SFX/Track SoundBank_13 on channel RAM $C1C0
                dw      Cmd_BF_Handler          ; Cmd $BF: Start SFX/Track SoundBank_14 on channel RAM $C1C0
                dw      Cmd_C0_Handler          ; Cmd $C0: Start SFX/Track SoundBank_16 on channel RAM $C1C0
                dw      Cmd_C0_Handler          ; Cmd $C1: Start SFX/Track SoundBank_16 on channel RAM $C1C0
                dw      Cmd_C2_Handler          ; Cmd $C2: Start SFX/Track SoundBank_19 on channel RAM $C1C0
                dw      Cmd_C2_Handler          ; Cmd $C3: Start SFX/Track SoundBank_19 on channel RAM $C1C0
                dw      Cmd_C2_Handler          ; Cmd $C4: Start SFX/Track SoundBank_19 on channel RAM $C1C0
                dw      Cmd_C5_Handler          ; Cmd $C5: Start SFX/Track SoundBank_1A on channel RAM $C1C0
                dw      Cmd_C6_Handler          ; Cmd $C6: Start SFX/Track SoundBank_1B on channel RAM $C1C0
                dw      Cmd_C7_Handler          ; Cmd $C7: Start SFX/Track SoundBank_1C on channel RAM $C1C0
                dw      Cmd_C8_Handler          ; Cmd $C8: Start SFX/Track SoundBank_1D on channel RAM $C1C0
                dw      Cmd_C9_Handler          ; Cmd $C9: Start SFX/Track SoundBank_1E on channel RAM $C1C0
                dw      Cmd_CA_Handler          ; Cmd $CA: Start SFX/Track SoundBank_1F on channel RAM $C1C0
                dw      Cmd_CB_Handler          ; Cmd $CB: Start SFX/Track SoundBank_20 on channel RAM $C1C0
                dw      Cmd_CC_Handler          ; Cmd $CC: No-op (unused)
                dw      Cmd_CD_Handler          ; Cmd $CD: Start SFX/Track SoundBank_21 on channel RAM $C1C0
                dw      Cmd_CE_Handler          ; Cmd $CE: Start SFX/Track SoundBank_22 on channel RAM $C1C0
                dw      Cmd_CF_Handler          ; Cmd $CF: Start SFX/Track SoundBank_23 on channel RAM $C1C0
                dw      Cmd_D0_Handler          ; Cmd $D0: Start SFX/Track SoundBank_24 on channel RAM $C1C0
                dw      Cmd_D1_Handler          ; Cmd $D1: Start SFX/Track SoundBank_25 on channel RAM $C1C0
                dw      Cmd_D2_Handler          ; Cmd $D2: No-op (unused)
                dw      Cmd_D2_Handler          ; Cmd $D3: No-op (unused)
                dw      Cmd_D4_Handler          ; Cmd $D4: Start SFX/Track SoundBank_26 on channel RAM $C1C0
                dw      Cmd_D5_Handler          ; Cmd $D5: Start SFX/Track SoundBank_27 on channel RAM $C1C0
                dw      Cmd_D6_Handler          ; Cmd $D6: Start SFX/Track SoundBank_28 on channel RAM $C1C0
                dw      Cmd_D7_Handler          ; Cmd $D7: Start SFX/Track SoundBank_29 on channel RAM $C1C0
                dw      Cmd_D8_Handler          ; Cmd $D8: Start SFX/Track SoundBank_2A on channel RAM $C1C0
                dw      Cmd_D9_Handler          ; Cmd $D9: Start SFX/Track SoundBank_2B on channel RAM $C1C0
                dw      Cmd_DA_Handler          ; Cmd $DA: Start SFX/Track SoundBank_2C on channel RAM $C1C0
                dw      Cmd_DB_Handler          ; Cmd $DB: Start SFX/Track SoundBank_2D on channel RAM $C1C0
                dw      Cmd_DC_Handler          ; Cmd $DC: Start SFX/Track SoundBank_2E on channel RAM $C1C0
                dw      Cmd_DD_Handler          ; Cmd $DD: Start SFX/Track SoundBank_2F on channel RAM $C1C0
                dw      Cmd_DE_Handler          ; Cmd $DE: Start SFX/Track SoundBank_30 on channel RAM $C1C0
                dw      Cmd_DF_Handler          ; Cmd $DF: Start SFX/Track SoundBank_31 on channel RAM $C1C0
                dw      Cmd_E0_Handler          ; Cmd $E0: Start SFX/Track SoundBank_32 on channel RAM $C1C0
                dw      Cmd_E1_Handler          ; Cmd $E1: No-op (unused)
                dw      Cmd_E2_Handler          ; Cmd $E2: No-op (unused)
                dw      Cmd_E2_Handler          ; Cmd $E3: No-op (unused)
                dw      Cmd_E4_Handler          ; Cmd $E4: Start SFX/Track SoundBank_34 on channel RAM $C1C0
                dw      Cmd_E5_Handler          ; Cmd $E5: Start SFX/Track SoundBank_35 on channel RAM $C1C0
                dw      Cmd_E6_Handler          ; Cmd $E6: Start SFX/Track SoundBank_36 on channel RAM $C1C0
                dw      Cmd_E7_Handler          ; Cmd $E7: Start SFX/Track SoundBank_37 on channel RAM $C1C0
                dw      Cmd_E8_Handler          ; Cmd $E8: Start SFX/Track SoundBank_38 on channel RAM $C1C0
                dw      Cmd_E9_Handler          ; Cmd $E9: Start SFX/Track SoundBank_39 on channel RAM $C1C0
                dw      Cmd_EA_Handler          ; Cmd $EA: Start SFX/Track SoundBank_3A on channel RAM $C1C0
                dw      Cmd_EB_Handler          ; Cmd $EB: Start SFX/Track SoundBank_3B on channel RAM $C1C0
                dw      Cmd_EC_Handler          ; Cmd $EC: Start SFX/Track SoundBank_3C on channel RAM $C1C0
                dw      Cmd_ED_Handler          ; Cmd $ED: Start SFX/Track SoundBank_3D on channel RAM $C1C0
                dw      Cmd_EE_Handler          ; Cmd $EE: Start SFX/Track SoundBank_3E on channel RAM $C1C0
                dw      Cmd_EF_Handler          ; Cmd $EF: Start SFX/Track SoundBank_3F on channel RAM $C1C0
                dw      Cmd_F0_Handler          ; Cmd $F0: Start SFX/Track SoundBank_40 on channel RAM $C1C0
                dw      Cmd_F1_Handler          ; Cmd $F1: Start SFX/Track SoundBank_41 on channel RAM $C1C0
                dw      Cmd_F2_Handler          ; Cmd $F2: Start SFX/Track SoundBank_42 on channel RAM $C1C0
                dw      Cmd_F3_Handler          ; Cmd $F3: Start SFX/Track SoundBank_43 on channel RAM $C1C0
                dw      Cmd_F4_Handler          ; Cmd $F4: Start SFX/Track SoundBank_44 on channel RAM $C1C0
                dw      Cmd_F5_Handler          ; Cmd $F5: Start SFX/Track SoundBank_45 on channel RAM $C1C0
                dw      Cmd_F6_Handler          ; Cmd $F6: Start SFX/Track SoundBank_46 on channel RAM $C1C0
                dw      Cmd_F7_Handler          ; Cmd $F7: Start SFX/Track SoundBank_47 on channel RAM $C1C0
                dw      Cmd_F8_Handler          ; Cmd $F8: Start SFX/Track SoundBank_48 on channel RAM $C1C0
                dw      Cmd_F9_Handler          ; Cmd $F9: Start SFX/Track SoundBank_49 on channel RAM $C1C0
                dw      Cmd_FA_Handler          ; Cmd $FA: Start SFX/Track SoundBank_4A on channel RAM $C1C0
                dw      Cmd_FB_Handler          ; Cmd $FB: Start SFX/Track SoundBank_4B on channel RAM $C1C0
                dw      Cmd_FC_Handler          ; Cmd $FC: Start SFX/Track SoundBank_4C on channel RAM $C1C0
                dw      Cmd_FD_Handler          ; Cmd $FD: No-op (unused)
                dw      Cmd_FD_Handler          ; Cmd $FE: No-op (unused)

; =============================================================================
; SUBROUTINE: Trigger_SegaPCM_Voice ($10DD)
; Description: Allocates first free Sega PCM channel ($E0C0..$E0F8, checking ctrl byte != $02) and writes 6-byte sample descriptor from (IY+0..5) to start one-shot playback
; XREF: $0441 (call), $0460 (call), $047D (call), $04B7 (jump), $04CF (jump), $04E7 (jump), ... (+13 more)
; =============================================================================
Trigger_SegaPCM_Voice:
                push    af
                push    bc
                push    de
                push    hl
                push    ix
                push    iy
                ld      ix,SEGA_PCM_CH_CTRL         ; Scan 8 Sega PCM channels ($E0C0..$E0F8, stride 8)
                ld      b,$08
                ld      de,$0008
                ld      a,$02                       ; Find first channel whose ctrl byte (IX+$06) != $02 (not busy)
loc_10F0:                                           ; XREF: $10F7 (branch)
                cp      (ix+$06)
                jr      nz,loc_10FB
                add     ix,de
                djnz    loc_10F0
                jr      loc_112D

loc_10FB:                                           ; XREF: $10F3 (branch)
                ld      (ix+$06),$03                ; Disable channel ($03) while programming registers
                ld      a,(iy+$00)                  ; Write Left Volume (IY+$00) -> (IX-$7E) [$E042+ch*8]
                ld      (ix-$7E),a
                ld      a,(iy+$01)                  ; Write Right Volume (IY+$01) -> (IX-$7D) [$E043+ch*8]
                ld      (ix-$7D),a
                ld      a,(iy+$02)                  ; Write Loop/Start Addr Lo (IY+$02) -> (IX-$7C) & (IX+$04)
                ld      (ix-$7C),a
                ld      (ix+$04),a
                ld      a,(iy+$03)                  ; Write Loop/Start Addr Hi (IY+$03) -> (IX-$7B) & (IX+$05)
                ld      (ix-$7B),a
                ld      (ix+$05),a
                ld      a,(iy+$04)                  ; Write End Addr Hi (IY+$04) -> (IX-$7A)
                ld      (ix-$7A),a
                ld      a,(iy+$05)                  ; Write Delta/Pitch (IY+$05) -> (IX-$79)
                ld      (ix-$79),a
                ld      (ix+$06),$02                ; Start one-shot playback: ctrl byte (IX+$06) = $02
loc_112D:                                           ; XREF: $10F9 (jump)
                pop     iy
                pop     ix
                pop     hl
                pop     de
                pop     bc
                pop     af
                ret

; -----------------------------------------------------------------------------
; DATA TABLE: Tbl_SegaPCM_Samples ($1136..$1178)
; 11 Sega PCM Voice/Sample Descriptors (6 bytes each: LVol, RVol, StartLo, StartHi, EndHi, Delta)
; -----------------------------------------------------------------------------
Tbl_SegaPCM_Samples:
PCM_Sample_00:
                db      $1F, $1F, $00, $C4, $D7, $10  ; L=$1F R=$1F Start=$C400 End=$D7FF Delta=$10 | XREF: $08CE (ref), $08D6 (ref)
PCM_Sample_01:
                db      $1F, $1F, $00, $C4, $D7, $11  ; L=$1F R=$1F Start=$C400 End=$D7FF Delta=$11
PCM_Sample_02:
                db      $1F, $1F, $00, $C4, $D7, $12  ; L=$1F R=$1F Start=$C400 End=$D7FF Delta=$12
PCM_Sample_03:
                db      $24, $24, $00, $E8, $F3, $33  ; L=$24 R=$24 Start=$E800 End=$F3FF Delta=$33 | XREF: $09AC (ref)
PCM_Sample_04:
                db      $1A, $1A, $00, $D8, $E7, $25  ; L=$1A R=$1A Start=$D800 End=$E7FF Delta=$25 | XREF: $099E (ref)
PCM_Sample_05:
                db      $1A, $1A, $00, $D8, $E7, $1D  ; L=$1A R=$1A Start=$D800 End=$E7FF Delta=$1D | XREF: $09A5 (ref)
PCM_Sample_06:
                db      $3F, $3F, $00, $F4, $0F, $20  ; L=$3F R=$3F Start=$F400 End=$0FFF Delta=$20 | XREF: $08B7 (ref)
PCM_Sample_07:
                db      $3F, $3F, $00, $10, $3F, $22  ; L=$3F R=$3F Start=$1000 End=$3FFF Delta=$22 | XREF: $08A8 (ref)
PCM_Sample_08:
                db      $3E, $3E, $00, $40, $53, $22  ; L=$3E R=$3E Start=$4000 End=$53FF Delta=$22 | XREF: $08AF (ref)
PCM_Sample_09:
                db      $3F, $3F, $00, $54, $67, $20  ; L=$3F R=$3F Start=$5400 End=$67FF Delta=$20 | XREF: $08C6 (ref)
PCM_Sample_10:
                db      $3B, $3B, $00, $68, $79, $0C  ; L=$3B R=$3B Start=$6800 End=$79FF Delta=$0C | XREF: $08BE (ref)
                db      $FF

; =============================================================================
; MUSIC / SFX BANK HEADERS, SEQUENCES, FM PATCHES & ENVELOPES ($1179..$7BC7)
; =============================================================================
; --- SoundBank_01 (Bank ID $01, $1179..$1522, 938 bytes) ---
SoundBank_01:
                dw      $1181, $14B0, $14B4, $14B8  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $9C, $11, $AA, $11, $B8, $11, $C6, $11, $C6, $11, $C6, $11, $C8, $11, $D6
                db      $11, $E4, $11, $F2, $11, $00, $12, $0E, $12, $1C, $12, $80, $80, $0E, $00, $00
                db      $01, $00, $2A, $12, $0C, $20, $00, $00, $0F, $80, $81, $0E, $00, $00, $01, $00
                db      $47, $12, $0C, $20, $00, $00, $0F, $80, $82, $0E, $00, $00, $01, $00, $52, $12
                db      $0C, $20, $00, $00, $0F, $00, $00, $80, $40, $0E, $00, $00, $01, $00, $5D, $12
                db      $00, $20, $00, $00, $0F, $80, $41, $0E, $00, $00, $01, $00, $EA, $12, $00, $20
                db      $00, $00, $0F, $80, $42, $0E, $00, $00, $01, $00, $17, $13, $00, $20, $00, $00
                db      $0F, $80, $43, $0E, $00, $00, $01, $00, $A5, $13, $00, $20, $00, $00, $0F, $80
                db      $44, $0E, $00, $00, $01, $00, $17, $14, $00, $20, $00, $00, $0F, $80, $45, $0E
                db      $00, $00, $01, $00, $50, $14, $00, $20, $00, $00, $0F, $80, $10, $0E, $00, $00
                db      $01, $00, $87, $14, $F4, $20, $00, $00, $0F, $93, $01, $22, $09, $25, $1B, $00
                db      $0C, $25, $09, $24, $1B, $00, $0C, $24, $09, $23, $1B, $00, $0C, $20, $09, $22
                db      $1B, $00, $0C, $8A, $2C, $12, $93, $01, $1E, $09, $1E, $1B, $00, $0C, $8A, $49
                db      $12, $93, $02, $1B, $09, $1B, $1B, $00, $0C, $8A, $54, $12, $82, $28, $28, $01
                db      $03, $01, $0F, $01, $03, $01, $03, $00, $18, $8C, $00, $03, $60, $12, $01, $03
                db      $01, $0F, $01, $03, $01, $0F, $01, $06, $01, $06, $01, $03, $01, $0F, $01, $03
                db      $01, $1B, $01, $03, $01, $0F, $01, $03, $01, $06, $01, $15, $01, $03, $01, $0F
                db      $01, $03, $01, $1B, $01, $03, $01, $24, $01, $09, $01, $03, $01, $0F, $01, $03
                db      $01, $1B, $01, $03, $01, $2D, $01, $03, $01, $0F, $01, $03, $01, $1B, $01, $03
                db      $01, $0F, $01, $03, $01, $0F, $81, $15, $01, $02, $01, $01, $01, $01, $00, $04
                db      $81, $0E, $01, $03, $01, $0F, $01, $03, $01, $1B, $01, $03, $01, $0F, $01, $03
                db      $01, $06, $01, $15, $01, $03, $01, $0F, $01, $03, $01, $1B, $01, $03, $01, $0F
                db      $01, $03, $01, $12, $01, $09, $8A, $60, $12, $82, $3A, $0A, $00, $90, $00, $2C
                db      $01, $02, $01, $02, $00, $90, $00, $24, $01, $0C, $00, $48, $00, $06, $01, $06
                db      $00, $03, $01, $03, $00, $06, $00, $60, $00, $90, $00, $18, $00, $03, $82, $32
                db      $14, $01, $15, $8A, $EA, $12, $82, $16, $16, $00, $0C, $01, $0C, $00, $12, $01
                db      $06, $8C, $00, $03, $1A, $13, $00, $0C, $01, $0C, $00, $18, $00, $0C, $01, $0C
                db      $00, $12, $01, $06, $00, $0C, $01, $0C, $01, $0C, $00, $06, $01, $06, $00, $0C
                db      $01, $0C, $00, $12, $01, $06, $00, $0C, $01, $0C, $00, $12, $01, $06, $00, $0C
                db      $01, $0C, $00, $12, $01, $06, $00, $0C, $01, $0C, $01, $09, $01, $09, $01, $06
                db      $00, $0C, $01, $0C, $00, $12, $01, $06, $00, $0C, $01, $0C, $00, $12, $01, $06
                db      $00, $0C, $01, $0C, $00, $12, $01, $06, $00, $0C, $01, $0C, $01, $12, $01, $06
                db      $00, $0C, $01, $0C, $00, $12, $01, $06, $00, $0C, $82, $0F, $0F, $01, $03, $01
                db      $06, $01, $03, $01, $06, $01, $03, $01, $09, $82, $20, $20, $01, $06, $82, $16
                db      $16, $8A, $1A, $13, $88, $9C, $14, $8C, $00, $07, $A5, $13, $01, $03, $82, $1E
                db      $1E, $01, $03, $82, $0F, $0F, $01, $03, $01, $03, $8C, $00, $02, $AF, $13, $82
                db      $1E, $1E, $01, $03, $82, $0F, $0F, $01, $03, $8C, $00, $04, $C0, $13, $88, $9C
                db      $14, $8C, $00, $07, $CF, $13, $82, $0F, $0F, $01, $03, $82, $1E, $1E, $01, $03
                db      $8C, $00, $02, $D7, $13, $82, $0F, $0F, $01, $03, $01, $03, $82, $1E, $1E, $01
                db      $03, $8C, $00, $02, $E6, $13, $82, $0F, $0F, $01, $03, $01, $03, $01, $03, $01
                db      $03, $81, $15, $82, $1E, $1E, $01, $01, $82, $0F, $0F, $01, $01, $01, $01, $01
                db      $01, $81, $0E, $8A, $A5, $13, $82, $20, $20, $00, $90, $00, $28, $01, $02, $01
                db      $02, $00, $04, $00, $90, $00, $18, $00, $06, $01, $02, $01, $02, $01, $02, $00
                db      $0C, $00, $48, $81, $15, $00, $03, $01, $05, $00, $01, $01, $07, $81, $0E, $00
                db      $60, $00, $90, $00, $12, $82, $23, $23, $01, $06, $00, $18, $8A, $17, $14, $82
                db      $0A, $3A, $00, $90, $00, $24, $01, $02, $01, $02, $00, $08, $00, $90, $00, $18
                db      $01, $02, $01, $02, $01, $02, $00, $06, $00, $0C, $00, $48, $81, $15, $00, $02
                db      $01, $06, $01, $08, $81, $0E, $00, $60, $00, $90, $00, $09, $82, $14, $32, $01
                db      $03, $00, $24, $8A, $50, $14, $82, $14, $14, $82, $0C, $0C, $0F, $03, $0F, $03
                db      $00, $0C, $0F, $03, $0F, $03, $00, $18, $8A, $8A, $14, $82, $1E, $1E, $01, $03
                db      $82, $0F, $0F, $01, $03, $01, $03, $8C, $00, $05, $9C, $14, $01, $03, $89, $B2
                db      $14, $FF, $02, $B6, $14, $FF, $00, $BC, $14, $EF, $14, $B0, $30, $30, $00, $38
                db      $00, $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $0A, $50, $1F, $58
                db      $1F, $54, $1F, $5C, $9F, $60, $06, $68, $00, $64, $00, $6C, $1F, $70, $02, $78
                db      $02, $74, $02, $7C, $03, $80, $02, $88, $22, $84, $22, $8C, $02, $02, $B0, $30
                db      $30, $00, $38, $00, $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $0A
                db      $50, $1F, $58, $1F, $54, $1F, $5C, $9F, $60, $06, $68, $00, $64, $00, $6C, $1F
                db      $70, $02, $78, $02, $74, $02, $7C, $03, $80, $02, $88, $22, $84, $22, $8C, $01
                db      $02, $FF
; --- SoundBank_02 (Bank ID $02, $1523..$17C4, 674 bytes) ---
SoundBank_02:
                dw      $152B, $174B, $174F, $175A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $46, $15, $54, $15, $62, $15, $70, $15, $70, $15, $70, $15, $72, $15, $80
                db      $15, $8E, $15, $9C, $15, $AA, $15, $B8, $15, $C6, $15, $80, $80, $10, $00, $00
                db      $01, $00, $C8, $15, $F4, $20, $00, $00, $0F, $80, $81, $10, $00, $00, $01, $00
                db      $0B, $16, $E8, $20, $00, $00, $0F, $80, $82, $10, $00, $00, $01, $00, $4E, $16
                db      $0C, $20, $00, $00, $0F, $00, $00, $80, $40, $10, $00, $00, $01, $00, $85, $16
                db      $00, $20, $00, $00, $0F, $80, $41, $10, $00, $00, $01, $00, $A4, $16, $00, $20
                db      $00, $00, $0F, $80, $42, $10, $00, $00, $01, $00, $B8, $16, $00, $20, $00, $00
                db      $0F, $80, $43, $10, $00, $00, $01, $00, $ED, $16, $00, $20, $00, $00, $0F, $80
                db      $44, $10, $00, $00, $01, $00, $17, $17, $00, $20, $00, $00, $0F, $80, $45, $10
                db      $00, $00, $01, $00, $2F, $17, $00, $20, $00, $00, $0F, $00, $00, $93, $01, $33
                db      $02, $35, $02, $29, $02, $35, $02, $29, $02, $35, $02, $29, $02, $35, $02, $33
                db      $02, $35, $02, $29, $02, $35, $02, $87, $01, $3A, $04, $38, $04, $87, $00, $33
                db      $02, $35, $02, $29, $02, $35, $02, $29, $02, $35, $02, $29, $02, $35, $02, $2E
                db      $02, $30, $02, $33, $04, $87, $01, $38, $04, $35, $04, $87, $00, $8A, $CA, $15
                db      $93, $01, $3A, $02, $3C, $02, $30, $02, $3C, $02, $30, $02, $3C, $02, $30, $02
                db      $3C, $02, $3A, $02, $3C, $02, $30, $02, $3C, $02, $87, $01, $41, $04, $3F, $04
                db      $87, $00, $3A, $02, $3C, $02, $30, $02, $3C, $02, $30, $02, $3C, $02, $30, $02
                db      $3C, $02, $35, $02, $37, $02, $3A, $04, $87, $01, $3F, $04, $3C, $04, $87, $00
                db      $8A, $0D, $16, $93, $02, $0F, $02, $00, $02, $00, $02, $11, $02, $00, $08, $11
                db      $02, $11, $02, $00, $02, $00, $02, $0F, $04, $10, $04, $0F, $02, $00, $02, $00
                db      $02, $00, $02, $11, $02, $00, $02, $00, $02, $00, $02, $11, $02, $11, $02, $00
                db      $02, $00, $02, $0A, $04, $0C, $04, $8A, $50, $16, $82, $20, $20, $01, $06, $01
                db      $02, $00, $08, $01, $02, $01, $02, $00, $0C, $8C, $00, $06, $88, $16, $01, $08
                db      $00, $18, $01, $08, $00, $18, $8A, $88, $16, $82, $28, $0A, $00, $C0, $00, $18
                db      $00, $02, $01, $06, $00, $18, $00, $02, $01, $06, $8A, $A7, $16, $82, $20, $20
                db      $00, $08, $01, $08, $00, $08, $01, $08, $8C, $00, $06, $BB, $16, $00, $04, $01
                db      $04, $01, $02, $01, $02, $00, $04, $01, $06, $01, $06, $01, $04, $00, $04, $01
                db      $04, $01, $02, $01, $02, $00, $04, $01, $06, $01, $06, $01, $02, $01, $02, $8A
                db      $BB, $16, $82, $0A, $0D, $01, $01, $01, $01, $01, $01, $01, $01, $01, $02, $01
                db      $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01
                db      $02, $01, $02, $01, $02, $01, $02, $01, $02, $8A, $F0, $16, $82, $30, $30, $00
                db      $C0, $00, $10, $00, $04, $01, $04, $00, $08, $00, $10, $00, $04, $01, $04, $00
                db      $08, $8A, $1A, $17, $82, $0A, $28, $00, $C0, $00, $10, $01, $02, $01, $02, $01
                db      $02, $00, $0A, $00, $10, $01, $02, $01, $02, $01, $02, $00, $0A, $8A, $32, $17
                db      $4D, $17, $FF, $02, $51, $17, $02, $02, $02, $02, $06, $06, $06, $06, $FD, $5E
                db      $17, $91, $17, $B0, $02, $30, $0D, $38, $07, $34, $07, $3C, $01, $40, $1E, $48
                db      $29, $44, $29, $4C, $06, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $1B, $68
                db      $0D, $64, $12, $6C, $0C, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $F5, $88
                db      $F5, $84, $F4, $8C, $F6, $02, $B0, $35, $30, $50, $38, $31, $34, $00, $3C, $51
                db      $40, $17, $48, $10, $44, $10, $4C, $10, $50, $5F, $58, $5F, $54, $5F, $5C, $5F
                db      $60, $0E, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00
                db      $80, $46, $88, $07, $84, $07, $8C, $07, $02, $FF
; --- SoundBank_07 (Bank ID $07, $17C5..$1A72, 686 bytes) ---
SoundBank_07:
                dw      $17CD, $19B1, $19CC, $19D3  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $09, $E0, $17, $EE, $17, $FC, $17, $0A, $18, $18, $18, $26, $18, $34, $18, $42
                db      $18, $50, $18, $80, $80, $0E, $00, $00, $01, $00, $5E, $18, $00, $20, $00, $00
                db      $0F, $80, $81, $0E, $00, $00, $01, $00, $99, $18, $00, $20, $00, $00, $0F, $80
                db      $82, $0E, $00, $00, $01, $00, $CE, $18, $00, $20, $00, $00, $0F, $80, $20, $0E
                db      $00, $00, $01, $00, $D7, $18, $00, $20, $01, $00, $0B, $80, $21, $0E, $00, $00
                db      $01, $00, $02, $19, $00, $20, $00, $00, $09, $80, $22, $0E, $00, $00, $01, $00
                db      $53, $19, $00, $20, $00, $00, $09, $80, $40, $0E, $00, $00, $01, $00, $7E, $19
                db      $00, $20, $00, $00, $09, $80, $42, $0E, $00, $00, $01, $00, $92, $19, $00, $20
                db      $00, $00, $0F, $80, $43, $0E, $00, $00, $01, $00, $A0, $19, $00, $20, $00, $00
                db      $0F, $93, $01, $11, $09, $18, $09, $1D, $0C, $1F, $06, $24, $03, $24, $03, $1F
                db      $06, $11, $09, $18, $09, $1D, $0C, $00, $12, $8C, $00, $02, $60, $18, $16, $09
                db      $1D, $09, $22, $0C, $25, $06, $28, $03, $27, $03, $25, $06, $16, $09, $1D, $09
                db      $22, $0C, $00, $12, $8C, $00, $02, $7B, $18, $8A, $60, $18, $93, $02, $35, $03
                db      $37, $03, $3C, $03, $8C, $00, $04, $9B, $18, $35, $03, $37, $03, $3C, $03, $37
                db      $03, $8C, $01, $04, $9B, $18, $35, $03, $3A, $03, $3C, $03, $8C, $00, $04, $B3
                db      $18, $35, $03, $3A, $03, $3C, $03, $3A, $03, $8C, $01, $04, $B3, $18, $8A, $9B
                db      $18, $93, $03, $11, $C0, $0A, $C0, $8A, $CE, $18, $86, $00, $82, $01, $30, $03
                db      $82, $02, $30, $03, $82, $03, $30, $03, $82, $04, $30, $03, $82, $05, $30, $03
                db      $82, $06, $30, $03, $82, $07, $30, $03, $82, $08, $30, $03, $82, $09, $30, $18
                db      $30, $90, $8A, $D7, $18, $86, $00, $82, $01, $2B, $03, $82, $02, $2B, $03, $82
                db      $03, $2B, $03, $82, $04, $2B, $03, $82, $05, $2B, $03, $82, $06, $2B, $03, $82
                db      $07, $2B, $03, $82, $08, $2B, $03, $82, $09, $2B, $18, $2B, $90, $82, $01, $2E
                db      $03, $82, $02, $2E, $03, $82, $03, $2E, $03, $82, $04, $2E, $03, $82, $05, $2E
                db      $03, $82, $06, $2E, $03, $82, $07, $2E, $03, $82, $08, $2E, $03, $82, $09, $2E
                db      $18, $2E, $90, $8A, $02, $19, $86, $00, $82, $01, $29, $03, $82, $02, $29, $03
                db      $82, $03, $29, $03, $82, $04, $29, $03, $82, $05, $29, $03, $82, $06, $29, $03
                db      $82, $07, $29, $03, $82, $08, $29, $03, $82, $09, $29, $18, $29, $90, $8A, $53
                db      $19, $82, $1E, $1E, $01, $0C, $00, $06, $01, $06, $00, $06, $01, $06, $00, $06
                db      $01, $06, $8A, $81, $19, $82, $20, $20, $00, $0C, $01, $0C, $00, $0C, $01, $0C
                db      $8A, $95, $19, $82, $19, $1E, $1E, $03, $82, $0F, $14, $1E, $03, $1E, $03, $1E
                db      $03, $8A, $A0, $19, $B3, $19, $FF, $FF, $EE, $EE, $DD, $DD, $BB, $BB, $AA, $AA
                db      $99, $99, $88, $88, $77, $77, $55, $55, $33, $33, $22, $22, $11, $11, $02, $CE
                db      $19, $FF, $FF, $DD, $DD, $00, $D9, $19, $0C, $1A, $3F, $1A, $B0, $30, $30, $36
                db      $38, $35, $34, $30, $3C, $32, $40, $1E, $48, $3A, $44, $16, $4C, $09, $50, $DF
                db      $58, $DF, $54, $9F, $5C, $9F, $60, $07, $68, $06, $64, $09, $6C, $06, $70, $07
                db      $78, $06, $74, $06, $7C, $08, $80, $29, $88, $19, $84, $19, $8C, $F9, $02, $B0
                db      $32, $30, $00, $38, $08, $34, $01, $3C, $04, $40, $18, $48, $2E, $44, $0A, $4C
                db      $0C, $50, $DF, $58, $9F, $54, $1F, $5C, $DF, $60, $1D, $68, $1F, $64, $19, $6C
                db      $1A, $70, $01, $78, $05, $74, $03, $7C, $01, $80, $30, $88, $29, $84, $20, $8C
                db      $25, $02, $B0, $38, $30, $73, $38, $01, $34, $01, $3C, $01, $40, $21, $48, $23
                db      $44, $21, $4C, $0A, $50, $10, $58, $13, $54, $1A, $5C, $0C, $60, $0F, $68, $1F
                db      $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $33, $88, $05
                db      $84, $03, $8C, $0B, $02, $FF
; --- SoundBank_08 (Bank ID $08, $1A73..$1CAA, 568 bytes) ---
SoundBank_08:
                dw      $1A7B, $1C09, $1C3C, $1C40  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0A, $90, $1A, $9E, $1A, $AC, $1A, $BA, $1A, $BA, $1A, $BA, $1A, $BC, $1A, $CA
                db      $1A, $D8, $1A, $E6, $1A, $80, $80, $0A, $00, $00, $01, $00, $F4, $1A, $00, $20
                db      $00, $00, $0F, $80, $81, $0A, $00, $00, $01, $00, $3B, $1B, $00, $20, $00, $00
                db      $0F, $80, $82, $0A, $00, $00, $01, $00, $48, $1B, $00, $20, $00, $00, $0F, $00
                db      $00, $80, $40, $0A, $00, $00, $01, $00, $93, $1B, $00, $20, $00, $00, $0F, $80
                db      $42, $0A, $00, $00, $01, $00, $AB, $1B, $00, $20, $00, $00, $0F, $80, $43, $0A
                db      $00, $00, $01, $00, $B5, $1B, $00, $20, $00, $00, $0F, $80, $10, $0A, $00, $00
                db      $01, $00, $E3, $1B, $00, $20, $00, $00, $0F, $93, $01, $27, $04, $2A, $04, $2C
                db      $04, $2E, $04, $2E, $08, $27, $04, $2A, $04, $2C, $04, $2E, $04, $2E, $08, $27
                db      $04, $2A, $04, $2C, $04, $2E, $04, $8C, $00, $08, $F6, $1A, $2C, $04, $2E, $04
                db      $31, $04, $33, $04, $33, $08, $2C, $04, $2E, $04, $31, $04, $33, $04, $33, $08
                db      $2C, $04, $2E, $04, $31, $04, $33, $04, $8C, $00, $04, $17, $1B, $8A, $F6, $1A
                db      $93, $02, $0F, $40, $0D, $40, $0B, $40, $0D, $40, $8A, $3D, $1B, $93, $01, $00
                db      $80, $00, $80, $2C, $04, $2E, $04, $31, $04, $33, $04, $33, $08, $2C, $04, $2E
                db      $04, $31, $04, $33, $04, $33, $08, $2C, $04, $2E, $04, $31, $04, $33, $04, $8C
                db      $00, $04, $4E, $1B, $31, $04, $33, $04, $36, $04, $38, $04, $38, $08, $31, $04
                db      $33, $04, $36, $04, $38, $04, $38, $08, $31, $04, $33, $04, $36, $04, $38, $04
                db      $8C, $00, $04, $6F, $1B, $8A, $48, $1B, $82, $25, $25, $01, $04, $01, $04, $00
                db      $10, $01, $04, $01, $04, $00, $08, $01, $08, $00, $04, $01, $0C, $8A, $96, $1B
                db      $82, $15, $15, $00, $08, $01, $08, $8A, $AE, $1B, $82, $15, $15, $01, $10, $01
                db      $10, $8C, $00, $18, $B8, $1B, $01, $08, $01, $08, $8C, $00, $30, $C1, $1B, $82
                db      $15, $15, $01, $04, $82, $10, $10, $01, $04, $01, $04, $01, $04, $8C, $00, $30
                db      $CA, $1B, $8A, $82, $15, $15, $B8, $1B, $82, $15, $15, $0F, $04, $00, $1C, $0F
                db      $04, $00, $1C, $0D, $04, $00, $1C, $0D, $04, $00, $1C, $0B, $04, $00, $1C, $0B
                db      $04, $00, $1C, $0D, $04, $00, $1C, $0D, $04, $00, $1C, $8A, $E6, $1B, $0F, $1C
                db      $28, $1C, $39, $1C, $FF, $FF, $EE, $EE, $DD, $DD, $BB, $BB, $AA, $AA, $99, $99
                db      $88, $88, $77, $77, $55, $55, $33, $33, $22, $22, $11, $11, $02, $FF, $FF, $FF
                db      $FF, $FF, $EE, $EE, $EE, $DD, $DD, $DD, $DD, $CC, $CC, $CC, $CC, $02, $FF, $FF
                db      $02, $3E, $1C, $FF, $00, $44, $1C, $77, $1C, $B0, $3A, $30, $01, $38, $03, $34
                db      $01, $3C, $01, $40, $24, $48, $0F, $44, $2A, $4C, $0E, $50, $10, $58, $1F, $54
                db      $0E, $5C, $14, $60, $07, $68, $13, $64, $0C, $6C, $1F, $70, $07, $78, $00, $74
                db      $00, $7C, $00, $80, $53, $88, $F5, $84, $55, $8C, $05, $02, $B0, $3C, $30, $72
                db      $38, $72, $34, $11, $3C, $02, $40, $25, $48, $08, $44, $1B, $4C, $08, $50, $1F
                db      $58, $0B, $54, $1F, $5C, $0B, $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00
                db      $78, $00, $74, $00, $7C, $00, $80, $12, $88, $05, $84, $13, $8C, $05, $02, $FF
; --- SoundBank_0E (Bank ID $0E, $1CAB..$20E9, 1087 bytes) ---
SoundBank_0E:
                dw      $1CB3, $1DF6, $1DFA, $1E03  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $C0, $1C, $CE, $1C, $DC, $1C, $EA, $1C, $EA, $1C, $EC, $1C, $80, $80, $14
                db      $00, $00, $01, $00, $FA, $1C, $00, $20, $00, $00, $0F, $80, $81, $14, $00, $00
                db      $01, $00, $01, $1D, $00, $20, $00, $00, $0F, $80, $82, $0C, $00, $00, $01, $00
                db      $3D, $1D, $00, $20, $00, $00, $0F, $00, $00, $80, $22, $03, $00, $00, $01, $00
                db      $A4, $1D, $00, $20, $00, $00, $0F, $93, $0B, $01, $FE, $8A, $FA, $1C, $93, $0B
                db      $03, $32, $03, $02, $93, $07, $8D, $27, $35, $32, $8E, $93, $0B, $03, $02, $93
                db      $09, $8D, $19, $2C, $14, $8E, $93, $0B, $03, $02, $93, $0A, $87, $01, $35, $14
                db      $87, $00, $93, $0B, $03, $01, $93, $08, $87, $01, $8D, $27, $33, $64, $8E, $87
                db      $00, $93, $09, $8D, $3A, $50, $8E, $8A, $05, $1D, $93, $0E, $00, $20, $38, $04
                db      $3B, $04, $3F, $04, $8C, $00, $03, $41, $1D, $3D, $04, $40, $04, $44, $04, $8C
                db      $00, $03, $4C, $1D, $93, $0D, $38, $04, $3B, $04, $3F, $04, $8C, $00, $03, $57
                db      $1D, $3D, $04, $40, $04, $44, $04, $8C, $00, $03, $64, $1D, $93, $06, $38, $04
                db      $3B, $04, $3F, $04, $8C, $00, $05, $6F, $1D, $3D, $04, $40, $04, $44, $04, $8C
                db      $00, $05, $7C, $1D, $93, $0D, $38, $04, $3B, $04, $3F, $04, $8C, $00, $05, $87
                db      $1D, $93, $0E, $3D, $04, $40, $04, $44, $04, $8C, $00, $05, $94, $1D, $8A, $3D
                db      $1D, $00, $32, $85, $82, $0F, $1C, $19, $82, $0D, $1A, $16, $82, $0F, $1C, $19
                db      $82, $0E, $1A, $16, $82, $0D, $1E, $14, $82, $0C, $1C, $17, $82, $0B, $1D, $18
                db      $82, $0A, $1A, $12, $82, $08, $1C, $19, $82, $09, $1B, $0D, $82, $07, $20, $0A
                db      $82, $06, $1C, $09, $82, $05, $1A, $08, $82, $04, $1B, $08, $82, $03, $1A, $0C
                db      $82, $02, $19, $0C, $82, $01, $18, $0C, $00, $FA, $00, $FA, $00, $FA, $00, $FA
                db      $8A, $A4, $1D, $F8, $1D, $FF, $02, $FC, $1D, $00, $02, $04, $06, $08, $0A, $FD
                db      $1F, $1E, $52, $1E, $85, $1E, $B8, $1E, $EB, $1E, $1E, $1F, $51, $1F, $84, $1F
                db      $B7, $1F, $EA, $1F, $1D, $20, $50, $20, $83, $20, $B6, $20, $B0, $32, $30, $61
                db      $38, $17, $34, $00, $3C, $01, $40, $2C, $48, $3F, $44, $1F, $4C, $08, $50, $58
                db      $58, $98, $54, $56, $5C, $94, $60, $01, $68, $05, $64, $01, $6C, $08, $70, $01
                db      $78, $01, $74, $01, $7C, $01, $80, $F3, $88, $F3, $84, $34, $8C, $33, $02, $B0
                db      $3B, $30, $0D, $38, $01, $34, $00, $3C, $00, $40, $36, $48, $1F, $44, $1F, $4C
                db      $00, $50, $9F, $58, $1F, $54, $1F, $5C, $1F, $60, $0E, $68, $0D, $64, $09, $6C
                db      $09, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $DF, $88, $DF, $84, $D7, $8C
                db      $D8, $02, $B0, $22, $40, $1E, $48, $3A, $44, $14, $4C, $08, $30, $36, $38, $35
                db      $34, $30, $3C, $32, $50, $DF, $58, $DF, $54, $9F, $5C, $9F, $60, $07, $68, $06
                db      $64, $09, $6C, $06, $70, $07, $78, $06, $74, $06, $7C, $08, $80, $29, $88, $19
                db      $84, $19, $8C, $F9, $02, $B0, $3A, $30, $01, $38, $03, $34, $01, $3C, $01, $40
                db      $24, $48, $0F, $44, $2A, $4C, $00, $50, $10, $58, $1F, $54, $0E, $5C, $14, $60
                db      $07, $68, $13, $64, $0C, $6C, $1F, $70, $07, $78, $00, $74, $00, $7C, $00, $80
                db      $53, $88, $F5, $84, $55, $8C, $05, $02, $B0, $3C, $30, $3A, $38, $12, $34, $10
                db      $3C, $70, $40, $36, $48, $00, $44, $0A, $4C, $00, $50, $16, $58, $81, $54, $98
                db      $5C, $81, $60, $00, $68, $00, $64, $00, $6C, $00, $70, $00, $78, $00, $74, $00
                db      $7C, $00, $80, $05, $88, $04, $84, $03, $8C, $04, $02, $B0, $3A, $30, $01, $38
                db      $03, $34, $01, $3C, $01, $40, $23, $48, $51, $44, $32, $4C, $12, $50, $50, $58
                db      $10, $54, $0E, $5C, $52, $60, $1F, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78
                db      $00, $74, $00, $7C, $00, $80, $08, $88, $08, $84, $08, $8C, $09, $02, $B0, $04
                db      $30, $00, $38, $0F, $34, $00, $3C, $0F, $40, $17, $48, $00, $44, $1F, $4C, $00
                db      $50, $1F, $58, $13, $54, $1F, $5C, $1F, $60, $1F, $68, $1F, $64, $1F, $6C, $1F
                db      $70, $00, $78, $00, $74, $00, $7C, $00, $80, $07, $88, $0E, $84, $0F, $8C, $0F
                db      $02, $B0, $24, $30, $72, $38, $11, $34, $12, $3C, $71, $40, $23, $48, $00, $44
                db      $23, $4C, $04, $50, $0C, $58, $88, $54, $0C, $5C, $88, $60, $1F, $68, $1F, $64
                db      $1F, $6C, $1F, $70, $03, $78, $01, $74, $03, $7C, $01, $80, $05, $88, $09, $84
                db      $05, $8C, $09, $02, $B0, $3A, $30, $15, $38, $70, $34, $11, $3C, $70, $40, $24
                db      $48, $17, $44, $1B, $4C, $06, $50, $9F, $58, $06, $54, $5F, $5C, $1B, $60, $08
                db      $68, $14, $64, $0B, $6C, $14, $70, $06, $78, $02, $74, $04, $7C, $03, $80, $57
                db      $88, $01, $84, $03, $8C, $28, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C
                db      $10, $40, $45, $48, $00, $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14, $5C
                db      $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C
                db      $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $3C, $30, $72, $38, $72
                db      $34, $11, $3C, $02, $40, $25, $48, $00, $44, $1B, $4C, $00, $50, $1F, $58, $0B
                db      $54, $1F, $5C, $0B, $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00, $78, $00
                db      $74, $00, $7C, $00, $80, $12, $88, $05, $84, $13, $8C, $05, $02, $B0, $25, $30
                db      $04, $38, $04, $34, $1A, $3C, $71, $40, $11, $48, $0C, $44, $08, $4C, $08, $50
                db      $1D, $58, $1D, $54, $5B, $5C, $5E, $60, $04, $68, $0F, $64, $0F, $6C, $02, $70
                db      $01, $78, $03, $74, $00, $7C, $03, $80, $22, $88, $13, $84, $13, $8C, $13, $02
                db      $B0, $3A, $30, $01, $38, $03, $34, $01, $3C, $01, $40, $23, $48, $51, $44, $32
                db      $4C, $1A, $50, $50, $58, $10, $54, $0E, $5C, $52, $60, $1F, $68, $1F, $64, $1F
                db      $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $08, $88, $08, $84, $08
                db      $8C, $09, $02, $B0, $3A, $30, $01, $38, $03, $34, $01, $3C, $01, $40, $23, $48
                db      $51, $44, $32, $4C, $1F, $50, $50, $58, $10, $54, $0E, $5C, $52, $60, $1F, $68
                db      $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $08, $88
                db      $08, $84, $08, $8C, $09, $02, $FF
; --- SoundBank_09 (Bank ID $09, $20EA..$21B6, 205 bytes) ---
SoundBank_09:
                dw      $20F2, $32A8, $32C7, $32EC  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $0D, $21, $1B, $21, $29, $21, $37, $21, $45, $21, $53, $21, $55, $21, $63
                db      $21, $71, $21, $7F, $21, $8D, $21, $9B, $21, $A9, $21, $80, $80, $08, $00, $00
                db      $01, $00, $EB, $24, $00, $20, $00, $00, $0F, $80, $81, $08, $00, $00, $01, $00
                db      $21, $25, $00, $20, $00, $00, $0F, $80, $82, $08, $00, $00, $01, $00, $43, $25
                db      $00, $20, $00, $00, $0F, $80, $20, $08, $00, $00, $01, $00, $65, $25, $00, $20
                db      $00, $00, $0F, $80, $21, $08, $00, $00, $01, $00, $0D, $26, $00, $20, $02, $00
                db      $0F, $00, $00, $80, $40, $08, $00, $00, $01, $00, $B7, $26, $00, $20, $00, $00
                db      $0F, $80, $41, $08, $00, $00, $01, $00, $BE, $27, $00, $20, $00, $00, $0F, $80
                db      $42, $08, $00, $00, $01, $00, $48, $28, $00, $20, $00, $00, $0F, $80, $43, $08
                db      $00, $00, $01, $00, $43, $29, $00, $20, $00, $00, $0F, $80, $44, $08, $00, $00
                db      $01, $00, $EC, $29, $00, $20, $00, $00, $0F, $80, $45, $08, $00, $00, $01, $00
                db      $90, $2A, $00, $20, $00, $00, $0F, $80, $10, $08, $00, $00, $01, $00, $34, $2B
                db      $00, $20, $00, $02, $0F
; --- SoundBank_0A (Bank ID $0A, $21B7..$2283, 205 bytes) ---
SoundBank_0A:
                dw      $21BF, $32A8, $32C7, $32EC  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $DA, $21, $E8, $21, $F6, $21, $04, $22, $12, $22, $20, $22, $22, $22, $30
                db      $22, $3E, $22, $4C, $22, $5A, $22, $68, $22, $76, $22, $80, $80, $08, $00, $00
                db      $01, $00, $EE, $24, $00, $20, $00, $00, $0F, $80, $81, $08, $00, $00, $01, $00
                db      $24, $25, $00, $20, $00, $00, $0F, $80, $82, $08, $00, $00, $01, $00, $46, $25
                db      $00, $20, $00, $00, $0F, $80, $20, $08, $00, $00, $01, $00, $6D, $25, $00, $20
                db      $00, $00, $0F, $80, $21, $08, $00, $00, $01, $00, $15, $26, $00, $20, $00, $00
                db      $0F, $00, $00, $80, $40, $08, $00, $00, $01, $00, $00, $27, $00, $20, $00, $00
                db      $0F, $80, $41, $08, $00, $00, $01, $00, $E9, $27, $00, $20, $00, $00, $0F, $80
                db      $42, $08, $00, $00, $01, $00, $74, $28, $00, $20, $00, $00, $0F, $80, $43, $08
                db      $00, $00, $01, $00, $79, $29, $00, $20, $00, $00, $0F, $80, $44, $08, $00, $00
                db      $01, $00, $1D, $2A, $00, $20, $00, $00, $0F, $80, $45, $08, $00, $00, $01, $00
                db      $C1, $2A, $00, $20, $00, $00, $0F, $80, $10, $08, $00, $00, $01, $00, $3A, $2B
                db      $00, $20, $00, $02, $0F
; --- SoundBank_0B (Bank ID $0B, $2284..$2350, 205 bytes) ---
SoundBank_0B:
                dw      $228C, $32A8, $32C7, $32EC  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $A7, $22, $B5, $22, $C3, $22, $D1, $22, $DF, $22, $ED, $22, $EF, $22, $FD
                db      $22, $0B, $23, $19, $23, $27, $23, $35, $23, $43, $23, $80, $80, $08, $00, $00
                db      $01, $00, $07, $25, $00, $20, $00, $00, $0F, $80, $81, $08, $00, $00, $01, $00
                db      $2B, $25, $00, $20, $00, $00, $0F, $80, $82, $08, $00, $00, $01, $00, $4D, $25
                db      $00, $20, $00, $00, $0F, $80, $20, $08, $00, $00, $01, $00, $7D, $25, $00, $20
                db      $00, $00, $0F, $80, $21, $08, $00, $00, $01, $00, $25, $26, $00, $20, $00, $00
                db      $0F, $00, $00, $80, $40, $08, $00, $00, $01, $00, $18, $27, $00, $20, $00, $00
                db      $0F, $80, $41, $08, $00, $00, $01, $00, $00, $28, $00, $20, $00, $00, $0F, $80
                db      $42, $08, $00, $00, $01, $00, $A5, $28, $00, $20, $00, $00, $0F, $80, $43, $08
                db      $00, $00, $01, $00, $8E, $29, $00, $20, $00, $00, $0F, $80, $44, $08, $00, $00
                db      $01, $00, $3A, $2A, $00, $20, $00, $00, $0F, $80, $45, $08, $00, $00, $01, $00
                db      $DE, $2A, $00, $20, $00, $00, $0F, $80, $10, $08, $00, $00, $01, $00, $50, $2B
                db      $00, $20, $00, $02, $0F
; --- SoundBank_0C (Bank ID $0C, $2351..$241D, 205 bytes) ---
SoundBank_0C:
                dw      $2359, $32A8, $32C7, $32EC  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $74, $23, $82, $23, $90, $23, $9E, $23, $AC, $23, $BA, $23, $BC, $23, $CA
                db      $23, $D8, $23, $E6, $23, $F4, $23, $02, $24, $10, $24, $80, $80, $08, $00, $00
                db      $01, $00, $12, $25, $00, $20, $00, $00, $0F, $80, $81, $08, $00, $00, $01, $00
                db      $32, $25, $00, $20, $00, $00, $0F, $80, $82, $08, $00, $00, $01, $00, $54, $25
                db      $00, $20, $00, $00, $0F, $80, $20, $08, $00, $00, $01, $00, $8D, $25, $00, $20
                db      $00, $00, $0F, $80, $21, $08, $00, $00, $01, $00, $35, $26, $00, $20, $00, $00
                db      $0F, $00, $00, $80, $40, $08, $00, $00, $01, $00, $30, $27, $00, $20, $00, $00
                db      $0F, $80, $41, $08, $00, $00, $01, $00, $17, $28, $00, $20, $00, $00, $0F, $80
                db      $42, $08, $00, $00, $01, $00, $D6, $28, $00, $20, $00, $00, $0F, $80, $43, $08
                db      $00, $00, $01, $00, $A3, $29, $00, $20, $00, $00, $0F, $80, $44, $08, $00, $00
                db      $01, $00, $57, $2A, $00, $20, $00, $00, $0F, $80, $45, $08, $00, $00, $01, $00
                db      $FB, $2A, $00, $20, $00, $00, $0F, $80, $10, $08, $00, $00, $01, $00, $66, $2B
                db      $00, $20, $00, $02, $0F
; --- SoundBank_0D (Bank ID $0D, $241E..$34C9, 4268 bytes) ---
SoundBank_0D:
                dw      $2426, $32A8, $32C7, $32EC  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $41, $24, $4F, $24, $5D, $24, $6B, $24, $79, $24, $87, $24, $89, $24, $97
                db      $24, $A5, $24, $B3, $24, $C1, $24, $CF, $24, $DD, $24, $80, $80, $08, $00, $00
                db      $01, $00, $15, $25, $00, $20, $00, $00, $0F, $80, $81, $08, $00, $00, $01, $00
                db      $39, $25, $00, $20, $00, $00, $0F, $80, $82, $08, $00, $00, $01, $00, $5B, $25
                db      $00, $20, $00, $00, $0F, $80, $20, $08, $00, $00, $01, $00, $FA, $25, $00, $20
                db      $00, $00, $0F, $80, $21, $08, $00, $00, $01, $00, $A4, $26, $00, $20, $00, $00
                db      $0F, $00, $00, $80, $40, $08, $00, $00, $01, $00, $A3, $27, $00, $20, $00, $00
                db      $0F, $80, $41, $08, $00, $00, $01, $00, $2E, $28, $00, $20, $00, $00, $0F, $80
                db      $42, $08, $00, $00, $01, $00, $0F, $29, $00, $20, $00, $00, $0F, $80, $43, $08
                db      $00, $00, $01, $00, $D4, $29, $00, $20, $00, $00, $0F, $80, $44, $08, $00, $00
                db      $01, $00, $70, $2A, $00, $20, $00, $00, $0F, $80, $45, $08, $00, $00, $01, $00
                db      $14, $2B, $00, $20, $00, $00, $0F, $80, $10, $08, $00, $00, $01, $00, $6C, $2B
                db      $00, $20, $00, $02, $0F, $88, $85, $2B, $93, $03, $88, $AA, $2C, $93, $04, $2C
                db      $1E, $2E, $03, $2F, $03, $30, $03, $31, $03, $32, $03, $33, $03, $34, $03, $35
                db      $03, $93, $06, $8B, $0C, $88, $AA, $2C, $2C, $36, $8B, $F4, $88, $14, $2E, $93
                db      $03, $88, $AA, $2C, $93, $04, $2C, $36, $8A, $EB, $24, $88, $DA, $2B, $8B, $0C
                db      $88, $2A, $2D, $8B, $F4, $8B, $0C, $88, $2A, $2D, $8B, $F4, $8B, $0C, $88, $0B
                db      $2F, $8B, $F4, $8B, $0C, $88, $2A, $2D, $8B, $F4, $8A, $21, $25, $88, $2F, $2C
                db      $8B, $0C, $88, $98, $2D, $8B, $F4, $8B, $0C, $88, $98, $2D, $8B, $F4, $8B, $0C
                db      $88, $B0, $2F, $8B, $F4, $8B, $0C, $88, $98, $2D, $8B, $F4, $8A, $43, $25, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $86
                db      $00, $87, $00, $82, $0A, $3A, $12, $82, $0B, $3A, $12, $82, $0B, $3A, $12, $82
                db      $0C, $31, $06, $33, $06, $35, $06, $38, $06, $35, $06, $33, $06, $31, $06, $82
                db      $0A, $31, $12, $82, $0B, $31, $12, $82, $0B, $31, $12, $82, $0C, $38, $06, $2E
                db      $06, $31, $06, $35, $06, $2E, $06, $31, $06, $33, $06, $82, $0A, $33, $18, $82
                db      $0B, $33, $12, $82, $0B, $33, $12, $82, $0C, $31, $0C, $30, $0C, $31, $0C, $30
                db      $03, $00, $03, $2E, $03, $00, $03, $2C, $03, $00, $03, $2E, $03, $00, $4B, $8C
                db      $00, $02, $95, $25, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0
                db      $00, $C0, $00, $C0, $8A, $65, $25, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $86, $00, $8B, $0C, $82, $05, $3A, $12, $82
                db      $06, $3A, $12, $82, $06, $3A, $12, $82, $07, $31, $06, $33, $06, $35, $06, $38
                db      $06, $35, $06, $33, $06, $31, $06, $82, $05, $31, $12, $82, $06, $31, $12, $82
                db      $06, $31, $12, $82, $07, $38, $06, $2E, $06, $31, $06, $35, $06, $2E, $06, $31
                db      $06, $33, $06, $82, $05, $33, $18, $82, $06, $33, $12, $82, $06, $33, $12, $82
                db      $07, $31, $0C, $30, $0C, $31, $0C, $30, $03, $00, $03, $2E, $03, $00, $03, $2C
                db      $03, $00, $03, $2E, $03, $00, $4B, $8B, $F4, $8C, $00, $02, $3D, $26, $00, $C0
                db      $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $8A, $0D
                db      $26, $82, $20, $20, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $8C, $00, $07, $BA
                db      $26, $01, $0C, $01, $0C, $01, $06, $01, $03, $01, $03, $01, $0C, $01, $0C, $01
                db      $0C, $01, $0C, $01, $0C, $8C, $00, $06, $D3, $26, $01, $06, $01, $06, $01, $06
                db      $00, $0C, $01, $06, $00, $06, $01, $06, $00, $12, $01, $03, $01, $03, $00, $06
                db      $01, $03, $01, $03, $00, $06, $01, $03, $01, $03, $82, $20, $20, $01, $0C, $01
                db      $0C, $01, $0C, $01, $0C, $8C, $00, $1F, $00, $27, $01, $0C, $01, $0C, $00, $15
                db      $01, $03, $82, $20, $20, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $8C, $00, $1F
                db      $18, $27, $01, $0C, $01, $0C, $00, $15, $01, $03, $82, $30, $30, $01, $09, $01
                db      $03, $01, $06, $01, $06, $00, $18, $01, $09, $01, $09, $01, $06, $00, $06, $01
                db      $03, $01, $03, $00, $0C, $8C, $00, $07, $30, $27, $01, $09, $01, $03, $01, $06
                db      $01, $06, $00, $18, $01, $03, $01, $03, $01, $03, $01, $03, $00, $06, $01, $03
                db      $01, $03, $01, $06, $01, $06, $00, $03, $01, $09, $01, $09, $01, $03, $01, $06
                db      $01, $06, $00, $18, $01, $09, $01, $09, $01, $06, $00, $06, $01, $03, $01, $03
                db      $00, $0C, $8C, $00, $07, $70, $27, $01, $09, $01, $03, $01, $06, $01, $06, $00
                db      $18, $00, $06, $01, $06, $01, $0C, $01, $06, $01, $06, $00, $0C, $82, $20, $20
                db      $01, $0C, $01, $0C, $01, $0C, $01, $0C, $8C, $00, $1F, $A3, $27, $01, $0C, $01
                db      $0C, $00, $15, $01, $03, $8A, $BA, $26, $82, $30, $0A, $00, $C0, $00, $C0, $00
                db      $C0, $00, $60, $00, $18, $01, $06, $00, $12, $81, $01, $00, $60, $00, $60, $00
                db      $60, $01, $0C, $82, $1E, $0A, $01, $0C, $82, $30, $0A, $01, $18, $01, $18, $01
                db      $18, $81, $08, $82, $30, $0A, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0
                db      $00, $C0, $00, $C0, $00, $90, $00, $2A, $01, $06, $82, $30, $0A, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $2A, $01
                db      $06, $82, $30, $0A, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0
                db      $00, $C0, $00, $90, $00, $2D, $01, $03, $82, $30, $0A, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $2A, $01, $06, $8A
                db      $C1, $27, $82, $20, $20, $00, $C0, $00, $90, $00, $0C, $01, $0C, $00, $0C, $01
                db      $0C, $00, $0C, $01, $0C, $00, $0C, $01, $0C, $8C, $00, $06, $57, $28, $01, $06
                db      $01, $06, $01, $0C, $00, $06, $01, $06, $00, $06, $01, $06, $00, $30, $82, $20
                db      $20, $00, $0C, $01, $0C, $00, $0C, $01, $0C, $8C, $00, $0F, $74, $28, $00, $0C
                db      $01, $0C, $00, $0C, $01, $03, $01, $03, $01, $03, $01, $03, $00, $0C, $01, $0C
                db      $00, $0C, $01, $0C, $8C, $00, $0F, $92, $28, $00, $0C, $01, $0C, $00, $18, $82
                db      $20, $20, $00, $0C, $01, $0C, $00, $0C, $01, $0C, $8C, $00, $0F, $A5, $28, $00
                db      $0C, $01, $0C, $00, $0C, $01, $03, $01, $03, $01, $03, $01, $03, $00, $0C, $01
                db      $0C, $00, $0C, $01, $0C, $8C, $00, $0F, $C3, $28, $00, $0C, $01, $0C, $00, $18
                db      $82, $30, $30, $00, $18, $01, $18, $00, $24, $01, $0C, $8C, $00, $07, $D6, $28
                db      $00, $18, $01, $18, $00, $0C, $01, $0C, $00, $0C, $01, $0C, $00, $18, $01, $18
                db      $00, $24, $01, $0C, $8C, $00, $07, $F2, $28, $00, $18, $01, $18, $00, $06, $01
                db      $06, $01, $0C, $01, $06, $01, $06, $00, $0C, $82, $20, $20, $00, $0C, $01, $0C
                db      $00, $0C, $01, $0C, $8C, $00, $0F, $0F, $29, $00, $0C, $01, $0C, $00, $0C, $01
                db      $03, $01, $03, $01, $03, $01, $03, $00, $0C, $01, $0C, $00, $0C, $01, $0C, $8C
                db      $00, $0F, $2D, $29, $00, $0C, $01, $0C, $00, $18, $8A, $4B, $28, $82, $20, $20
                db      $01, $03, $82, $12, $12, $01, $03, $01, $03, $01, $03, $8C, $00, $1F, $46, $29
                db      $00, $0C, $82, $20, $20, $01, $03, $82, $12, $12, $01, $03, $01, $03, $01, $03
                db      $8C, $00, $18, $58, $29, $01, $06, $01, $06, $01, $12, $01, $06, $01, $06, $01
                db      $06, $01, $30, $82, $20, $20, $01, $03, $82, $12, $12, $01, $03, $01, $03, $01
                db      $03, $8C, $00, $7E, $79, $29, $00, $18, $82, $20, $20, $01, $03, $82, $12, $12
                db      $01, $03, $01, $03, $01, $03, $8C, $00, $7E, $8E, $29, $00, $18, $82, $20, $20
                db      $01, $06, $82, $12, $12, $01, $03, $01, $03, $8C, $00, $07, $A3, $29, $01, $03
                db      $01, $03, $01, $03, $01, $03, $8C, $01, $0F, $A3, $29, $82, $20, $20, $01, $06
                db      $82, $12, $12, $01, $03, $01, $03, $8C, $00, $04, $C1, $29, $01, $30, $82, $20
                db      $20, $01, $03, $82, $12, $12, $01, $03, $01, $03, $01, $03, $8C, $00, $7E, $D4
                db      $29, $00, $18, $8A, $46, $29, $82, $1D, $1D, $00, $C0, $00, $90, $00, $24, $00
                db      $09, $01, $03, $00, $C0, $00, $60, $00, $15, $01, $03, $00, $18, $81, $01, $00
                db      $60, $00, $60, $01, $0C, $82, $0F, $0F, $01, $0C, $82, $1D, $1D, $01, $18, $01
                db      $18, $01, $18, $00, $60, $81, $08, $82, $1D, $1D, $00, $C0, $00, $C0, $00, $C0
                db      $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $21, $01, $03, $01, $03
                db      $01, $03, $00, $06, $82, $1D, $1D, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $90, $00, $21, $01, $03, $01, $03, $01, $03, $00
                db      $06, $82, $1D, $1D, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0
                db      $00, $C0, $00, $90, $00, $24, $00, $06, $01, $06, $82, $1D, $1D, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $21, $01
                db      $03, $01, $03, $01, $03, $00, $06, $8A, $EF, $29, $82, $0A, $30, $00, $C0, $00
                db      $90, $00, $18, $01, $0C, $00, $0C, $00, $C0, $00, $60, $00, $12, $01, $06, $00
                db      $18, $81, $01, $00, $60, $01, $0C, $82, $0A, $1E, $01, $0C, $82, $0A, $30, $01
                db      $18, $01, $18, $01, $18, $00, $60, $00, $60, $81, $08, $82, $0A, $30, $00, $C0
                db      $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $18
                db      $01, $03, $01, $03, $01, $03, $00, $0F, $82, $0A, $30, $00, $C0, $00, $C0, $00
                db      $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $18, $01, $03, $01
                db      $03, $01, $03, $00, $0F, $82, $0A, $30, $00, $C0, $00, $C0, $00, $C0, $00, $C0
                db      $00, $C0, $00, $C0, $00, $C0, $00, $90, $00, $24, $01, $03, $01, $09, $82, $0A
                db      $30, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00, $C0, $00
                db      $90, $00, $18, $01, $03, $01, $03, $01, $03, $00, $0F, $8A, $93, $2A, $82, $15
                db      $15, $88, $84, $2C, $82, $15, $15, $88, $97, $30, $08, $06, $14, $06, $09, $06
                db      $15, $06, $0A, $06, $16, $06, $0C, $06, $18, $06, $82, $15, $15, $88, $97, $30
                db      $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06
                db      $82, $15, $15, $88, $A4, $31, $82, $15, $15, $88, $97, $30, $08, $06, $14, $06
                db      $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $8A, $37, $2B, $8B
                db      $0C, $93, $01, $25, $24, $25, $06, $25, $36, $25, $1E, $93, $02, $25, $06, $00
                db      $06, $93, $01, $25, $36, $25, $24, $25, $06, $25, $36, $25, $1E, $93, $02, $25
                db      $06, $00, $06, $93, $01, $25, $36, $31, $24, $31, $06, $31, $36, $31, $1E, $93
                db      $02, $31, $06, $00, $06, $93, $01, $31, $36, $31, $24, $31, $06, $31, $36, $93
                db      $02, $33, $06, $33, $06, $33, $06, $00, $0C, $33, $06, $00, $06, $31, $06, $8B
                db      $F4, $00, $30, $89, $8B, $0C, $93, $01, $20, $24, $20, $06, $22, $36, $21, $1E
                db      $93, $02, $21, $06, $00, $06, $93, $01, $20, $36, $20, $24, $20, $06, $22, $36
                db      $21, $1E, $93, $02, $21, $06, $00, $06, $93, $01, $20, $36, $2C, $24, $2C, $06
                db      $2E, $36, $2D, $1E, $93, $02, $2D, $06, $00, $06, $93, $01, $2C, $36, $2C, $24
                db      $2C, $06, $2E, $36, $93, $02, $2D, $06, $2D, $06, $2D, $06, $00, $0C, $2D, $06
                db      $00, $06, $2C, $06, $8B, $F4, $00, $30, $89, $8B, $0C, $93, $01, $1D, $24, $1D
                db      $06, $1E, $36, $1E, $1E, $93, $02, $1E, $06, $00, $06, $93, $01, $1D, $36, $1D
                db      $24, $1D, $06, $1E, $36, $1E, $1E, $93, $02, $1E, $06, $00, $06, $93, $01, $1D
                db      $36, $29, $24, $29, $06, $2A, $36, $2A, $1E, $93, $02, $2A, $06, $00, $06, $93
                db      $01, $29, $36, $29, $24, $29, $06, $2A, $36, $93, $02, $2A, $06, $2A, $06, $2A
                db      $06, $00, $0C, $2A, $06, $00, $06, $29, $06, $8B, $F4, $00, $30, $89, $01, $06
                db      $0D, $06, $01, $06, $0D, $06, $01, $06, $0D, $06, $01, $06, $0D, $06, $8C, $00
                db      $0E, $84, $2C, $01, $06, $01, $06, $01, $06, $00, $0C, $01, $06, $00, $06, $01
                db      $06, $00, $30, $89, $87, $01, $2A, $12, $29, $06, $29, $30, $20, $0C, $22, $0C
                db      $2A, $12, $29, $06, $29, $3C, $00, $0C, $2A, $12, $29, $06, $29, $30, $27, $0C
                db      $29, $0C, $2A, $30, $2D, $12, $2C, $12, $2A, $0C, $8C, $00, $02, $AA, $2C, $29
                db      $3C, $1D, $0C, $20, $0C, $27, $0C, $26, $24, $23, $0C, $22, $20, $20, $08, $1E
                db      $08, $1D, $0C, $1E, $06, $1B, $30, $1B, $06, $1D, $06, $1E, $0C, $20, $06, $22
                db      $24, $21, $0C, $2A, $18, $27, $18, $29, $3C, $1D, $0C, $20, $0C, $27, $0C, $26
                db      $36, $29, $06, $26, $06, $23, $06, $22, $06, $20, $06, $1E, $06, $1D, $06, $1B
                db      $24, $1D, $0C, $1E, $08, $1D, $08, $1E, $08, $20, $08, $1E, $08, $20, $08, $22
                db      $24, $20, $06, $89, $93, $05, $20, $12, $20, $06, $00, $0C, $20, $12, $20, $06
                db      $00, $0C, $20, $06, $20, $06, $00, $0C, $20, $12, $20, $06, $00, $0C, $20, $12
                db      $20, $06, $00, $0C, $20, $06, $20, $06, $00, $0C, $22, $12, $22, $06, $00, $0C
                db      $22, $12, $22, $06, $00, $0C, $22, $0C, $22, $0C, $1E, $18, $00, $06, $22, $12
                db      $21, $18, $1E, $0C, $1E, $0C, $8C, $00, $02, $2A, $2D, $20, $60, $1D, $30, $1D
                db      $18, $1D, $0C, $1D, $0C, $1E, $60, $1E, $30, $21, $18, $21, $18, $20, $60, $1D
                db      $30, $1D, $18, $1D, $0C, $1D, $0C, $1E, $60, $1E, $24, $1E, $06, $20, $2A, $00
                db      $0C, $89, $93, $05, $25, $12, $24, $06, $00, $0C, $27, $12, $25, $06, $00, $0C
                db      $24, $06, $25, $06, $00, $0C, $25, $12, $23, $06, $00, $0C, $27, $12, $25, $06
                db      $00, $0C, $23, $06, $25, $06, $00, $0C, $25, $12, $24, $06, $00, $0C, $27, $12
                db      $25, $06, $00, $0C, $24, $0C, $25, $0C, $25, $18, $00, $06, $27, $06, $29, $06
                db      $27, $1E, $25, $0C, $27, $0C, $8C, $00, $02, $98, $2D, $29, $54, $27, $0C, $26
                db      $30, $23, $18, $22, $0C, $20, $0C, $27, $30, $25, $18, $27, $18, $25, $30, $27
                db      $18, $2A, $18, $29, $54, $27, $0C, $26, $30, $23, $18, $22, $0C, $20, $0C, $27
                db      $30, $25, $18, $27, $18, $25, $24, $25, $06, $2C, $2A, $00, $0C, $89, $93, $07
                db      $31, $03, $00, $03, $31, $03, $00, $03, $30, $03, $00, $03, $31, $03, $00, $03
                db      $00, $18, $00, $12, $2E, $03, $00, $03, $30, $03, $00, $03, $93, $08, $31, $06
                db      $00, $0C, $93, $07, $31, $03, $00, $03, $31, $03, $00, $03, $30, $03, $00, $03
                db      $31, $03, $00, $03, $00, $18, $00, $12, $2E, $03, $00, $03, $30, $03, $00, $03
                db      $93, $08, $31, $06, $00, $0C, $93, $07, $33, $03, $00, $03, $33, $03, $00, $03
                db      $31, $03, $00, $03, $33, $03, $00, $03, $00, $18, $00, $12, $30, $03, $00, $03
                db      $31, $03, $00, $03, $93, $08, $33, $06, $00, $0C, $93, $07, $31, $03, $00, $03
                db      $31, $03, $00, $03, $30, $03, $00, $03, $31, $03, $00, $03, $00, $18, $00, $30
                db      $8C, $00, $02, $14, $2E, $88, $B8, $2E, $00, $30, $88, $B8, $2E, $00, $06, $36
                db      $03, $00, $03, $36, $03, $00, $09, $38, $03, $00, $03, $93, $09, $38, $06, $00
                db      $0C, $89, $35, $03, $00, $03, $35, $03, $00, $03, $33, $03, $00, $03, $35, $03
                db      $00, $03, $00, $48, $93, $07, $35, $03, $00, $03, $35, $03, $00, $03, $33, $03
                db      $00, $03, $35, $03, $00, $4B, $93, $07, $33, $03, $00, $03, $33, $03, $00, $03
                db      $31, $03, $00, $03, $33, $03, $00, $1B, $93, $08, $00, $0C, $31, $0C, $30, $0C
                db      $31, $0C, $93, $07, $31, $03, $00, $03, $31, $03, $00, $03, $30, $03, $00, $03
                db      $31, $03, $00, $1B, $89, $93, $07, $2E, $03, $00, $03, $2E, $03, $00, $03, $2C
                db      $03, $00, $03, $2E, $03, $00, $4B, $2E, $03, $00, $03, $2E, $03, $00, $03, $2C
                db      $03, $00, $03, $2E, $03, $00, $4B, $30, $03, $00, $03, $30, $03, $00, $03, $2E
                db      $03, $00, $03, $30, $03, $00, $4B, $2E, $03, $00, $03, $2E, $03, $00, $03, $2C
                db      $03, $00, $03, $2E, $03, $00, $4B, $8C, $00, $02, $0B, $2F, $88, $6F, $2F, $00
                db      $30, $88, $6F, $2F, $00, $06, $2E, $03, $00, $03, $2E, $03, $00, $09, $30, $03
                db      $00, $03, $93, $09, $30, $06, $00, $0C, $89, $31, $03, $00, $03, $31, $03, $00
                db      $03, $30, $03, $00, $03, $31, $03, $00, $4B, $31, $03, $00, $03, $31, $03, $00
                db      $03, $30, $03, $00, $03, $31, $03, $00, $4B, $30, $03, $00, $03, $30, $03, $00
                db      $03, $2E, $03, $00, $03, $30, $03, $00, $4B, $2E, $03, $00, $03, $2E, $03, $00
                db      $03, $2C, $03, $00, $03, $2E, $03, $00, $1B, $89, $93, $07, $29, $03, $00, $03
                db      $29, $03, $00, $03, $27, $03, $00, $03, $29, $03, $00, $1B, $00, $12, $29, $03
                db      $00, $03, $29, $03, $00, $03, $93, $08, $29, $06, $00, $0C, $93, $07, $2A, $03
                db      $00, $03, $2A, $03, $00, $03, $29, $03, $00, $03, $2A, $03, $00, $1B, $00, $12
                db      $2A, $03, $00, $03, $2A, $03, $00, $03, $93, $08, $2A, $06, $00, $0C, $93, $07
                db      $2C, $03, $00, $03, $2C, $03, $00, $03, $2A, $03, $00, $03, $2C, $03, $00, $1B
                db      $00, $12, $2C, $03, $00, $03, $2C, $03, $00, $03, $93, $08, $2C, $06, $00, $0C
                db      $93, $07, $29, $03, $00, $03, $29, $03, $00, $03, $27, $03, $00, $03, $29, $03
                db      $00, $4B, $8C, $00, $02, $B0, $2F, $88, $4A, $30, $00, $30, $88, $4A, $30, $00
                db      $06, $2A, $03, $00, $03, $2A, $03, $00, $09, $2C, $03, $00, $03, $93, $09, $2C
                db      $06, $00, $0C, $89, $2E, $03, $00, $03, $2E, $03, $00, $03, $2C, $03, $00, $03
                db      $2E, $03, $00, $4B, $2E, $03, $00, $03, $2E, $03, $00, $03, $2C, $03, $00, $03
                db      $2E, $03, $00, $4B, $2C, $03, $00, $03, $2C, $03, $00, $03, $2A, $03, $00, $03
                db      $2C, $03, $00, $1B, $93, $08, $00, $0C, $2C, $0C, $2C, $0C, $2C, $0C, $93, $07
                db      $29, $03, $00, $03, $29, $03, $00, $03, $27, $03, $00, $03, $29, $03, $00, $1B
                db      $89, $01, $06, $0D, $06, $01, $06, $0D, $06, $01, $06, $0D, $06, $01, $06, $0D
                db      $06, $01, $06, $0D, $06, $01, $06, $0D, $06, $01, $06, $0D, $06, $01, $06, $0D
                db      $06, $0B, $06, $17, $06, $0B, $06, $17, $06, $0B, $06, $17, $06, $0B, $06, $17
                db      $06, $0B, $06, $17, $06, $0B, $06, $17, $06, $0B, $06, $17, $06, $0B, $06, $17
                db      $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16
                db      $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16
                db      $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12
                db      $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12
                db      $06, $8C, $00, $02, $97, $30, $88, $33, $31, $06, $06, $12, $06, $06, $06, $12
                db      $06, $06, $06, $12, $06, $06, $06, $12, $06, $88, $33, $31, $89, $05, $06, $11
                db      $06, $05, $06, $11, $06, $05, $06, $11, $06, $05, $06, $11, $06, $05, $06, $11
                db      $06, $05, $06, $11, $06, $05, $06, $11, $06, $05, $06, $11, $06, $0A, $06, $16
                db      $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16
                db      $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $03, $06, $0F
                db      $06, $03, $06, $0F, $06, $03, $06, $0F, $06, $03, $06, $0F, $06, $03, $06, $0F
                db      $06, $03, $06, $0F, $06, $03, $06, $0F, $06, $03, $06, $0F, $06, $06, $06, $12
                db      $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $89, $0A, $06
                db      $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06
                db      $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $06, $06
                db      $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06
                db      $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $08, $06
                db      $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08, $06
                db      $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $0A, $06
                db      $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06
                db      $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $8C, $00
                db      $03, $A4, $31, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A
                db      $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A
                db      $06, $16, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06
                db      $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06, $06, $12, $06, $06
                db      $06, $12, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08
                db      $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08, $06, $14, $06, $08
                db      $06, $14, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A, $06, $16, $06, $0A
                db      $06, $16, $06, $00, $06, $06, $06, $06, $06, $00, $06, $08, $06, $08, $06, $00
                db      $0C, $89, $AC, $32, $AE, $32, $FF, $02, $FF, $FF, $FF, $EE, $EE, $EE, $DD, $DD
                db      $DD, $CC, $CC, $BB, $BB, $AA, $AA, $99, $99, $88, $77, $66, $55, $44, $33, $22
                db      $02, $CB, $32, $E9, $32, $00, $01, $01, $01, $02, $02, $02, $03, $03, $03, $04
                db      $04, $05, $05, $06, $06, $05, $05, $04, $04, $03, $03, $03, $02, $02, $02, $01
                db      $01, $01, $FD, $FF, $EE, $00, $FE, $32, $31, $33, $64, $33, $97, $33, $CA, $33
                db      $FD, $33, $30, $34, $63, $34, $96, $34, $B0, $30, $30, $00, $38, $00, $34, $00
                db      $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $0E, $50, $1F, $58, $1F, $54, $1F
                db      $5C, $1F, $60, $06, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00
                db      $7C, $00, $80, $F0, $88, $00, $84, $00, $8C, $01, $02, $B0, $30, $30, $00, $38
                db      $00, $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $0E, $50, $1F, $58
                db      $1F, $54, $1F, $5C, $9F, $60, $06, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78
                db      $00, $74, $00, $7C, $00, $80, $F0, $88, $00, $84, $00, $8C, $08, $02, $B0, $35
                db      $30, $52, $38, $44, $34, $23, $3C, $42, $40, $15, $48, $12, $44, $12, $4C, $0C
                db      $50, $DF, $58, $DF, $54, $DF, $5C, $DF, $60, $00, $68, $03, $64, $03, $6C, $03
                db      $70, $00, $78, $00, $74, $00, $7C, $00, $80, $0F, $88, $2F, $84, $2F, $8C, $2F
                db      $02, $B0, $35, $30, $52, $38, $44, $34, $23, $3C, $42, $40, $15, $48, $16, $44
                db      $16, $4C, $11, $50, $DF, $58, $D8, $54, $D8, $5C, $D8, $60, $00, $68, $00, $64
                db      $00, $6C, $00, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $0F, $88, $00, $84
                db      $00, $8C, $00, $02, $B0, $30, $30, $00, $38, $00, $34, $00, $3C, $00, $40, $1B
                db      $48, $1F, $44, $18, $4C, $11, $50, $1F, $58, $1F, $54, $1F, $5C, $DF, $60, $06
                db      $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $F0
                db      $88, $00, $84, $00, $8C, $01, $02, $B0, $35, $30, $52, $38, $44, $34, $23, $3C
                db      $42, $40, $15, $48, $10, $44, $11, $4C, $0B, $50, $DF, $58, $D8, $54, $D8, $5C
                db      $D8, $60, $00, $68, $03, $64, $03, $6C, $03, $70, $00, $78, $00, $74, $00, $7C
                db      $00, $80, $0F, $88, $20, $84, $20, $8C, $20, $02, $B0, $30, $30, $00, $38, $00
                db      $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $04, $50, $1F, $58, $1F
                db      $54, $1F, $5C, $1F, $60, $06, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00
                db      $74, $00, $7C, $05, $80, $F0, $88, $00, $84, $00, $8C, $17, $02, $B0, $30, $30
                db      $00, $38, $00, $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $04, $50
                db      $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $06, $68, $1F, $64, $1F, $6C, $1F, $70
                db      $00, $78, $00, $74, $00, $7C, $05, $80, $F0, $88, $00, $84, $00, $8C, $16, $02
                db      $B0, $30, $30, $00, $38, $00, $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18
                db      $4C, $05, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $06, $68, $1F, $64, $1F
                db      $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $05, $80, $F0, $88, $00, $84, $00
                db      $8C, $14, $02, $FF
; --- SoundBank_0F (Bank ID $0F, $34CA..$3559, 144 bytes) ---
SoundBank_0F:
                dw      $34D2, $3501, $3524, $3524  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $02, $D7, $34, $E5, $34, $80, $21, $0A, $00, $00, $01, $00, $F3, $34, $00, $20
                db      $00, $00, $0F, $80, $22, $0A, $00, $00, $01, $00, $FA, $34, $00, $20, $00, $00
                db      $0F, $86, $01, $8D, $31, $3D, $0C, $84, $86, $01, $8D, $31, $3D, $0C, $84, $03
                db      $35, $6A, $BC, $DE, $FF, $FF, $FF, $AA, $55, $AA, $FF, $FF, $AA, $55, $AA, $FF
                db      $EE, $DD, $CC, $BB, $BB, $AA, $AA, $99, $99, $88, $88, $77, $77, $66, $55, $44
                db      $33, $02, $26, $35, $30, $07, $38, $02, $34, $02, $3C, $02, $40, $02, $48, $02
                db      $44, $02, $4C, $02, $50, $1F, $58, $1C, $54, $10, $5C, $12, $60, $1F, $68, $1C
                db      $64, $10, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $FF, $88, $AA
                db      $84, $EE, $8C, $CC, $B0, $07, $02, $FF
; --- SoundBank_03 (Bank ID $03, $355A..$3997, 1086 bytes) ---
SoundBank_03:
                dw      $3562, $3958, $395C, $3962  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $7D, $35, $8B, $35, $99, $35, $A7, $35, $A7, $35, $A7, $35, $A9, $35, $B7
                db      $35, $C5, $35, $D3, $35, $E1, $35, $EF, $35, $FD, $35, $80, $80, $0B, $00, $00
                db      $01, $00, $0B, $36, $00, $20, $00, $01, $0F, $80, $81, $0B, $00, $00, $01, $00
                db      $7C, $36, $00, $20, $00, $01, $0F, $80, $82, $0B, $00, $00, $01, $00, $ED, $36
                db      $00, $20, $00, $01, $0F, $00, $00, $80, $40, $0B, $00, $00, $01, $00, $5E, $37
                db      $00, $20, $00, $00, $0F, $80, $41, $0B, $00, $00, $01, $00, $A9, $37, $00, $20
                db      $00, $00, $0F, $80, $42, $0B, $00, $00, $01, $00, $BC, $37, $00, $20, $00, $00
                db      $0F, $80, $43, $0B, $00, $00, $01, $00, $FD, $37, $00, $20, $00, $00, $0F, $80
                db      $44, $0B, $00, $00, $01, $00, $28, $38, $00, $20, $00, $00, $0F, $80, $45, $0B
                db      $00, $00, $01, $00, $3F, $38, $00, $20, $00, $00, $0F, $80, $10, $0B, $00, $00
                db      $01, $00, $56, $38, $00, $20, $00, $00, $0F, $93, $01, $88, $AA, $38, $2E, $03
                db      $33, $03, $88, $AA, $38, $2E, $06, $8C, $00, $03, $0D, $36, $88, $AA, $38, $2E
                db      $03, $33, $03, $29, $03, $29, $03, $30, $03, $2A, $03, $2A, $03, $31, $03, $2B
                db      $03, $2B, $03, $32, $03, $2C, $03, $2C, $03, $33, $03, $2D, $03, $2D, $03, $34
                db      $06, $88, $C7, $38, $33, $03, $38, $03, $88, $C7, $38, $33, $06, $8C, $00, $03
                db      $43, $36, $88, $C7, $38, $33, $03, $38, $03, $2E, $03, $2E, $03, $35, $03, $2D
                db      $03, $2D, $03, $34, $03, $2C, $03, $2C, $03, $33, $03, $2B, $03, $2B, $03, $32
                db      $03, $2A, $03, $2A, $03, $31, $06, $8A, $0B, $36, $93, $01, $88, $E4, $38, $2A
                db      $03, $2A, $03, $88, $E4, $38, $2A, $06, $8C, $00, $03, $7E, $36, $88, $E4, $38
                db      $2A, $03, $2A, $03, $11, $03, $1D, $03, $2C, $03, $12, $03, $1E, $03, $2D, $03
                db      $13, $03, $1F, $03, $2E, $03, $14, $03, $20, $03, $2F, $03, $15, $03, $21, $03
                db      $30, $06, $88, $01, $39, $2F, $03, $2F, $03, $88, $01, $39, $2F, $06, $8C, $00
                db      $03, $B4, $36, $88, $01, $39, $2F, $03, $2F, $03, $16, $03, $22, $03, $31, $03
                db      $15, $03, $21, $03, $30, $03, $14, $03, $20, $03, $2F, $03, $13, $03, $1F, $03
                db      $2E, $03, $12, $03, $1E, $03, $2D, $06, $8A, $7C, $36, $93, $01, $88, $1E, $39
                db      $27, $03, $27, $03, $88, $1E, $39, $27, $06, $8C, $00, $03, $EF, $36, $88, $1E
                db      $39, $27, $03, $27, $03, $11, $03, $1D, $03, $29, $03, $12, $03, $1E, $03, $2A
                db      $03, $13, $03, $1F, $03, $2B, $03, $14, $03, $20, $03, $2C, $03, $15, $03, $21
                db      $03, $2D, $06, $88, $3B, $39, $2C, $03, $2C, $03, $88, $3B, $39, $2C, $06, $8C
                db      $00, $03, $25, $37, $88, $3B, $39, $2C, $03, $2C, $03, $16, $03, $22, $03, $2E
                db      $03, $15, $03, $21, $03, $2D, $03, $14, $03, $20, $03, $2C, $03, $13, $03, $1F
                db      $03, $2B, $03, $12, $03, $1E, $03, $2A, $06, $8A, $ED, $36, $82, $23, $23, $01
                db      $0C, $00, $0C, $01, $03, $01, $03, $00, $12, $01, $0C, $00, $09, $01, $03, $01
                db      $0C, $01, $03, $01, $03, $00, $06, $8C, $00, $03, $61, $37, $01, $0C, $00, $0C
                db      $01, $03, $01, $03, $00, $12, $01, $03, $01, $03, $00, $03, $01, $03, $01, $03
                db      $00, $03, $01, $03, $01, $03, $00, $03, $01, $03, $01, $03, $00, $03, $01, $03
                db      $01, $03, $00, $06, $8A, $61, $37, $82, $20, $0A, $00, $30, $8C, $00, $07, $AC
                db      $37, $00, $24, $00, $06, $01, $06, $8A, $AC, $37, $82, $1A, $1A, $00, $0C, $01
                db      $0C, $00, $0C, $01, $03, $00, $03, $01, $03, $01, $03, $00, $0C, $01, $0C, $00
                db      $0C, $00, $06, $01, $06, $8C, $00, $03, $BF, $37, $00, $0C, $01, $0C, $00, $0C
                db      $01, $03, $00, $03, $01, $03, $01, $03, $00, $06, $01, $06, $00, $06, $01, $06
                db      $00, $06, $01, $06, $00, $06, $01, $06, $8A, $BF, $37, $82, $30, $37, $01, $03
                db      $82, $14, $1B, $01, $03, $01, $03, $8C, $00, $05, $FD, $37, $01, $03, $8C, $01
                db      $07, $FD, $37, $01, $06, $01, $06, $01, $06, $01, $06, $01, $06, $01, $06, $01
                db      $06, $01, $06, $8A, $FD, $37, $82, $15, $15, $00, $30, $8C, $00, $07, $2B, $38
                db      $00, $0F, $01, $09, $00, $09, $01, $03, $00, $0C, $8A, $2B, $38, $82, $0A, $20
                db      $00, $30, $8C, $00, $07, $42, $38, $00, $06, $01, $06, $00, $0C, $01, $0C, $00
                db      $0C, $8A, $42, $38, $82, $10, $10, $05, $09, $05, $06, $05, $06, $05, $03, $05
                db      $09, $05, $09, $05, $06, $8C, $00, $07, $59, $38, $05, $03, $05, $06, $06, $03
                db      $06, $06, $07, $03, $07, $06, $08, $03, $08, $06, $09, $06, $09, $06, $0A, $09
                db      $0A, $06, $0A, $06, $0A, $03, $0A, $09, $0A, $09, $0A, $06, $8C, $00, $07, $80
                db      $38, $0A, $03, $0A, $06, $09, $03, $09, $06, $08, $03, $08, $06, $07, $03, $07
                db      $06, $06, $06, $06, $06, $8A, $59, $38, $29, $03, $29, $03, $30, $03, $29, $03
                db      $29, $03, $30, $03, $29, $03, $29, $03, $30, $03, $29, $03, $29, $03, $30, $03
                db      $27, $03, $27, $03, $89, $2E, $03, $2E, $03, $35, $03, $2E, $03, $2E, $03, $35
                db      $03, $2E, $03, $2E, $03, $35, $03, $2E, $03, $2E, $03, $35, $03, $2C, $03, $2C
                db      $03, $89, $11, $03, $1D, $03, $2C, $03, $11, $03, $1D, $03, $2C, $03, $11, $03
                db      $1D, $03, $2C, $03, $11, $03, $1D, $03, $2C, $03, $0F, $03, $1B, $03, $89, $16
                db      $03, $22, $03, $31, $03, $16, $03, $22, $03, $31, $03, $16, $03, $22, $03, $31
                db      $03, $16, $03, $22, $03, $31, $03, $14, $03, $20, $03, $89, $11, $03, $1D, $03
                db      $29, $03, $11, $03, $1D, $03, $29, $03, $11, $03, $1D, $03, $29, $03, $11, $03
                db      $1D, $03, $29, $03, $0F, $03, $1B, $03, $89, $16, $03, $22, $03, $2E, $03, $16
                db      $03, $22, $03, $2E, $03, $16, $03, $22, $03, $2E, $03, $16, $03, $22, $03, $2E
                db      $03, $14, $03, $20, $03, $89, $5A, $39, $FF, $01, $5E, $39, $FE, $DC, $BA, $00
                db      $64, $39, $B0, $1B, $30, $6E, $38, $5A, $34, $20, $3C, $03, $40, $1C, $48, $30
                db      $44, $0E, $4C, $04, $50, $9E, $58, $9D, $54, $1E, $5C, $9E, $60, $1C, $68, $01
                db      $64, $1B, $6C, $1C, $70, $05, $78, $01, $74, $01, $7C, $05, $80, $35, $88, $F6
                db      $84, $25, $8C, $35, $02, $FF
; --- SoundBank_04 (Bank ID $04, $3998..$431B, 2436 bytes) ---
SoundBank_04:
                dw      $39A0, $3CF0, $3CF4, $3D1A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0B, $B7, $39, $C5, $39, $D3, $39, $E1, $39, $E1, $39, $E1, $39, $E3, $39, $F1
                db      $39, $FF, $39, $0D, $3A, $1B, $3A, $80, $80, $10, $00, $00, $01, $00, $29, $3A
                db      $00, $20, $02, $00, $0F, $80, $81, $10, $00, $00, $01, $00, $E1, $3A, $07, $20
                db      $02, $00, $0F, $80, $82, $10, $00, $00, $01, $00, $71, $3B, $00, $20, $00, $00
                db      $0F, $00, $00, $80, $40, $10, $00, $00, $01, $00, $17, $3C, $00, $20, $00, $00
                db      $0F, $80, $42, $10, $00, $00, $01, $00, $34, $3C, $00, $20, $00, $00, $0F, $80
                db      $43, $10, $00, $00, $01, $00, $57, $3C, $00, $20, $00, $00, $0F, $80, $45, $10
                db      $00, $00, $01, $00, $A0, $3C, $00, $20, $00, $00, $0F, $80, $10, $10, $00, $00
                db      $01, $00, $B0, $3C, $00, $20, $00, $00, $0F, $00, $40, $00, $20, $93, $03, $27
                db      $02, $93, $04, $27, $02, $93, $05, $27, $02, $93, $06, $27, $02, $93, $07, $25
                db      $02, $93, $08, $25, $02, $93, $09, $25, $01, $93, $0A, $25, $01, $93, $0B, $25
                db      $01, $93, $0C, $25, $01, $93, $0D, $24, $01, $93, $0E, $24, $01, $93, $0F, $24
                db      $01, $93, $10, $24, $01, $93, $11, $24, $01, $93, $12, $24, $01, $93, $13, $24
                db      $01, $93, $14, $24, $01, $93, $15, $22, $01, $93, $16, $22, $01, $93, $17, $24
                db      $01, $93, $18, $24, $01, $93, $19, $25, $01, $93, $1A, $25, $01, $93, $1B, $27
                db      $01, $93, $1C, $27, $01, $93, $1D, $29, $01, $00, $01, $29, $01, $00, $01, $29
                db      $04, $1D, $02, $27, $04, $1D, $02, $25, $04, $1D, $04, $24, $02, $25, $02, $27
                db      $02, $29, $02, $8C, $00, $02, $97, $3A, $27, $01, $00, $01, $27, $01, $00, $01
                db      $27, $04, $1B, $02, $25, $04, $1B, $02, $24, $04, $1B, $04, $22, $02, $24, $02
                db      $25, $02, $27, $02, $8C, $00, $02, $B8, $3A, $8C, $01, $02, $97, $3A, $8A, $29
                db      $3A, $00, $40, $00, $20, $93, $03, $27, $02, $93, $04, $27, $02, $93, $05, $27
                db      $02, $93, $06, $27, $02, $93, $07, $25, $02, $93, $08, $25, $02, $93, $09, $25
                db      $02, $93, $0A, $25, $02, $93, $0B, $24, $02, $93, $0C, $24, $02, $93, $0D, $24
                db      $02, $93, $0E, $24, $02, $93, $0F, $22, $02, $93, $10, $24, $02, $93, $11, $25
                db      $02, $93, $12, $27, $02, $93, $13, $29, $01, $00, $01, $29, $01, $00, $01, $29
                db      $04, $1D, $02, $27, $04, $1D, $02, $25, $04, $1D, $04, $24, $02, $25, $02, $27
                db      $02, $29, $02, $8C, $00, $02, $27, $3B, $27, $01, $00, $01, $27, $01, $00, $01
                db      $27, $04, $1B, $02, $25, $04, $1B, $02, $24, $04, $1B, $04, $22, $02, $24, $02
                db      $25, $02, $27, $02, $8C, $00, $02, $48, $3B, $8C, $01, $02, $27, $3B, $8A, $E1
                db      $3A, $95, $93, $01, $11, $11, $1D, $1D, $02, $11, $11, $1D, $1D, $02, $93, $02
                db      $1D, $1D, $29, $29, $04, $93, $01, $11, $11, $1D, $1D, $02, $93, $02, $1B, $1B
                db      $27, $27, $04, $93, $01, $11, $11, $1D, $1D, $02, $93, $02, $19, $19, $25, $25
                db      $04, $93, $01, $11, $11, $1D, $1D, $04, $93, $02, $18, $18, $24, $24, $02, $19
                db      $19, $25, $25, $02, $1B, $1B, $27, $27, $02, $1D, $1D, $29, $29, $02, $8C, $00
                db      $02, $72, $3B, $93, $01, $0F, $0F, $1B, $1B, $02, $0F, $0F, $1B, $1B, $02, $93
                db      $02, $1B, $1B, $27, $27, $04, $93, $01, $0F, $0F, $1B, $1B, $02, $93, $02, $19
                db      $19, $25, $25, $04, $93, $01, $0F, $0F, $1B, $1B, $02, $93, $02, $18, $18, $24
                db      $24, $04, $93, $01, $0F, $0F, $1B, $1B, $04, $93, $02, $16, $16, $22, $22, $02
                db      $18, $18, $24, $24, $02, $19, $19, $25, $25, $02, $1B, $1B, $27, $27, $02, $8C
                db      $00, $02, $C3, $3B, $8A, $71, $3B, $82, $1E, $1E, $01, $06, $01, $08, $01, $02
                db      $01, $10, $8C, $00, $03, $1A, $3C, $01, $08, $01, $08, $01, $08, $01, $06, $01
                db      $02, $8A, $1A, $3C, $82, $20, $20, $00, $08, $01, $08, $00, $08, $01, $08, $8C
                db      $00, $03, $37, $3C, $00, $04, $01, $06, $01, $06, $01, $04, $01, $04, $01, $02
                db      $01, $02, $00, $04, $8A, $37, $3C, $82, $10, $10, $01, $01, $01, $01, $01, $01
                db      $01, $01, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02
                db      $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $01, $02, $8C, $00
                db      $03, $5A, $3C, $01, $02, $01, $02, $00, $02, $01, $02, $01, $02, $00, $02, $01
                db      $02, $01, $02, $00, $02, $01, $02, $00, $02, $01, $02, $00, $08, $8A, $5A, $3C
                db      $82, $30, $30, $00, $20, $00, $20, $00, $20, $00, $1C, $01, $04, $8A, $A3, $3C
                db      $82, $15, $15, $05, $02, $05, $02, $11, $04, $05, $02, $0F, $04, $05, $02, $0D
                db      $04, $05, $04, $0C, $02, $0D, $02, $0F, $02, $11, $02, $8C, $00, $02, $B3, $3C
                db      $03, $02, $03, $02, $0F, $04, $03, $02, $0D, $04, $03, $02, $0C, $04, $03, $04
                db      $0A, $02, $0C, $02, $0D, $02, $0F, $02, $8C, $00, $02, $D0, $3C, $8A, $B3, $3C
                db      $F2, $3C, $FF, $01, $F8, $3C, $FC, $3C, $FE, $DC, $BA, $00, $00, $01, $01, $01
                db      $02, $02, $02, $03, $03, $03, $04, $04, $05, $05, $06, $06, $05, $05, $04, $04
                db      $03, $03, $03, $02, $02, $02, $01, $01, $01, $FD, $54, $3D, $87, $3D, $BA, $3D
                db      $ED, $3D, $20, $3E, $53, $3E, $86, $3E, $B9, $3E, $EC, $3E, $1F, $3F, $52, $3F
                db      $85, $3F, $B8, $3F, $EB, $3F, $1E, $40, $51, $40, $84, $40, $B7, $40, $EA, $40
                db      $1D, $41, $50, $41, $83, $41, $B6, $41, $E9, $41, $1C, $42, $4F, $42, $82, $42
                db      $B5, $42, $E8, $42, $B0, $04, $30, $12, $38, $31, $34, $52, $3C, $31, $40, $08
                db      $48, $0C, $44, $08, $4C, $0C, $50, $DF, $58, $DF, $54, $DF, $5C, $DF, $60, $0C
                db      $68, $06, $64, $0C, $6C, $06, $70, $0E, $78, $06, $74, $0E, $7C, $06, $80, $00
                db      $88, $10, $84, $00, $8C, $10, $02, $B0, $04, $30, $12, $38, $31, $34, $52, $3C
                db      $31, $40, $08, $48, $0C, $44, $08, $4C, $0C, $50, $DF, $58, $DF, $54, $DF, $5C
                db      $DF, $60, $0C, $68, $06, $64, $0C, $6C, $06, $70, $0E, $78, $06, $74, $0E, $7C
                db      $06, $80, $00, $88, $10, $84, $00, $8C, $10, $02, $B0, $3B, $30, $3C, $38, $39
                db      $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $24, $50, $DF, $58, $1F
                db      $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04
                db      $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30
                db      $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $23, $50
                db      $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70
                db      $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02
                db      $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13
                db      $4C, $22, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04
                db      $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17
                db      $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48
                db      $24, $44, $13, $4C, $21, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68
                db      $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88
                db      $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31
                db      $40, $2D, $48, $24, $44, $13, $4C, $20, $50, $DF, $58, $1F, $54, $1F, $5C, $1F
                db      $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00
                db      $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34
                db      $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $1F, $50, $DF, $58, $1F, $54
                db      $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74
                db      $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C
                db      $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $1E, $50, $DF
                db      $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04
                db      $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0
                db      $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C
                db      $1D, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C
                db      $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C
                db      $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24
                db      $44, $13, $4C, $1C, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05
                db      $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07
                db      $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40
                db      $2D, $48, $24, $44, $13, $4C, $1B, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60
                db      $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80
                db      $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30
                db      $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $1A, $50, $DF, $58, $1F, $54, $1F
                db      $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04
                db      $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38
                db      $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $19, $50, $DF, $58
                db      $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78
                db      $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B
                db      $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $18
                db      $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00
                db      $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00
                db      $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44
                db      $13, $4C, $17, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64
                db      $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84
                db      $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D
                db      $48, $24, $44, $13, $4C, $16, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04
                db      $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7
                db      $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C
                db      $31, $40, $2D, $48, $24, $44, $13, $4C, $15, $50, $DF, $58, $1F, $54, $1F, $5C
                db      $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C
                db      $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39
                db      $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $14, $50, $DF, $58, $1F
                db      $54, $1F, $5C, $DF, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04
                db      $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $0F, $02, $B0, $3B, $30
                db      $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $13, $50
                db      $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70
                db      $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02
                db      $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13
                db      $4C, $12, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04
                db      $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17
                db      $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48
                db      $24, $44, $13, $4C, $11, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68
                db      $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88
                db      $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31
                db      $40, $2D, $48, $24, $44, $13, $4C, $10, $50, $DF, $58, $1F, $54, $1F, $5C, $1F
                db      $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00
                db      $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34
                db      $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $0F, $50, $DF, $58, $1F, $54
                db      $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74
                db      $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C
                db      $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $0E, $50, $DF
                db      $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C, $00, $70, $04
                db      $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C, $00, $02, $B0
                db      $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24, $44, $13, $4C
                db      $0D, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05, $64, $04, $6C
                db      $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07, $84, $17, $8C
                db      $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40, $2D, $48, $24
                db      $44, $13, $4C, $0C, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60, $04, $68, $05
                db      $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80, $F7, $88, $07
                db      $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30, $3C, $31, $40
                db      $2D, $48, $24, $44, $13, $4C, $0B, $50, $DF, $58, $1F, $54, $1F, $5C, $1F, $60
                db      $04, $68, $05, $64, $04, $6C, $00, $70, $04, $78, $04, $74, $04, $7C, $00, $80
                db      $F7, $88, $07, $84, $17, $8C, $00, $02, $B0, $3B, $30, $3C, $38, $39, $34, $30
                db      $3C, $31, $40, $2D, $48, $24, $44, $13, $4C, $0A, $50, $DF, $58, $1F, $54, $1F
                db      $5C, $DF, $60, $04, $68, $05, $64, $04, $6C, $06, $70, $04, $78, $04, $74, $04
                db      $7C, $05, $80, $F7, $88, $07, $84, $17, $8C, $0F, $02, $FF
; --- SoundBank_05 (Bank ID $05, $431C..$4384, 105 bytes) ---
SoundBank_05:
                dw      $4324, $433C, $433C, $433C  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $01, $29, $43, $36, $43, $80, $82, $0A, $00, $00, $01, $00, $36, $43, $02, $20
                db      $00, $00, $96, $93, $01, $38, $04, $84, $51, $43, $41, $49, $4D, $20, $41, $49
                db      $4D, $20, $41, $49, $4D, $20, $41, $49, $4D, $20, $41, $49, $4D, $30, $07, $38
                db      $02, $34, $02, $3C, $02, $40, $04, $48, $04, $44, $04, $4C, $04, $50, $13, $58
                db      $13, $54, $13, $5C, $13, $60, $1F, $68, $1C, $64, $10, $6C, $1F, $70, $1F, $78
                db      $1F, $74, $1F, $7C, $1F, $80, $CF, $88, $AA, $84, $CE, $8C, $CC, $B0, $07, $02
                db      $FF
; --- SoundBank_10 (Bank ID $10, $4385..$4648, 708 bytes) ---
SoundBank_10:
                dw      $438D, $457F, $4583, $45A9  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $A8, $43, $B6, $43, $C4, $43, $D2, $43, $D2, $43, $D2, $43, $D4, $43, $E2
                db      $43, $E4, $43, $F2, $43, $00, $44, $0E, $44, $1C, $44, $80, $80, $10, $00, $00
                db      $01, $00, $1E, $44, $00, $20, $02, $00, $0F, $80, $81, $10, $00, $00, $01, $00
                db      $7F, $44, $0C, $20, $02, $00, $0F, $80, $82, $10, $00, $00, $01, $00, $9F, $44
                db      $00, $20, $00, $00, $0F, $00, $00, $80, $40, $10, $00, $00, $01, $00, $EE, $44
                db      $00, $20, $00, $00, $0F, $00, $00, $80, $42, $10, $00, $00, $01, $00, $19, $45
                db      $00, $20, $00, $00, $0F, $80, $43, $10, $00, $00, $01, $00, $32, $45, $00, $20
                db      $00, $00, $0F, $80, $44, $10, $00, $00, $01, $00, $4C, $45, $00, $20, $00, $00
                db      $0F, $80, $45, $10, $00, $00, $01, $00, $5A, $45, $00, $20, $00, $00, $0F, $00
                db      $00, $93, $01, $88, $68, $45, $22, $0F, $24, $03, $22, $03, $20, $1B, $88, $68
                db      $45, $2E, $0F, $30, $03, $2E, $03, $2C, $1B, $33, $1E, $31, $06, $33, $03, $35
                db      $09, $34, $12, $3C, $03, $3A, $1B, $38, $1E, $2A, $06, $2E, $03, $35, $09, $33
                db      $12, $31, $06, $30, $12, $00, $06, $2E, $12, $3A, $12, $2E, $0C, $2D, $12, $39
                db      $18, $38, $03, $36, $03, $38, $12, $36, $06, $35, $0C, $2C, $0C, $33, $18, $32
                db      $12, $2E, $06, $31, $12, $30, $12, $2E, $0C, $2D, $18, $36, $18, $38, $30, $00
                db      $30, $84, $93, $03, $0D, $30, $10, $30, $0F, $30, $14, $30, $8C, $00, $03, $81
                db      $44, $12, $30, $12, $30, $11, $30, $0A, $30, $0F, $30, $12, $30, $0D, $54, $00
                db      $0C, $84, $95, $93, $02, $0D, $11, $14, $18, $30, $0D, $10, $13, $16, $30, $0D
                db      $0F, $12, $16, $30, $0C, $0F, $12, $16, $18, $0C, $0F, $12, $14, $18, $8C, $00
                db      $03, $A2, $44, $12, $16, $19, $1D, $30, $12, $15, $19, $1D, $30, $11, $14, $18
                db      $1B, $30, $11, $14, $16, $1B, $18, $11, $14, $16, $1A, $18, $0F, $12, $16, $19
                db      $30, $0F, $12, $15, $19, $30, $0D, $11, $14, $18, $54, $00, $00, $00, $00, $0C
                db      $84, $82, $1E, $1E, $01, $02, $82, $07, $07, $01, $02, $82, $03, $03, $01, $08
                db      $00, $1E, $82, $1E, $1E, $01, $02, $82, $07, $07, $01, $02, $82, $03, $03, $01
                db      $02, $8C, $00, $11, $EE, $44, $82, $1E, $1E, $01, $02, $84, $82, $11, $11, $00
                db      $18, $01, $02, $82, $07, $07, $01, $02, $82, $03, $03, $01, $08, $00, $0C, $8C
                db      $00, $12, $19, $45, $84, $82, $15, $15, $01, $02, $82, $07, $07, $01, $02, $82
                db      $03, $03, $01, $08, $8C, $00, $04, $32, $45, $8C, $01, $12, $32, $45, $84, $82
                db      $2D, $0A, $00, $C0, $00, $90, $00, $24, $00, $03, $01, $09, $84, $82, $0A, $2D
                db      $00, $C0, $00, $90, $00, $18, $00, $06, $01, $09, $84, $27, $1E, $25, $06, $27
                db      $03, $29, $09, $24, $12, $22, $03, $22, $1B, $25, $1E, $24, $06, $25, $03, $27
                db      $09, $89, $81, $45, $FF, $01, $87, $45, $8B, $45, $FE, $DC, $BA, $00, $00, $01
                db      $01, $01, $02, $02, $02, $03, $03, $03, $04, $04, $05, $05, $06, $06, $05, $05
                db      $04, $04, $03, $03, $03, $02, $02, $02, $01, $01, $01, $FD, $AF, $45, $E2, $45
                db      $15, $46, $B0, $07, $30, $71, $38, $74, $34, $7E, $3C, $11, $40, $05, $48, $05
                db      $44, $0F, $4C, $05, $50, $18, $58, $18, $54, $58, $5C, $18, $60, $14, $68, $14
                db      $64, $10, $6C, $14, $70, $07, $78, $0B, $74, $15, $7C, $07, $80, $27, $88, $27
                db      $84, $F6, $8C, $27, $02, $B0, $07, $30, $74, $38, $74, $34, $74, $3C, $74, $40
                db      $04, $48, $04, $44, $04, $4C, $04, $50, $17, $58, $17, $54, $17, $5C, $17, $60
                db      $10, $68, $10, $64, $10, $6C, $10, $70, $05, $78, $05, $74, $05, $7C, $05, $80
                db      $21, $88, $21, $84, $21, $8C, $21, $02, $B0, $33, $30, $00, $38, $10, $34, $70
                db      $3C, $00, $40, $2E, $48, $17, $44, $20, $4C, $03, $50, $1F, $58, $5F, $54, $1F
                db      $5C, $1A, $60, $0D, $68, $0A, $64, $00, $6C, $00, $70, $18, $78, $0F, $74, $00
                db      $7C, $00, $80, $B8, $88, $48, $84, $08, $8C, $18, $02, $FF
; --- SoundBank_11 (Bank ID $11, $4649..$4F89, 2369 bytes) ---
SoundBank_11:
                dw      $4651, $4D80, $4D84, $4E80  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $6C, $46, $7A, $46, $88, $46, $96, $46, $A4, $46, $B2, $46, $C0, $46, $CE
                db      $46, $DC, $46, $EA, $46, $F8, $46, $06, $47, $14, $47, $80, $80, $06, $00, $00
                db      $01, $00, $22, $47, $00, $20, $01, $00, $0F, $80, $81, $06, $00, $00, $01, $00
                db      $73, $49, $00, $20, $00, $00, $0F, $80, $82, $06, $00, $00, $01, $00, $F4, $49
                db      $00, $20, $00, $00, $0F, $00, $20, $06, $00, $00, $01, $00, $75, $4A, $00, $20
                db      $00, $00, $0F, $00, $21, $06, $00, $00, $01, $00, $75, $4A, $00, $20, $00, $00
                db      $0F, $00, $22, $06, $00, $00, $01, $00, $75, $4A, $00, $20, $00, $00, $0F, $80
                db      $40, $06, $00, $00, $01, $00, $75, $4A, $00, $20, $00, $00, $0F, $00, $41, $06
                db      $00, $00, $01, $00, $03, $4B, $00, $20, $00, $00, $0F, $80, $42, $06, $00, $00
                db      $01, $00, $03, $4B, $00, $20, $00, $00, $0F, $80, $43, $06, $00, $00, $01, $00
                db      $5A, $4B, $00, $20, $00, $00, $0F, $00, $44, $06, $00, $00, $01, $00, $B6, $4B
                db      $00, $20, $00, $00, $0F, $00, $45, $06, $00, $00, $01, $00, $B6, $4B, $00, $20
                db      $00, $00, $0F, $80, $10, $06, $00, $00, $01, $00, $B6, $4B, $00, $20, $00, $00
                db      $0F, $93, $01, $87, $02, $88, $7B, $4C, $2B, $04, $00, $04, $29, $04, $27, $04
                db      $00, $04, $29, $34, $00, $14, $24, $18, $29, $10, $30, $24, $00, $0C, $2E, $08
                db      $30, $04, $33, $08, $35, $04, $00, $08, $2E, $40, $00, $0C, $30, $08, $33, $04
                db      $30, $08, $2E, $04, $30, $08, $2E, $04, $2C, $08, $2E, $04, $2C, $08, $2B, $04
                db      $2C, $08, $2B, $04, $29, $08, $2B, $04, $29, $08, $27, $04, $29, $08, $27, $04
                db      $24, $08, $27, $04, $29, $08, $2B, $04, $29, $08, $27, $04, $29, $24, $00, $0C
                db      $87, $01, $24, $04, $27, $04, $29, $04, $2C, $03, $00, $09, $27, $04, $29, $04
                db      $2C, $04, $2E, $03, $00, $09, $29, $04, $2C, $04, $2E, $04, $30, $03, $00, $09
                db      $2C, $04, $2E, $04, $30, $04, $33, $03, $00, $09, $2E, $04, $30, $04, $33, $04
                db      $35, $03, $00, $09, $30, $04, $33, $04, $35, $04, $38, $04, $35, $04, $33, $04
                db      $3A, $24, $00, $08, $35, $04, $38, $08, $00, $04, $3A, $08, $00, $04, $3C, $08
                db      $00, $04, $3A, $08, $00, $04, $38, $08, $00, $04, $37, $08, $00, $04, $38, $08
                db      $00, $04, $3A, $08, $38, $04, $37, $08, $35, $04, $33, $08, $35, $34, $00, $18
                db      $88, $69, $4C, $3C, $08, $3A, $03, $00, $0D, $88, $69, $4C, $3A, $08, $38, $03
                db      $00, $0D, $88, $69, $4C, $35, $04, $33, $04, $30, $04, $33, $04, $30, $04, $2E
                db      $04, $3C, $08, $3A, $08, $38, $08, $3B, $08, $3A, $08, $38, $08, $35, $24, $00
                db      $0C, $8B, $18, $88, $7B, $4C, $2B, $03, $2C, $03, $2B, $03, $29, $03, $27, $08
                db      $29, $1C, $24, $04, $27, $04, $29, $04, $2B, $04, $29, $04, $27, $04, $29, $04
                db      $27, $04, $24, $04, $27, $04, $24, $04, $22, $04, $24, $18, $20, $08, $00, $04
                db      $22, $08, $00, $04, $1F, $08, $00, $04, $1F, $08, $00, $04, $20, $08, $00, $04
                db      $22, $08, $00, $04, $24, $08, $1D, $03, $00, $09, $1D, $03, $00, $09, $1F, $04
                db      $1B, $08, $1D, $30, $18, $04, $1B, $08, $1D, $03, $00, $09, $1B, $04, $1D, $08
                db      $20, $03, $00, $09, $1D, $04, $20, $08, $22, $03, $00, $09, $20, $04, $22, $08
                db      $00, $04, $29, $08, $00, $04, $27, $14, $24, $04, $27, $08, $2B, $04, $00, $08
                db      $29, $28, $00, $0C, $2C, $14, $29, $04, $00, $0C, $2F, $14, $2E, $04, $00, $0C
                db      $2C, $0C, $29, $08, $27, $04, $27, $08, $2C, $04, $29, $08, $27, $10, $24, $08
                db      $22, $04, $24, $0C, $22, $08, $27, $10, $00, $08, $22, $04, $24, $0C, $22, $08
                db      $27, $0C, $24, $04, $22, $08, $00, $04, $29, $08, $00, $04, $24, $08, $00, $04
                db      $22, $08, $00, $04, $24, $08, $27, $04, $24, $08, $22, $04, $20, $08, $1D, $04
                db      $00, $08, $1D, $04, $1B, $08, $1D, $1C, $00, $14, $18, $04, $1B, $14, $1D, $04
                db      $00, $14, $18, $04, $1B, $06, $00, $06, $1B, $06, $00, $06, $1D, $06, $00, $0E
                db      $1D, $04, $20, $14, $22, $04, $00, $14, $18, $04, $20, $06, $00, $06, $20, $06
                db      $00, $06, $22, $06, $00, $06, $20, $08, $22, $04, $20, $04, $22, $04, $24, $04
                db      $22, $04, $24, $04, $27, $04, $24, $04, $27, $04, $29, $04, $27, $04, $29, $04
                db      $2C, $04, $29, $04, $2C, $04, $2E, $04, $2C, $04, $2E, $04, $30, $04, $2E, $04
                db      $30, $04, $31, $04, $2F, $04, $2E, $04, $2C, $04, $35, $08, $00, $0C, $35, $04
                db      $00, $0C, $86, $02, $8D, $35, $3C, $0C, $8E, $86, $01, $00, $30, $8B, $E8, $8A
                db      $22, $47, $93, $04, $00, $5C, $88, $0E, $4D, $8C, $00, $03, $77, $49, $24, $4C
                db      $93, $05, $22, $08, $24, $04, $00, $0C, $93, $04, $22, $60, $93, $05, $22, $08
                db      $00, $0C, $22, $04, $00, $0C, $22, $08, $00, $04, $00, $08, $22, $04, $00, $0C
                db      $22, $08, $00, $04, $22, $08, $00, $04, $93, $04, $24, $54, $00, $0C, $00, $5C
                db      $88, $0E, $4D, $8C, $00, $03, $B1, $49, $24, $4C, $00, $08, $93, $05, $22, $04
                db      $24, $08, $93, $04, $22, $64, $93, $05, $22, $08, $00, $0C, $22, $04, $00, $0C
                db      $22, $08, $00, $04, $00, $08, $22, $04, $00, $0C, $22, $08, $00, $04, $22, $08
                db      $00, $04, $24, $08, $00, $0C, $24, $04, $00, $0C, $24, $0C, $93, $04, $00, $30
                db      $8A, $73, $49, $93, $04, $00, $5C, $88, $47, $4D, $8C, $00, $03, $F8, $49, $1D
                db      $4C, $93, $05, $1D, $08, $1D, $04, $00, $0C, $93, $04, $1B, $60, $93, $05, $1B
                db      $08, $00, $0C, $1B, $04, $00, $0C, $1B, $08, $00, $04, $00, $08, $1B, $04, $00
                db      $0C, $1B, $08, $00, $04, $1B, $08, $00, $04, $93, $04, $1D, $54, $00, $0C, $00
                db      $5C, $88, $47, $4D, $8C, $00, $03, $32, $4A, $1D, $4C, $00, $08, $93, $05, $1D
                db      $04, $1D, $08, $93, $04, $1B, $64, $93, $05, $1B, $08, $00, $0C, $1B, $04, $00
                db      $0C, $1B, $08, $00, $04, $00, $08, $1B, $04, $00, $0C, $1B, $08, $00, $04, $1B
                db      $08, $00, $04, $1D, $08, $00, $0C, $1D, $04, $00, $0C, $1D, $0C, $93, $04, $00
                db      $30, $8A, $F4, $49, $82, $32, $32, $00, $30, $00, $24, $01, $0C, $01, $0C, $00
                db      $0C, $01, $08, $01, $04, $00, $0C, $01, $08, $01, $04, $00, $08, $01, $04, $00
                db      $08, $01, $10, $8C, $00, $0C, $7E, $4A, $01, $0C, $00, $0C, $01, $08, $01, $04
                db      $00, $0C, $01, $08, $01, $04, $00, $08, $01, $04, $01, $08, $01, $04, $00, $0C
                db      $8C, $00, $02, $99, $4A, $01, $0C, $00, $0C, $01, $08, $01, $04, $00, $0C, $01
                db      $08, $01, $04, $00, $08, $01, $04, $00, $08, $01, $10, $8C, $00, $02, $B6, $4A
                db      $00, $30, $00, $24, $01, $0C, $01, $0C, $00, $0C, $01, $08, $01, $04, $00, $0C
                db      $01, $08, $01, $04, $00, $08, $01, $04, $00, $08, $01, $10, $8C, $00, $0F, $D7
                db      $4A, $01, $0C, $01, $08, $01, $04, $00, $08, $01, $04, $01, $0C, $00, $30, $8A
                db      $78, $4A, $88, $AF, $4C, $82, $25, $25, $00, $0C, $01, $0C, $00, $0C, $01, $0C
                db      $8C, $00, $18, $09, $4B, $00, $0C, $01, $0C, $00, $0C, $01, $0C, $00, $0C, $01
                db      $0C, $01, $08, $01, $04, $00, $0C, $8C, $00, $02, $16, $4B, $00, $0C, $01, $0C
                db      $00, $0C, $01, $0C, $8C, $00, $04, $2D, $4B, $88, $AF, $4C, $82, $25, $25, $00
                db      $0C, $01, $0C, $00, $0C, $01, $0C, $8C, $00, $1E, $40, $4B, $00, $14, $01, $04
                db      $00, $0C, $01, $0C, $00, $30, $8A, $03, $4B, $82, $29, $29, $00, $30, $00, $2C
                db      $01, $04, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $8C, $00, $18, $63, $4B, $01
                db      $0C, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $01, $08, $01, $04, $00
                db      $0C, $8C, $00, $02, $70, $4B, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $8C, $00
                db      $04, $87, $4B, $00, $30, $00, $2C, $01, $04, $01, $0C, $01, $0C, $01, $0C, $01
                db      $0C, $8C, $00, $1E, $9A, $4B, $01, $0C, $00, $08, $01, $04, $00, $0C, $01, $0C
                db      $00, $30, $8A, $5A, $4B, $82, $14, $14, $00, $5C, $11, $0C, $82, $0C, $0C, $1D
                db      $04, $82, $14, $14, $11, $08, $82, $0C, $0C, $1D, $04, $8C, $00, $07, $C2, $4B
                db      $88, $F1, $4C, $8C, $01, $02, $D1, $4B, $88, $E1, $4C, $88, $01, $4D, $8C, $01
                db      $02, $DC, $4B, $82, $14, $14, $11, $08, $82, $0C, $0C, $1D, $04, $8C, $00, $07
                db      $E4, $4B, $82, $14, $14, $11, $0C, $82, $14, $14, $0F, $08, $82, $0C, $0C, $1B
                db      $04, $8C, $00, $07, $F8, $4B, $82, $14, $14, $0F, $0C, $88, $F1, $4C, $82, $14
                db      $14, $11, $08, $82, $0C, $0C, $1D, $04, $8C, $00, $07, $0F, $4C, $82, $14, $14
                db      $11, $0C, $00, $5C, $11, $0C, $82, $0C, $0C, $1D, $04, $82, $14, $14, $11, $08
                db      $82, $0C, $0C, $1D, $04, $8C, $00, $07, $2C, $4C, $88, $F1, $4C, $8C, $01, $02
                db      $3B, $4C, $88, $E1, $4C, $88, $01, $4D, $8C, $01, $02, $46, $4C, $88, $E1, $4C
                db      $88, $F1, $4C, $88, $F1, $4C, $82, $14, $14, $11, $0C, $00, $08, $11, $04, $00
                db      $0C, $11, $0C, $00, $30, $8A, $B6, $4B, $30, $04, $33, $04, $35, $04, $38, $04
                db      $35, $04, $33, $04, $8C, $00, $03, $69, $4C, $89, $00, $30, $00, $2C, $1D, $18
                db      $24, $10, $29, $30, $27, $08, $29, $04, $2E, $08, $30, $04, $2E, $08, $29, $4C
                db      $2B, $06, $00, $02, $2C, $04, $2B, $06, $00, $02, $29, $04, $2C, $06, $00, $02
                db      $2E, $04, $2C, $06, $00, $02, $29, $04, $8C, $00, $02, $91, $4C, $89, $82, $31
                db      $31, $01, $04, $82, $15, $15, $01, $04, $01, $04, $01, $04, $01, $04, $01, $04
                db      $8C, $00, $02, $AF, $4C, $82, $31, $31, $01, $04, $82, $15, $15, $01, $04, $01
                db      $04, $01, $04, $01, $02, $01, $02, $01, $04, $01, $0C, $00, $08, $01, $04, $89
                db      $82, $14, $14, $11, $08, $82, $0C, $0C, $1D, $04, $8C, $00, $08, $E1, $4C, $89
                db      $82, $14, $14, $0F, $08, $82, $0C, $0C, $1B, $04, $8C, $00, $08, $F1, $4C, $89
                db      $88, $E1, $4C, $88, $F1, $4C, $88, $F1, $4C, $88, $E1, $4C, $89, $24, $4C, $00
                db      $08, $93, $05, $22, $04, $24, $08, $93, $04, $22, $64, $93, $05, $22, $08, $00
                db      $0C, $22, $04, $00, $0C, $22, $08, $00, $04, $00, $08, $22, $04, $00, $0C, $22
                db      $08, $00, $04, $22, $08, $00, $04, $93, $04, $24, $48, $93, $05, $20, $08, $22
                db      $04, $93, $04, $00, $08, $89, $1D, $4C, $00, $08, $93, $05, $1D, $04, $1D, $08
                db      $93, $04, $1B, $64, $93, $05, $1B, $08, $00, $0C, $1B, $04, $00, $0C, $1B, $08
                db      $00, $04, $00, $08, $1B, $04, $00, $0C, $1B, $08, $00, $04, $1B, $08, $00, $04
                db      $93, $04, $1D, $48, $93, $05, $1D, $08, $1D, $04, $93, $04, $00, $08, $89, $82
                db      $4D, $FF, $01, $88, $4D, $04, $4E, $00, $01, $02, $02, $03, $03, $04, $04, $04
                db      $03, $03, $02, $02, $01, $00, $00, $01, $02, $03, $03, $04, $04, $05, $04, $04
                db      $03, $03, $02, $01, $00, $00, $01, $02, $03, $04, $04, $05, $06, $05, $04, $04
                db      $03, $02, $01, $00, $00, $01, $02, $03, $04, $05, $06, $07, $06, $05, $04, $03
                db      $02, $01, $00, $00, $01, $02, $03, $04, $05, $06, $08, $06, $05, $04, $03, $02
                db      $01, $00, $00, $01, $02, $03, $04, $06, $08, $09, $08, $06, $04, $03, $02, $01
                db      $00, $00, $01, $02, $04, $06, $08, $0A, $0B, $0A, $08, $06, $04, $02, $01, $00
                db      $00, $02, $04, $06, $08, $0A, $0C, $0D, $0C, $0A, $08, $06, $04, $02, $00, $FC
                db      $F1, $4D, $FE, $00, $01, $01, $02, $03, $04, $05, $06, $05, $04, $03, $02, $01
                db      $01, $00, $00, $01, $02, $03, $04, $05, $06, $07, $06, $05, $04, $03, $02, $01
                db      $00, $00, $01, $02, $03, $04, $05, $06, $08, $06, $05, $04, $03, $02, $01, $00
                db      $00, $01, $02, $03, $04, $06, $08, $09, $08, $06, $04, $03, $02, $01, $00, $00
                db      $01, $02, $03, $04, $06, $08, $0A, $08, $06, $04, $03, $02, $01, $00, $00, $01
                db      $02, $04, $06, $08, $0A, $0B, $0A, $08, $06, $04, $02, $01, $00, $00, $01, $02
                db      $04, $06, $08, $0A, $0C, $0A, $08, $06, $04, $02, $01, $00, $00, $02, $04, $06
                db      $09, $0C, $0E, $10, $0E, $0C, $09, $06, $04, $02, $00, $FC, $6D, $4E, $FE, $8A
                db      $4E, $BD, $4E, $F0, $4E, $23, $4F, $56, $4F, $B0, $30, $30, $00, $38, $00, $34
                db      $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $08, $50, $1F, $58, $1F, $54
                db      $1F, $5C, $1F, $60, $06, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74
                db      $00, $7C, $00, $80, $F0, $88, $00, $84, $00, $8C, $06, $02, $B0, $30, $30, $00
                db      $38, $00, $34, $00, $3C, $00, $40, $1B, $48, $1F, $44, $18, $4C, $08, $50, $1F
                db      $58, $1F, $54, $1F, $5C, $1F, $60, $06, $68, $1F, $64, $1F, $6C, $1F, $70, $00
                db      $78, $00, $74, $00, $7C, $00, $80, $F0, $88, $00, $84, $00, $8C, $02, $02, $B0
                db      $3A, $30, $01, $38, $03, $34, $01, $3C, $01, $40, $24, $48, $0F, $44, $2A, $4C
                db      $13, $50, $10, $58, $10, $54, $10, $5C, $14, $60, $07, $68, $10, $64, $10, $6C
                db      $1F, $70, $07, $78, $00, $74, $00, $7C, $00, $80, $53, $88, $F5, $84, $55, $8C
                db      $05, $02, $B0, $03, $30, $01, $38, $71, $34, $71, $3C, $11, $40, $7F, $48, $7F
                db      $44, $08, $4C, $13, $50, $18, $58, $18, $54, $15, $5C, $53, $60, $1F, $68, $1F
                db      $64, $1F, $6C, $16, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $0F, $88, $0F
                db      $84, $0F, $8C, $06, $02, $B0, $03, $30, $01, $38, $71, $34, $71, $3C, $11, $40
                db      $7F, $48, $7F, $44, $08, $4C, $13, $50, $18, $58, $18, $54, $15, $5C, $5F, $60
                db      $1F, $68, $00, $64, $00, $6C, $00, $70, $00, $78, $00, $74, $00, $7C, $00, $80
                db      $06, $88, $06, $84, $06, $8C, $05, $02, $FF
; --- SoundBank_12 (Bank ID $12, $4F8A..$53C0, 1079 bytes) ---
SoundBank_12:
                dw      $4F92, $52C9, $530F, $5321  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $0D, $AD, $4F, $BB, $4F, $C9, $4F, $D7, $4F, $E5, $4F, $F3, $4F, $01, $50, $0F
                db      $50, $1D, $50, $2B, $50, $39, $50, $47, $50, $55, $50, $80, $80, $09, $00, $00
                db      $01, $00, $63, $50, $0C, $20, $01, $00, $0F, $80, $81, $09, $00, $00, $01, $00
                db      $EC, $50, $0C, $20, $00, $00, $0F, $80, $82, $09, $00, $00, $01, $00, $7D, $51
                db      $00, $20, $00, $00, $0F, $80, $20, $09, $00, $00, $01, $00, $9C, $51, $00, $20
                db      $00, $00, $0A, $80, $21, $09, $00, $00, $01, $00, $CD, $51, $00, $20, $00, $00
                db      $0A, $80, $22, $09, $00, $00, $01, $00, $04, $52, $00, $20, $00, $00, $0A, $80
                db      $40, $09, $00, $00, $01, $00, $35, $52, $00, $20, $00, $00, $0F, $80, $41, $09
                db      $00, $00, $01, $00, $6B, $52, $00, $20, $00, $00, $0F, $80, $42, $09, $00, $00
                db      $01, $00, $75, $52, $00, $20, $00, $00, $0F, $80, $43, $09, $00, $00, $01, $00
                db      $90, $52, $00, $20, $00, $00, $0F, $80, $44, $09, $00, $00, $01, $00, $B3, $52
                db      $00, $20, $00, $00, $0F, $80, $45, $09, $00, $00, $01, $00, $BD, $52, $00, $20
                db      $00, $00, $0F, $00, $10, $09, $00, $00, $01, $00, $C9, $52, $00, $20, $00, $00
                db      $0F, $93, $01, $00, $06, $0E, $02, $10, $02, $12, $02, $14, $02, $16, $02, $18
                db      $02, $1A, $02, $1C, $02, $1E, $02, $20, $02, $22, $02, $24, $02, $26, $0C, $29
                db      $06, $29, $0C, $26, $06, $28, $06, $29, $06, $2B, $18, $29, $18, $24, $0C, $26
                db      $06, $24, $06, $00, $06, $21, $06, $00, $06, $24, $06, $26, $0C, $24, $06, $24
                db      $1E, $26, $0C, $29, $06, $29, $0C, $26, $06, $28, $06, $29, $06, $2B, $18, $29
                db      $18, $30, $08, $2E, $08, $2D, $08, $2B, $08, $29, $08, $28, $08, $24, $18, $00
                db      $06, $27, $12, $2B, $1E, $29, $0C, $30, $2A, $29, $0C, $2B, $1E, $29, $0C, $30
                db      $1E, $24, $08, $26, $08, $28, $08, $2B, $1E, $29, $0C, $30, $12, $2E, $0C, $2D
                db      $0C, $2E, $0C, $2E, $32, $31, $3B, $35, $83, $84, $93, $01, $87, $01, $00, $06
                db      $02, $02, $04, $02, $06, $02, $08, $02, $0A, $02, $0C, $02, $0E, $02, $10, $02
                db      $12, $02, $14, $02, $16, $02, $18, $02, $22, $0C, $22, $06, $22, $0C, $22, $06
                db      $22, $06, $22, $06, $22, $18, $22, $18, $21, $0C, $21, $06, $21, $06, $00, $06
                db      $21, $06, $00, $06, $21, $06, $21, $0C, $21, $06, $21, $1E, $22, $0C, $22, $06
                db      $22, $0C, $22, $06, $22, $06, $22, $06, $22, $18, $22, $18, $28, $08, $28, $08
                db      $28, $08, $24, $08, $24, $08, $24, $08, $21, $18, $00, $06, $23, $12, $24, $1E
                db      $24, $0C, $2B, $2A, $24, $0C, $24, $1E, $24, $0C, $24, $1E, $21, $08, $22, $08
                db      $24, $08, $24, $1E, $24, $0C, $2B, $12, $2B, $0C, $2B, $0C, $2B, $0C, $29, $32
                db      $2E, $3B, $2E, $22, $2D, $12, $2B, $13, $2D, $3C, $84, $93, $02, $00, $1E, $16
                db      $60, $15, $60, $16, $60, $15, $48, $15, $06, $14, $12, $13, $60, $11, $60, $13
                db      $60, $16, $32, $16, $3B, $93, $03, $11, $83, $84, $82, $0A, $00, $1E, $29, $30
                db      $2B, $18, $29, $18, $24, $30, $28, $30, $29, $30, $2B, $18, $29, $18, $28, $48
                db      $28, $06, $27, $12, $26, $2A, $29, $36, $24, $2A, $28, $36, $26, $2A, $29, $36
                db      $26, $32, $25, $3B, $29, $5B, $86, $01, $29, $28, $84, $82, $0A, $00, $1E, $26
                db      $30, $26, $18, $26, $18, $24, $30, $24, $30, $26, $30, $26, $18, $26, $18, $24
                db      $48, $24, $06, $25, $12, $22, $2A, $22, $36, $21, $2A, $21, $36, $22, $2A, $22
                db      $36, $22, $32, $22, $3B, $22, $22, $21, $12, $1F, $13, $21, $14, $86, $01, $21
                db      $28, $84, $82, $0A, $00, $1E, $22, $30, $22, $18, $22, $18, $21, $30, $21, $30
                db      $22, $30, $22, $18, $22, $18, $21, $48, $21, $06, $20, $12, $1F, $2A, $1F, $36
                db      $1D, $2A, $29, $36, $1F, $2A, $1F, $36, $1D, $32, $1D, $3B, $1D, $5B, $86, $01
                db      $1D, $28, $84, $82, $30, $30, $00, $12, $00, $06, $01, $06, $01, $2A, $01, $06
                db      $01, $30, $01, $2A, $01, $06, $01, $18, $00, $06, $01, $06, $00, $06, $01, $06
                db      $8C, $00, $02, $3E, $52, $01, $2A, $01, $06, $01, $30, $8C, $00, $03, $57, $52
                db      $01, $18, $01, $1A, $01, $1C, $01, $1F, $84, $82, $30, $14, $00, $12, $00, $06
                db      $01, $06, $84, $82, $20, $20, $00, $1E, $00, $18, $01, $18, $00, $18, $01, $18
                db      $8C, $00, $07, $7A, $52, $00, $18, $01, $1A, $00, $1C, $01, $1F, $84, $82, $15
                db      $15, $00, $1E, $01, $0C, $01, $0C, $01, $0C, $01, $0C, $8C, $00, $0E, $95, $52
                db      $01, $0C, $01, $0C, $01, $0D, $01, $0D, $01, $0E, $01, $0E, $01, $0F, $01, $10
                db      $84, $82, $23, $23, $00, $0C, $01, $06, $00, $0C, $84, $82, $14, $30, $01, $03
                db      $01, $03, $01, $0C, $00, $0C, $84, $CB, $52, $FF, $FF, $FF, $FF, $FF, $FF, $FF
                db      $FF, $FF, $FE, $FE, $FE, $FE, $EE, $EE, $EE, $EE, $ED, $ED, $ED, $DD, $DD, $DD
                db      $DD, $DC, $DC, $DC, $CC, $CC, $CC, $BB, $BB, $BB, $BB, $BB, $BB, $AA, $AA, $AA
                db      $AA, $BB, $BB, $99, $99, $99, $99, $99, $99, $88, $88, $88, $88, $88, $88, $77
                db      $77, $77, $77, $77, $77, $66, $66, $66, $66, $66, $66, $55, $01, $11, $53, $00
                db      $01, $02, $04, $06, $08, $0A, $0B, $0A, $08, $06, $04, $02, $01, $00, $FE, $27
                db      $53, $5A, $53, $8D, $53, $B0, $1B, $30, $6E, $38, $5A, $34, $20, $3C, $03, $40
                db      $1C, $48, $30, $44, $0E, $4C, $05, $50, $9E, $58, $9D, $54, $1E, $5C, $9E, $60
                db      $1C, $68, $01, $64, $1B, $6C, $1C, $70, $05, $78, $01, $74, $01, $7C, $03, $80
                db      $34, $88, $F0, $84, $20, $8C, $30, $02, $B0, $3C, $30, $11, $38, $11, $34, $71
                db      $3C, $73, $40, $25, $48, $10, $44, $1B, $4C, $10, $50, $1F, $58, $0C, $54, $1F
                db      $5C, $0C, $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00, $78, $00, $74, $00
                db      $7C, $00, $80, $13, $88, $03, $84, $13, $8C, $04, $02, $B0, $3C, $30, $11, $38
                db      $11, $34, $71, $3C, $73, $40, $25, $48, $0A, $44, $1B, $4C, $0A, $50, $1F, $58
                db      $0C, $54, $1F, $5C, $0C, $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00, $78
                db      $06, $74, $00, $7C, $06, $80, $13, $88, $20, $84, $13, $8C, $20, $02, $FF
; --- SoundBank_13 (Bank ID $13, $53C1..$541C, 92 bytes) ---
SoundBank_13:
                dw      $53C9, $53E7, $53E7, $53E7  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $D0, $53, $D0, $53, $D2, $53, $00, $00, $80, $82, $10, $00, $00, $01, $00
                db      $E0, $53, $00, $20, $00, $00, $0F, $96, $8E, $93, $01, $01, $3C, $84, $E9, $53
                db      $B0, $04, $30, $00, $38, $0B, $34, $00, $3C, $0F, $40, $17, $48, $00, $44, $1F
                db      $4C, $00, $50, $1F, $58, $07, $54, $1F, $5C, $07, $60, $10, $68, $09, $64, $10
                db      $6C, $09, $70, $00, $78, $09, $74, $00, $7C, $09, $80, $07, $88, $1F, $84, $0F
                db      $8C, $1F, $02, $FF
; --- SoundBank_14 (Bank ID $14, $541D..$5483, 103 bytes) ---
SoundBank_14:
                dw      $5425, $5447, $5447, $544E  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $2C, $54, $2C, $54, $2E, $54, $00, $00, $80, $82, $04, $00, $00, $01, $00
                db      $3C, $54, $00, $20, $01, $00, $0F, $96, $93, $01, $8D, $0D, $19, $28, $8E, $00
                db      $0A, $84, $49, $54, $00, $18, $30, $18, $FD, $50, $54, $B0, $3C, $30, $3A, $38
                db      $12, $34, $10, $3C, $70, $40, $20, $48, $00, $44, $00, $4C, $00, $50, $16, $58
                db      $08, $54, $98, $5C, $08, $60, $00, $68, $00, $64, $00, $6C, $00, $70, $00, $78
                db      $00, $74, $00, $7C, $00, $80, $05, $88, $08, $84, $03, $8C, $08, $02, $FF
; --- SoundBank_16 (Bank ID $16, $5484..$5587, 260 bytes) ---
SoundBank_16:
                dw      $548C, $54E8, $54E8, $54E8  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $93, $54, $93, $54, $95, $54, $00, $00, $80, $82, $01, $00, $00, $01, $00
                db      $A3, $54, $04, $20, $00, $00, $0F, $96, $8E, $93, $03, $88, $B3, $54, $93, $01
                db      $01, $32, $81, $05, $00, $60, $84, $81, $02, $01, $01, $02, $01, $03, $01, $04
                db      $01, $05, $01, $06, $01, $07, $01, $08, $01, $09, $01, $0A, $01, $0B, $01, $0C
                db      $01, $0D, $01, $0C, $01, $0B, $01, $0A, $01, $09, $01, $08, $01, $07, $01, $06
                db      $01, $05, $01, $04, $01, $03, $01, $02, $14, $81, $01, $89, $EE, $54, $21, $55
                db      $54, $55, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00
                db      $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07
                db      $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3
                db      $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40
                db      $45, $48, $00, $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14, $5C, $0F, $60
                db      $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $07, $80
                db      $A3, $88, $A3, $84, $61, $8C, $34, $02, $B0, $33, $30, $13, $38, $10, $34, $15
                db      $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14
                db      $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04
                db      $7C, $07, $80, $A3, $88, $A3, $84, $61, $8C, $FF, $02, $FF
; --- SoundBank_19 (Bank ID $19, $5588..$55E6, 95 bytes) ---
SoundBank_19:
                dw      $5590, $55B1, $55B1, $55B1  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $97, $55, $97, $55, $99, $55, $00, $00, $80, $82, $10, $00, $00, $01, $00
                db      $A7, $55, $00, $20, $00, $00, $0F, $93, $01, $95, $03, $06, $0C, $03, $50, $96
                db      $84, $B3, $55, $B0, $05, $30, $03, $38, $03, $34, $02, $3C, $01, $40, $00, $48
                db      $00, $44, $00, $4C, $00, $50, $05, $58, $05, $54, $06, $5C, $08, $60, $1F, $68
                db      $18, $64, $16, $6C, $14, $70, $01, $78, $08, $74, $07, $7C, $06, $80, $01, $88
                db      $01, $84, $01, $8C, $09, $02, $FF
; --- SoundBank_1A (Bank ID $1A, $55E7..$5645, 95 bytes) ---
SoundBank_1A:
                dw      $55EF, $5610, $5610, $5610  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $F6, $55, $F6, $55, $F8, $55, $00, $00, $80, $82, $10, $00, $00, $01, $00
                db      $06, $56, $00, $20, $00, $00, $0F, $93, $01, $95, $03, $06, $0C, $03, $64, $96
                db      $84, $12, $56, $B0, $11, $30, $73, $38, $12, $34, $60, $3C, $21, $40, $32, $48
                db      $32, $44, $08, $4C, $00, $50, $1F, $58, $1F, $54, $19, $5C, $D9, $60, $1F, $68
                db      $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $01, $7C, $07, $80, $00, $88
                db      $00, $84, $00, $8C, $0A, $02, $FF
; --- SoundBank_1B (Bank ID $1B, $5646..$56A7, 98 bytes) ---
SoundBank_1B:
                dw      $564E, $5672, $5672, $5672  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $55, $56, $55, $56, $57, $56, $00, $00, $80, $82, $0A, $00, $00, $01, $00
                db      $65, $56, $00, $20, $00, $00, $0F, $96, $93, $01, $01, $01, $03, $01, $8C, $00
                db      $14, $68, $56, $84, $74, $56, $B0, $3A, $30, $73, $38, $18, $34, $11, $3C, $71
                db      $40, $2D, $48, $21, $44, $05, $4C, $0B, $50, $13, $58, $15, $54, $0B, $5C, $0E
                db      $60, $12, $68, $0E, $64, $1F, $6C, $1F, $70, $04, $78, $06, $74, $03, $7C, $01
                db      $80, $54, $88, $6A, $84, $09, $8C, $09, $02, $FF
; --- SoundBank_1C (Bank ID $1C, $56A8..$5707, 96 bytes) ---
SoundBank_1C:
                dw      $56B0, $56D2, $56D2, $56D2  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $B7, $56, $B7, $56, $B9, $56, $00, $00, $80, $82, $10, $00, $00, $01, $00
                db      $C7, $56, $00, $20, $00, $00, $0F, $8E, $93, $01, $95, $03, $06, $0C, $03, $1E
                db      $96, $84, $D4, $56, $B0, $3B, $30, $01, $38, $71, $34, $72, $3C, $12, $40, $24
                db      $48, $06, $44, $10, $4C, $00, $50, $D7, $58, $9F, $54, $9F, $5C, $DF, $60, $0E
                db      $68, $06, $64, $06, $6C, $08, $70, $09, $78, $04, $74, $03, $7C, $1F, $80, $10
                db      $88, $81, $84, $A0, $8C, $80, $02, $FF
; --- SoundBank_1D (Bank ID $1D, $5708..$5765, 94 bytes) ---
SoundBank_1D:
                dw      $5710, $5730, $5730, $5730  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $17, $57, $17, $57, $19, $57, $00, $00, $80, $82, $06, $00, $00, $01, $00
                db      $27, $57, $00, $20, $00, $00, $0F, $96, $93, $01, $8D, $25, $01, $0D, $8E, $84
                db      $32, $57, $B0, $34, $30, $01, $38, $10, $34, $01, $3C, $01, $40, $20, $48, $00
                db      $44, $20, $4C, $00, $50, $1F, $58, $5F, $54, $5F, $5C, $5F, $60, $0C, $68, $0A
                db      $64, $05, $6C, $0A, $70, $07, $78, $0C, $74, $07, $7C, $0C, $80, $C8, $88, $1F
                db      $84, $08, $8C, $1F, $02, $FF
; --- SoundBank_1E (Bank ID $1E, $5766..$57CC, 103 bytes) ---
SoundBank_1E:
                dw      $576E, $578C, $578C, $5797  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $75, $57, $75, $57, $77, $57, $00, $00, $80, $82, $06, $00, $00, $01, $00
                db      $85, $57, $00, $20, $01, $00, $0F, $8E, $96, $93, $01, $25, $2A, $84, $8E, $57
                db      $00, $0C, $18, $24, $30, $24, $18, $0C, $FD, $99, $57, $B0, $34, $30, $01, $38
                db      $10, $34, $01, $3C, $01, $40, $20, $48, $00, $44, $20, $4C, $00, $50, $1F, $58
                db      $5F, $54, $5F, $5C, $5F, $60, $0C, $68, $05, $64, $05, $6C, $05, $70, $07, $78
                db      $0C, $74, $07, $7C, $0C, $80, $C8, $88, $1F, $84, $08, $8C, $1F, $02, $FF
; --- SoundBank_1F (Bank ID $1F, $57CD..$584F, 131 bytes) ---
SoundBank_1F:
                dw      $57D5, $581A, $581A, $581A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $DC, $57, $DC, $57, $DE, $57, $00, $00, $80, $82, $02, $00, $00, $01, $00
                db      $EC, $57, $00, $20, $00, $00, $0F, $96, $93, $01, $25, $01, $24, $01, $23, $01
                db      $22, $01, $21, $01, $20, $01, $1F, $01, $20, $01, $21, $01, $22, $01, $23, $01
                db      $24, $01, $25, $01, $26, $01, $27, $01, $28, $01, $29, $01, $2A, $01, $2B, $01
                db      $2C, $2A, $00, $30, $84, $1C, $58, $B0, $2C, $30, $05, $38, $01, $34, $05, $3C
                db      $01, $40, $2C, $48, $05, $44, $33, $4C, $05, $50, $59, $58, $5C, $54, $5C, $5C
                db      $5C, $60, $17, $68, $0C, $64, $0E, $6C, $0C, $70, $17, $78, $0E, $74, $0B, $7C
                db      $0E, $80, $47, $88, $34, $84, $15, $8C, $34, $02, $FF
; --- SoundBank_20 (Bank ID $20, $5850..$58C3, 116 bytes) ---
SoundBank_20:
                dw      $5858, $588E, $588E, $588E  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $5F, $58, $5F, $58, $61, $58, $00, $00, $80, $82, $01, $00, $00, $01, $00
                db      $6F, $58, $00, $20, $00, $00, $0F, $8E, $96, $93, $01, $25, $02, $23, $02, $21
                db      $02, $1F, $02, $21, $02, $23, $01, $25, $01, $27, $01, $29, $01, $2B, $01, $81
                db      $02, $2C, $E0, $81, $01, $84, $90, $58, $B0, $34, $30, $01, $38, $10, $34, $01
                db      $3C, $00, $40, $25, $48, $00, $44, $29, $4C, $00, $50, $1F, $58, $5F, $54, $5F
                db      $5C, $5F, $60, $0C, $68, $0C, $64, $05, $6C, $0C, $70, $07, $78, $0C, $74, $07
                db      $7C, $0C, $80, $C8, $88, $5F, $84, $08, $8C, $5F, $02, $FF
; --- SoundBank_2D (Bank ID $2D, $58C4..$5927, 100 bytes) ---
SoundBank_2D:
                dw      $58CC, $58F2, $58F2, $58F2  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $D9, $58, $D9, $58, $DB, $58, $E9, $58, $E9, $58, $E9, $58, $00, $00, $80
                db      $82, $80, $00, $00, $01, $00, $EB, $58, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $10, $01, $84, $F4, $58, $B0, $34, $30, $71, $38, $0B, $34, $71
                db      $3C, $11, $40, $08, $48, $00, $44, $08, $4C, $00, $50, $10, $58, $1F, $54, $15
                db      $5C, $1F, $60, $10, $68, $0E, $64, $10, $6C, $0E, $70, $00, $78, $0E, $74, $00
                db      $7C, $0E, $80, $0F, $88, $50, $84, $0F, $8C, $50, $02, $FF
; --- SoundBank_2E (Bank ID $2E, $5928..$598C, 101 bytes) ---
SoundBank_2E:
                dw      $5930, $5957, $5957, $5957  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $3D, $59, $3D, $59, $3F, $59, $4D, $59, $4D, $59, $4D, $59, $00, $00, $80
                db      $82, $80, $00, $00, $01, $00, $4F, $59, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $01, $20, $01, $84, $59, $59, $B0, $25, $30, $04, $38, $04, $34
                db      $1A, $3C, $71, $40, $11, $48, $04, $44, $00, $4C, $00, $50, $1D, $58, $1F, $54
                db      $1F, $5C, $1F, $60, $04, $68, $0F, $64, $0F, $6C, $0F, $70, $01, $78, $0F, $74
                db      $0F, $7C, $0F, $80, $22, $88, $50, $84, $50, $8C, $50, $02, $FF
; --- SoundBank_2F (Bank ID $2F, $598D..$59FF, 115 bytes) ---
SoundBank_2F:
                dw      $5995, $59BB, $59BB, $59CA  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $A2, $59, $A2, $59, $A4, $59, $B2, $59, $B2, $59, $B2, $59, $00, $00, $80
                db      $82, $60, $00, $00, $01, $00, $B4, $59, $00, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $3D, $01, $84, $BD, $59, $00, $02, $04, $06, $08, $0A, $0C, $0A
                db      $08, $06, $04, $02, $FD, $CC, $59, $B0, $3D, $30, $02, $38, $02, $34, $01, $3C
                db      $04, $40, $20, $48, $00, $44, $00, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C
                db      $1F, $60, $00, $68, $15, $64, $10, $6C, $10, $70, $00, $78, $1F, $74, $0C, $7C
                db      $0C, $80, $00, $88, $6F, $84, $6F, $8C, $6F, $02, $FF
; --- SoundBank_30 (Bank ID $30, $5A00..$5ABD, 190 bytes) ---
SoundBank_30:
                dw      $5A08, $5A66, $5A79, $5A88  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $15, $5A, $15, $5A, $17, $5A, $25, $5A, $33, $5A, $41, $5A, $00, $00, $80
                db      $82, $50, $00, $00, $01, $00, $4F, $5A, $30, $20, $01, $00, $0F, $80, $20, $50
                db      $00, $00, $01, $00, $54, $5A, $30, $20, $00, $01, $0E, $80, $21, $50, $00, $00
                db      $01, $00, $5A, $5A, $30, $20, $00, $01, $0E, $80, $22, $50, $00, $00, $01, $00
                db      $60, $5A, $30, $20, $00, $01, $0E, $93, $01, $01, $01, $84, $8D, $01, $0D, $01
                db      $8E, $84, $8D, $01, $08, $01, $8E, $84, $8D, $01, $05, $01, $8E, $84, $68, $5A
                db      $FF, $FF, $EE, $DD, $CC, $BB, $AA, $99, $88, $77, $66, $55, $44, $33, $22, $11
                db      $02, $7B, $5A, $00, $02, $04, $06, $08, $0A, $0C, $0A, $08, $06, $04, $02, $FD
                db      $8A, $5A, $B0, $39, $30, $FF, $38, $FC, $34, $F9, $3C, $08, $40, $30, $48, $3A
                db      $44, $2A, $4C, $00, $50, $9F, $58, $9F, $54, $1C, $5C, $1F, $60, $0D, $68, $04
                db      $64, $08, $6C, $10, $70, $10, $78, $08, $74, $09, $7C, $0C, $80, $22, $88, $D2
                db      $84, $E2, $8C, $6F, $02, $FF
; --- SoundBank_31 (Bank ID $31, $5ABE..$5B3A, 125 bytes) ---
SoundBank_31:
                dw      $5AC6, $5AF6, $5AF6, $5B05  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $D3, $5A, $D3, $5A, $D5, $5A, $E3, $5A, $E3, $5A, $E3, $5A, $00, $00, $80
                db      $82, $06, $00, $00, $01, $00, $E5, $5A, $00, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $01, $01, $0D, $01, $19, $01, $25, $01, $31, $01, $3D, $01, $84
                db      $F8, $5A, $00, $02, $04, $06, $08, $0A, $0C, $0A, $08, $06, $04, $02, $FD, $07
                db      $5B, $B0, $22, $30, $1F, $38, $13, $34, $75, $3C, $7E, $40, $40, $48, $38, $44
                db      $29, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $1F, $68, $1F, $64
                db      $1F, $6C, $10, $70, $00, $78, $00, $74, $00, $7C, $0C, $80, $03, $88, $06, $84
                db      $04, $8C, $6F, $02, $FF
; --- SoundBank_32 (Bank ID $32, $5B3B..$5C07, 205 bytes) ---
SoundBank_32:
                dw      $5B43, $5BC3, $5BC3, $5BD2  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $50, $5B, $50, $5B, $52, $5B, $60, $5B, $6E, $5B, $7C, $5B, $00, $00, $80
                db      $82, $06, $00, $00, $01, $00, $8A, $5B, $30, $20, $01, $00, $0F, $80, $20, $06
                db      $00, $00, $01, $00, $92, $5B, $24, $20, $00, $00, $07, $80, $21, $06, $00, $00
                db      $01, $00, $97, $5B, $54, $20, $00, $00, $0E, $80, $22, $06, $00, $00, $01, $00
                db      $9C, $5B, $48, $20, $00, $00, $0C, $96, $8E, $93, $01, $88, $A2, $5B, $84, $8E
                db      $88, $A2, $5B, $84, $8E, $88, $A2, $5B, $84, $8E, $94, $88, $A2, $5B, $84, $01
                db      $01, $02, $01, $04, $01, $01, $01, $03, $01, $02, $01, $04, $01, $05, $01, $02
                db      $01, $04, $01, $04, $01, $06, $01, $03, $01, $05, $01, $02, $01, $01, $01, $89
                db      $C5, $5B, $00, $02, $04, $06, $08, $0A, $0C, $0A, $08, $06, $04, $02, $FD, $D4
                db      $5B, $B0, $22, $30, $1F, $38, $13, $34, $75, $3C, $7E, $40, $40, $48, $38, $44
                db      $29, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $1F, $68, $1F, $64
                db      $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $03, $88, $06, $84
                db      $04, $8C, $06, $02, $FF
; --- SoundBank_21 (Bank ID $21, $5C08..$5CC5, 190 bytes) ---
SoundBank_21:
                dw      $5C10, $5C90, $5C90, $5C90  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $17, $5C, $17, $5C, $19, $5C, $00, $00, $80, $82, $01, $00, $00, $01, $00
                db      $27, $5C, $00, $20, $00, $00, $0F, $96, $93, $01, $8D, $88, $4C, $5C, $8B, $0C
                db      $8C, $00, $04, $2B, $5C, $8B, $F4, $88, $6E, $5C, $8B, $F4, $8C, $00, $04, $37
                db      $5C, $8B, $0C, $8C, $01, $03, $2B, $5C, $8E, $00, $0A, $84, $01, $02, $01, $02
                db      $03, $01, $03, $04, $01, $04, $05, $01, $05, $06, $01, $06, $07, $01, $07, $08
                db      $01, $08, $09, $01, $09, $0A, $01, $0A, $0B, $01, $0B, $0C, $01, $89, $0C, $0B
                db      $01, $0B, $0A, $01, $0A, $09, $01, $09, $08, $01, $08, $07, $01, $07, $06, $01
                db      $06, $05, $01, $05, $04, $01, $04, $03, $01, $03, $02, $01, $02, $01, $01, $89
                db      $92, $5C, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00
                db      $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07
                db      $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3
                db      $84, $61, $8C, $31, $02, $FF
; --- SoundBank_22 (Bank ID $22, $5CC6..$5D72, 173 bytes) ---
SoundBank_22:
                dw      $5CCE, $5D3D, $5D3D, $5D3D  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $DB, $5C, $DB, $5C, $DD, $5C, $EB, $5C, $F9, $5C, $F9, $5C, $00, $00, $80
                db      $82, $06, $00, $00, $01, $00, $FB, $5C, $24, $20, $00, $00, $0F, $80, $20, $06
                db      $00, $00, $01, $00, $21, $5D, $24, $20, $00, $00, $0C, $00, $00, $8E, $96, $93
                db      $01, $14, $01, $00, $01, $0F, $01, $00, $01, $18, $01, $00, $01, $14, $01, $00
                db      $01, $0D, $01, $00, $01, $16, $01, $00, $01, $11, $01, $00, $01, $8C, $00, $03
                db      $FB, $5C, $84, $8D, $14, $0F, $02, $0F, $18, $02, $18, $14, $02, $14, $0D, $02
                db      $0D, $16, $02, $16, $11, $02, $8E, $00, $02, $8C, $00, $03, $21, $5D, $84, $3F
                db      $5D, $B0, $22, $30, $1F, $38, $13, $34, $75, $3C, $7E, $40, $30, $48, $2A, $44
                db      $20, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $1F, $68, $1F, $64
                db      $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $03, $88, $06, $84
                db      $04, $8C, $06, $02, $FF
; --- SoundBank_23 (Bank ID $23, $5D73..$5E04, 146 bytes) ---
SoundBank_23:
                dw      $5D7B, $5DCF, $5DCF, $5DCF  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $88, $5D, $88, $5D, $8A, $5D, $98, $5D, $98, $5D, $98, $5D, $00, $00, $80
                db      $82, $07, $00, $00, $01, $00, $9A, $5D, $36, $20, $00, $00, $0F, $00, $00, $8E
                db      $96, $93, $01, $01, $01, $02, $01, $03, $01, $04, $01, $05, $01, $06, $01, $07
                db      $01, $08, $01, $09, $01, $0A, $01, $0B, $01, $0C, $01, $0D, $01, $0E, $01, $0F
                db      $01, $10, $01, $11, $01, $12, $01, $13, $01, $14, $01, $15, $01, $16, $01, $17
                db      $01, $18, $01, $84, $D1, $5D, $B0, $04, $30, $06, $38, $31, $34, $0D, $3C, $05
                db      $40, $17, $48, $00, $44, $12, $4C, $00, $50, $1C, $58, $4E, $54, $5C, $5C, $4D
                db      $60, $08, $68, $04, $64, $07, $6C, $09, $70, $00, $78, $00, $74, $00, $7C, $00
                db      $80, $13, $88, $52, $84, $10, $8C, $32, $02, $FF
; --- SoundBank_24 (Bank ID $24, $5E05..$5E6A, 102 bytes) ---
SoundBank_24:
                dw      $5E0D, $5E35, $5E35, $5E35  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $1A, $5E, $1A, $5E, $1C, $5E, $2A, $5E, $2A, $5E, $2A, $5E, $00, $00, $80
                db      $82, $0B, $00, $00, $01, $00, $2C, $5E, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $01, $48, $10, $8E, $84, $37, $5E, $B0, $24, $30, $7F, $38, $71
                db      $34, $15, $3C, $11, $40, $25, $48, $00, $44, $3E, $4C, $00, $50, $1F, $58, $58
                db      $54, $1F, $5C, $1F, $60, $13, $68, $11, $64, $0E, $6C, $11, $70, $04, $78, $08
                db      $74, $05, $7C, $08, $80, $55, $88, $05, $84, $62, $8C, $05, $02, $FF
; --- SoundBank_25 (Bank ID $25, $5E6B..$5F45, 219 bytes) ---
SoundBank_25:
                dw      $5E73, $5EA6, $5EA6, $5EA6  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $80, $5E, $80, $5E, $82, $5E, $90, $5E, $90, $5E, $90, $5E, $00, $00, $80
                db      $82, $06, $00, $00, $01, $00, $92, $5E, $36, $20, $00, $00, $0F, $00, $00, $8E
                db      $96, $93, $01, $01, $01, $93, $02, $01, $01, $93, $03, $01, $01, $8C, $00, $0A
                db      $92, $5E, $84, $AC, $5E, $DF, $5E, $12, $5F, $B0, $39, $30, $01, $38, $03, $34
                db      $01, $3C, $01, $40, $12, $48, $13, $44, $2C, $4C, $10, $50, $9A, $58, $1D, $54
                db      $9F, $5C, $DF, $60, $15, $68, $1A, $64, $18, $6C, $00, $70, $00, $78, $06, $74
                db      $03, $7C, $07, $80, $67, $88, $B4, $84, $24, $8C, $03, $02, $B0, $04, $30, $00
                db      $38, $01, $34, $01, $3C, $06, $40, $00, $48, $05, $44, $0A, $4C, $05, $50, $1F
                db      $58, $19, $54, $1A, $5C, $1F, $60, $12, $68, $12, $64, $1C, $6C, $13, $70, $01
                db      $78, $17, $74, $01, $7C, $0D, $80, $F5, $88, $C3, $84, $33, $8C, $A6, $02, $B0
                db      $28, $30, $01, $38, $03, $34, $02, $3C, $03, $40, $1A, $48, $21, $44, $25, $4C
                db      $10, $50, $1F, $58, $9F, $54, $1F, $5C, $1F, $60, $10, $68, $10, $64, $10, $6C
                db      $10, $70, $12, $78, $12, $74, $12, $7C, $12, $80, $A6, $88, $A6, $84, $A6, $8C
                db      $A8, $02, $FF
; --- SoundBank_2B (Bank ID $2B, $5F46..$5FAB, 102 bytes) ---
SoundBank_2B:
                dw      $5F4E, $5F76, $5F76, $5F76  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $5B, $5F, $5B, $5F, $5D, $5F, $6B, $5F, $6B, $5F, $6B, $5F, $00, $00, $80
                db      $82, $14, $00, $00, $01, $00, $6D, $5F, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $27, $35, $0D, $8E, $84, $78, $5F, $B0, $04, $30, $00, $38, $0F
                db      $34, $00, $3C, $0F, $40, $17, $48, $05, $44, $1F, $4C, $05, $50, $1F, $58, $13
                db      $54, $1F, $5C, $1F, $60, $1F, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00
                db      $74, $00, $7C, $00, $80, $07, $88, $0E, $84, $0F, $8C, $0F, $02, $FF
; --- SoundBank_2C (Bank ID $2C, $5FAC..$6032, 135 bytes) ---
SoundBank_2C:
                dw      $5FB4, $5FDA, $5FDA, $5FFD  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $C1, $5F, $C1, $5F, $C3, $5F, $D1, $5F, $D1, $5F, $D1, $5F, $00, $00, $80
                db      $82, $A0, $00, $00, $01, $00, $D3, $5F, $12, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $25, $01, $84, $DC, $5F, $00, $02, $04, $06, $08, $0A, $0C, $0E
                db      $10, $12, $14, $16, $18, $1A, $1C, $1E, $20, $1E, $1C, $1A, $18, $16, $14, $12
                db      $10, $0E, $0C, $0A, $08, $06, $04, $02, $FD, $FF, $5F, $B0, $3B, $30, $01, $38
                db      $71, $34, $72, $3C, $12, $40, $24, $48, $06, $44, $1F, $4C, $00, $50, $D7, $58
                db      $9F, $54, $9F, $5C, $DF, $60, $0E, $68, $06, $64, $06, $6C, $09, $70, $09, $78
                db      $04, $74, $03, $7C, $04, $80, $10, $88, $81, $84, $A0, $8C, $0F, $02, $FF
; --- SoundBank_26 (Bank ID $26, $6033..$6098, 102 bytes) ---
SoundBank_26:
                dw      $603B, $6063, $6063, $6063  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $48, $60, $48, $60, $4A, $60, $58, $60, $58, $60, $58, $60, $00, $00, $80
                db      $82, $14, $00, $00, $01, $00, $5A, $60, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $27, $35, $07, $8E, $84, $65, $60, $B0, $04, $30, $00, $38, $0F
                db      $34, $00, $3C, $0F, $40, $17, $48, $05, $44, $1F, $4C, $05, $50, $1F, $58, $13
                db      $54, $1F, $5C, $1F, $60, $1F, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00
                db      $74, $00, $7C, $00, $80, $07, $88, $0E, $84, $0F, $8C, $0F, $02, $FF
; --- SoundBank_27 (Bank ID $27, $6099..$60FE, 102 bytes) ---
SoundBank_27:
                dw      $60A1, $60C9, $60C9, $60C9  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $AE, $60, $AE, $60, $B0, $60, $BE, $60, $BE, $60, $BE, $60, $00, $00, $80
                db      $82, $14, $00, $00, $01, $00, $C0, $60, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $19, $2C, $14, $8E, $84, $CB, $60, $B0, $3A, $30, $15, $38, $70
                db      $34, $11, $3C, $70, $40, $24, $48, $17, $44, $1B, $4C, $00, $50, $9F, $58, $06
                db      $54, $5F, $5C, $1B, $60, $08, $68, $14, $64, $0B, $6C, $14, $70, $06, $78, $02
                db      $74, $04, $7C, $03, $80, $57, $88, $01, $84, $03, $8C, $28, $02, $FF
; --- SoundBank_28 (Bank ID $28, $60FF..$616F, 113 bytes) ---
SoundBank_28:
                dw      $6107, $6131, $6131, $613A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $14, $61, $14, $61, $16, $61, $24, $61, $24, $61, $24, $61, $00, $00, $80
                db      $82, $14, $00, $00, $01, $00, $26, $61, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $87, $01, $35, $0A, $87, $00, $84, $33, $61, $00, $02, $04, $06
                db      $08, $0A, $FD, $3C, $61, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40
                db      $45, $48, $00, $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14, $5C, $1F, $60
                db      $08, $68, $07, $64, $0B, $6C, $0B, $70, $01, $78, $01, $74, $04, $7C, $08, $80
                db      $A3, $88, $A3, $84, $61, $8C, $2F, $02, $FF
; --- SoundBank_29 (Bank ID $29, $6170..$61E0, 113 bytes) ---
SoundBank_29:
                dw      $6178, $61A2, $61A2, $61AB  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $85, $61, $85, $61, $87, $61, $95, $61, $95, $61, $95, $61, $00, $00, $80
                db      $82, $14, $00, $00, $01, $00, $97, $61, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $87, $01, $8D, $27, $33, $07, $8E, $84, $A4, $61, $00, $02, $04, $06
                db      $08, $0A, $FD, $AD, $61, $B0, $24, $30, $72, $38, $11, $34, $12, $3C, $71, $40
                db      $23, $48, $03, $44, $23, $4C, $06, $50, $0C, $58, $88, $54, $0C, $5C, $88, $60
                db      $1F, $68, $1F, $64, $1F, $6C, $1F, $70, $03, $78, $01, $74, $03, $7C, $01, $80
                db      $05, $88, $09, $84, $05, $8C, $09, $02, $FF
; --- SoundBank_2A (Bank ID $2A, $61E1..$6246, 102 bytes) ---
SoundBank_2A:
                dw      $61E9, $6211, $6211, $6211  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $F6, $61, $F6, $61, $F8, $61, $06, $62, $06, $62, $06, $62, $00, $00, $80
                db      $82, $14, $00, $00, $01, $00, $08, $62, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $3A, $3F, $08, $8E, $84, $13, $62, $B0, $3A, $30, $15, $38, $70
                db      $34, $11, $3C, $70, $40, $24, $48, $17, $44, $1B, $4C, $06, $50, $9F, $58, $06
                db      $54, $5F, $5C, $1B, $60, $08, $68, $14, $64, $0B, $6C, $14, $70, $06, $78, $02
                db      $74, $04, $7C, $03, $80, $57, $88, $01, $84, $03, $8C, $28, $02, $FF
; --- SoundBank_34 (Bank ID $34, $6247..$6381, 315 bytes) ---
SoundBank_34:
                dw      $624F, $631C, $632F, $634C  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $5C, $62, $5C, $62, $5E, $62, $6C, $62, $7A, $62, $88, $62, $00, $00, $80
                db      $82, $03, $00, $00, $01, $00, $96, $62, $00, $20, $01, $00, $0F, $80, $20, $03
                db      $00, $00, $01, $00, $9D, $62, $00, $20, $00, $00, $0F, $80, $21, $03, $00, $00
                db      $01, $00, $C7, $62, $00, $20, $00, $00, $0F, $80, $22, $03, $00, $00, $01, $00
                db      $F1, $62, $00, $20, $00, $00, $0F, $96, $8E, $93, $01, $19, $C8, $84, $8D, $31
                db      $25, $50, $8E, $87, $02, $25, $50, $82, $0B, $25, $05, $82, $0A, $25, $05, $82
                db      $09, $25, $05, $82, $08, $25, $05, $82, $07, $25, $05, $82, $06, $25, $05, $82
                db      $05, $25, $05, $82, $04, $25, $05, $84, $8D, $34, $28, $50, $8E, $87, $02, $28
                db      $50, $82, $0B, $28, $05, $82, $0A, $28, $05, $82, $09, $28, $05, $82, $08, $28
                db      $05, $82, $07, $28, $05, $82, $06, $28, $05, $82, $05, $28, $05, $82, $04, $28
                db      $05, $84, $94, $8D, $37, $2B, $50, $8E, $87, $02, $2B, $50, $82, $0B, $2B, $05
                db      $82, $0A, $2B, $05, $82, $09, $2B, $05, $82, $08, $2B, $05, $82, $07, $2B, $05
                db      $82, $06, $2B, $05, $82, $05, $2B, $05, $82, $04, $2B, $05, $84, $1E, $63, $FF
                db      $FF, $EE, $DD, $CC, $BB, $AA, $99, $88, $77, $66, $55, $44, $33, $22, $11, $02
                db      $33, $63, $40, $63, $00, $02, $04, $06, $08, $0A, $0C, $0A, $08, $06, $04, $02
                db      $FD, $FE, $CB, $98, $65, $32, $11, $23, $56, $89, $BC, $EF, $00, $4E, $63, $B0
                db      $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C
                db      $00, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C
                db      $06, $70, $01, $78, $01, $74, $04, $7C, $0D, $80, $A3, $88, $A3, $84, $61, $8C
                db      $31, $02, $FF
; --- SoundBank_35 (Bank ID $35, $6382..$679F, 1054 bytes) ---
SoundBank_35:
                dw      $638A, $644F, $644F, $644F  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $97, $63, $97, $63, $99, $63, $A7, $63, $A7, $63, $A7, $63, $00, $00, $80
                db      $82, $09, $00, $00, $01, $00, $A9, $63, $00, $20, $01, $00, $0F, $00, $00, $93
                db      $01, $19, $01, $1C, $01, $1F, $01, $1C, $01, $8C, $00, $05, $A9, $63, $93, $02
                db      $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $03, $19, $01, $1C, $01, $1F, $01
                db      $1C, $01, $93, $04, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $05, $19, $01
                db      $1C, $01, $1F, $01, $1C, $01, $93, $06, $19, $01, $1C, $01, $1F, $01, $1C, $01
                db      $93, $07, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $08, $19, $01, $1C, $01
                db      $1F, $01, $1C, $01, $93, $09, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $0A
                db      $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $0B, $19, $01, $1C, $01, $1F, $01
                db      $1C, $01, $93, $0C, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $0D, $19, $01
                db      $1C, $01, $1F, $01, $1C, $01, $93, $0E, $19, $01, $1C, $01, $1F, $01, $1C, $01
                db      $93, $0F, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $10, $19, $01, $1C, $01
                db      $1F, $01, $1C, $01, $84, $6F, $64, $A2, $64, $D5, $64, $08, $65, $3B, $65, $6E
                db      $65, $A1, $65, $D4, $65, $07, $66, $3A, $66, $6D, $66, $A0, $66, $D3, $66, $06
                db      $67, $39, $67, $6C, $67, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40
                db      $45, $48, $00, $44, $16, $4C, $00, $50, $12, $58, $14, $54, $14, $5C, $0F, $60
                db      $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80
                db      $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15
                db      $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $03, $50, $12, $58, $14, $54, $14
                db      $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04
                db      $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38
                db      $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $06, $50, $12, $58
                db      $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78
                db      $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33
                db      $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $09
                db      $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06
                db      $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31
                db      $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44
                db      $16, $4C, $0C, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64
                db      $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84
                db      $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45
                db      $48, $00, $44, $16, $4C, $10, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08
                db      $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3
                db      $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C
                db      $10, $40, $45, $48, $00, $44, $16, $4C, $13, $50, $12, $58, $14, $54, $14, $5C
                db      $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C
                db      $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10
                db      $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $16, $50, $12, $58, $14
                db      $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01
                db      $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30
                db      $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $19, $50
                db      $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70
                db      $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02
                db      $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16
                db      $4C, $1C, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B
                db      $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61
                db      $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48
                db      $00, $44, $16, $4C, $20, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68
                db      $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88
                db      $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10
                db      $40, $45, $48, $00, $44, $16, $4C, $23, $50, $12, $58, $14, $54, $14, $5C, $0F
                db      $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00
                db      $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34
                db      $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $26, $50, $12, $58, $14, $54
                db      $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74
                db      $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13
                db      $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $29, $50, $12
                db      $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01
                db      $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0
                db      $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C
                db      $2C, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C
                db      $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C
                db      $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00
                db      $44, $16, $4C, $30, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07
                db      $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3
                db      $84, $61, $8C, $31, $02, $FF
; --- SoundBank_36 (Bank ID $36, $67A0..$6B3C, 925 bytes) ---
SoundBank_36:
                dw      $67A8, $688B, $688B, $688B  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $B5, $67, $B5, $67, $B7, $67, $C5, $67, $C5, $67, $C5, $67, $00, $00, $80
                db      $82, $09, $00, $00, $01, $00, $C7, $67, $00, $20, $01, $00, $0F, $00, $00, $93
                db      $0D, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $0C, $19, $01, $1C, $01, $1F
                db      $01, $1C, $01, $93, $0B, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $0A, $19
                db      $01, $1C, $01, $1F, $01, $1C, $01, $93, $09, $19, $01, $1C, $01, $1F, $01, $1C
                db      $01, $93, $08, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $07, $19, $01, $1C
                db      $01, $1F, $01, $1C, $01, $93, $06, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93
                db      $05, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $04, $19, $01, $1C, $01, $1F
                db      $01, $1C, $01, $93, $03, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $02, $19
                db      $01, $1C, $01, $1F, $01, $1C, $01, $93, $01, $19, $01, $1C, $01, $1F, $01, $1C
                db      $01, $8C, $00, $03, $3F, $68, $93, $02, $19, $01, $1C, $01, $1F, $01, $1C, $01
                db      $93, $03, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $04, $19, $01, $1C, $01
                db      $1F, $01, $1C, $01, $93, $06, $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $08
                db      $19, $01, $1C, $01, $1F, $01, $1C, $01, $93, $0A, $19, $01, $1C, $01, $1F, $01
                db      $1C, $01, $84, $A5, $68, $D8, $68, $0B, $69, $3E, $69, $71, $69, $A4, $69, $D7
                db      $69, $0A, $6A, $3D, $6A, $70, $6A, $A3, $6A, $D6, $6A, $09, $6B, $B0, $33, $30
                db      $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $00, $50
                db      $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70
                db      $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02
                db      $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16
                db      $4C, $03, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B
                db      $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61
                db      $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48
                db      $00, $44, $16, $4C, $06, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68
                db      $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88
                db      $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10
                db      $40, $45, $48, $00, $44, $16, $4C, $09, $50, $12, $58, $14, $54, $14, $5C, $0F
                db      $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00
                db      $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34
                db      $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $0C, $50, $12, $58, $14, $54
                db      $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74
                db      $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13
                db      $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $10, $50, $12
                db      $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01
                db      $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0
                db      $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C
                db      $13, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C
                db      $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C
                db      $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00
                db      $44, $16, $4C, $16, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07
                db      $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3
                db      $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40
                db      $45, $48, $00, $44, $16, $4C, $19, $50, $12, $58, $14, $54, $14, $5C, $0F, $60
                db      $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80
                db      $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38, $10, $34, $15
                db      $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $1C, $50, $12, $58, $14, $54, $14
                db      $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78, $01, $74, $04
                db      $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33, $30, $13, $38
                db      $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $20, $50, $12, $58
                db      $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01, $78
                db      $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0, $33
                db      $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $23
                db      $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06
                db      $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31
                db      $02, $B0, $33, $30, $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44
                db      $16, $4C, $26, $50, $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64
                db      $0B, $6C, $06, $70, $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84
                db      $61, $8C, $31, $02, $FF
; --- SoundBank_37 (Bank ID $37, $6B3D..$6DE6, 682 bytes) ---
SoundBank_37:
                dw      $6B45, $6BCE, $6C21, $6C3E  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $52, $6B, $52, $6B, $54, $6B, $62, $6B, $70, $6B, $7E, $6B, $00, $00, $80
                db      $82, $1D, $00, $00, $01, $00, $8C, $6B, $0C, $20, $00, $00, $0F, $80, $20, $1D
                db      $00, $00, $01, $00, $B5, $6B, $0C, $20, $02, $00, $0A, $80, $21, $1D, $00, $00
                db      $01, $00, $BD, $6B, $0C, $20, $02, $00, $0A, $80, $22, $1D, $00, $00, $01, $00
                db      $C5, $6B, $0C, $20, $02, $00, $0A, $96, $8E, $93, $01, $25, $01, $22, $01, $1F
                db      $01, $1C, $01, $93, $02, $1C, $01, $93, $03, $1C, $01, $93, $04, $1C, $01, $93
                db      $05, $1C, $01, $93, $06, $1C, $01, $93, $07, $1C, $01, $93, $08, $1C, $01, $84
                db      $8E, $19, $05, $86, $01, $19, $06, $84, $8E, $16, $05, $86, $01, $16, $06, $84
                db      $8E, $94, $13, $05, $86, $01, $13, $06, $84, $D0, $6B, $FF, $FF, $FF, $FF, $FF
                db      $FF, $FF, $FF, $EE, $EE, $EE, $EE, $EE, $EE, $EE, $EE, $DD, $DD, $DD, $DD, $DD
                db      $DD, $DD, $DD, $CC, $CC, $CC, $CC, $CC, $CC, $CC, $CC, $BB, $BB, $BB, $BB, $BB
                db      $BB, $BB, $BB, $AA, $AA, $AA, $AA, $AA, $AA, $AA, $AA, $99, $99, $99, $99, $99
                db      $99, $99, $99, $88, $88, $88, $88, $88, $88, $88, $88, $77, $77, $77, $77, $77
                db      $77, $77, $77, $66, $66, $66, $66, $66, $66, $66, $66, $02, $25, $6C, $32, $6C
                db      $00, $02, $04, $06, $08, $0A, $0C, $0A, $08, $06, $04, $02, $FD, $FE, $CB, $98
                db      $65, $32, $11, $23, $56, $89, $BC, $EF, $00, $4E, $6C, $81, $6C, $B4, $6C, $E7
                db      $6C, $1A, $6D, $4D, $6D, $80, $6D, $B3, $6D, $B0, $39, $30, $08, $38, $02, $34
                db      $01, $3C, $02, $40, $0C, $48, $00, $44, $31, $4C, $00, $50, $9F, $58, $9F, $54
                db      $1C, $5C, $53, $60, $0D, $68, $04, $64, $08, $6C, $09, $70, $10, $78, $08, $74
                db      $09, $7C, $00, $80, $22, $88, $D2, $84, $E2, $8C, $F2, $02, $B0, $39, $30, $08
                db      $38, $02, $34, $01, $3C, $02, $40, $0C, $48, $00, $44, $31, $4C, $03, $50, $9F
                db      $58, $9F, $54, $1C, $5C, $53, $60, $0D, $68, $04, $64, $08, $6C, $09, $70, $10
                db      $78, $08, $74, $09, $7C, $00, $80, $22, $88, $D2, $84, $E2, $8C, $F2, $02, $B0
                db      $39, $30, $08, $38, $02, $34, $01, $3C, $02, $40, $0C, $48, $00, $44, $31, $4C
                db      $06, $50, $9F, $58, $9F, $54, $1C, $5C, $53, $60, $0D, $68, $04, $64, $08, $6C
                db      $09, $70, $10, $78, $08, $74, $09, $7C, $00, $80, $22, $88, $D2, $84, $E2, $8C
                db      $F2, $02, $B0, $39, $30, $08, $38, $02, $34, $01, $3C, $02, $40, $0C, $48, $00
                db      $44, $31, $4C, $09, $50, $9F, $58, $9F, $54, $1C, $5C, $53, $60, $0D, $68, $04
                db      $64, $08, $6C, $09, $70, $10, $78, $08, $74, $09, $7C, $00, $80, $22, $88, $D2
                db      $84, $E2, $8C, $F2, $02, $B0, $39, $30, $08, $38, $02, $34, $01, $3C, $02, $40
                db      $0C, $48, $00, $44, $31, $4C, $0C, $50, $9F, $58, $9F, $54, $1C, $5C, $53, $60
                db      $0D, $68, $04, $64, $08, $6C, $09, $70, $10, $78, $08, $74, $09, $7C, $00, $80
                db      $22, $88, $D2, $84, $E2, $8C, $F2, $02, $B0, $39, $30, $08, $38, $02, $34, $01
                db      $3C, $02, $40, $0C, $48, $00, $44, $31, $4C, $0F, $50, $9F, $58, $9F, $54, $1C
                db      $5C, $53, $60, $0D, $68, $04, $64, $08, $6C, $09, $70, $10, $78, $08, $74, $09
                db      $7C, $00, $80, $22, $88, $D2, $84, $E2, $8C, $F2, $02, $B0, $39, $30, $08, $38
                db      $02, $34, $01, $3C, $02, $40, $0C, $48, $00, $44, $31, $4C, $12, $50, $9F, $58
                db      $9F, $54, $1C, $5C, $53, $60, $0D, $68, $04, $64, $08, $6C, $09, $70, $10, $78
                db      $08, $74, $09, $7C, $00, $80, $22, $88, $D2, $84, $E2, $8C, $F2, $02, $B0, $39
                db      $30, $08, $38, $02, $34, $01, $3C, $02, $40, $0C, $48, $00, $44, $31, $4C, $15
                db      $50, $9F, $58, $9F, $54, $1C, $5C, $53, $60, $0D, $68, $04, $64, $08, $6C, $09
                db      $70, $10, $78, $08, $74, $09, $7C, $00, $80, $22, $88, $D2, $84, $E2, $8C, $F2
                db      $02, $FF
; --- SoundBank_3B (Bank ID $3B, $6DE7..$6E68, 130 bytes) ---
SoundBank_3B:
                dw      $6DEF, $6E24, $6E24, $6E33  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $FC, $6D, $FC, $6D, $FE, $6D, $0C, $6E, $0C, $6E, $0C, $6E, $00, $00, $80
                db      $82, $09, $00, $00, $01, $00, $0E, $6E, $20, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $19, $01, $1A, $01, $18, $01, $1B, $01, $19, $01, $1C, $01, $8C
                db      $00, $03, $0E, $6E, $84, $26, $6E, $00, $02, $04, $06, $08, $0A, $0C, $0A, $08
                db      $06, $04, $02, $FD, $35, $6E, $B0, $3A, $30, $1F, $38, $13, $34, $75, $3C, $7E
                db      $40, $20, $48, $20, $44, $20, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F
                db      $60, $1F, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00
                db      $80, $03, $88, $06, $84, $04, $8C, $06, $02, $FF
; --- SoundBank_3C (Bank ID $3C, $6E69..$6F42, 218 bytes) ---
SoundBank_3C:
                dw      $6E71, $6EE1, $6F34, $6F42  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $7E, $6E, $7E, $6E, $7E, $6E, $80, $6E, $8E, $6E, $9C, $6E, $00, $00, $80
                db      $20, $09, $00, $00, $01, $00, $AA, $6E, $2C, $20, $01, $01, $0F, $80, $21, $09
                db      $00, $00, $01, $00, $BC, $6E, $2F, $20, $01, $01, $0F, $80, $22, $09, $00, $00
                db      $01, $00, $CE, $6E, $32, $20, $01, $01, $0F, $19, $01, $1A, $01, $18, $01, $1B
                db      $01, $19, $01, $1C, $01, $8C, $00, $03, $AA, $6E, $84, $19, $01, $1A, $01, $18
                db      $01, $1B, $01, $19, $01, $1C, $01, $8C, $00, $03, $BC, $6E, $84, $94, $19, $01
                db      $1A, $01, $18, $01, $1B, $01, $19, $01, $1C, $01, $8C, $00, $03, $CE, $6E, $84
                db      $E3, $6E, $FF, $FF, $FF, $FF, $FF, $FF, $FF, $FF, $EE, $EE, $EE, $EE, $EE, $EE
                db      $EE, $EE, $DD, $DD, $DD, $DD, $DD, $DD, $DD, $DD, $CC, $CC, $CC, $CC, $CC, $CC
                db      $CC, $CC, $BB, $BB, $BB, $BB, $BB, $BB, $BB, $BB, $AA, $AA, $AA, $AA, $AA, $AA
                db      $AA, $AA, $99, $99, $99, $99, $99, $99, $99, $99, $88, $88, $88, $88, $88, $88
                db      $88, $88, $77, $77, $77, $77, $77, $77, $77, $77, $66, $66, $66, $66, $66, $66
                db      $66, $66, $02, $36, $6F, $FE, $CB, $98, $65, $32, $11, $23, $56, $89, $BC, $EF
                db      $00, $FF
; --- SoundBank_3D (Bank ID $3D, $6F43..$6FA7, 101 bytes) ---
SoundBank_3D:
                dw      $6F4B, $6F72, $6F72, $6F72  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $58, $6F, $58, $6F, $5A, $6F, $68, $6F, $68, $6F, $68, $6F, $00, $00, $80
                db      $82, $07, $00, $00, $01, $00, $6A, $6F, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $30, $2F, $60, $84, $74, $6F, $B0, $34, $30, $16, $38, $7E, $34
                db      $75, $3C, $7E, $40, $20, $48, $00, $44, $20, $4C, $00, $50, $1F, $58, $1F, $54
                db      $1F, $5C, $1F, $60, $1F, $68, $07, $64, $1F, $6C, $07, $70, $00, $78, $10, $74
                db      $00, $7C, $10, $80, $03, $88, $1F, $84, $04, $8C, $1F, $02, $FF
; --- SoundBank_3E (Bank ID $3E, $6FA8..$7016, 111 bytes) ---
SoundBank_3E:
                dw      $6FB0, $6FD6, $6FD6, $6FE1  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $BD, $6F, $BD, $6F, $BF, $6F, $CD, $6F, $CD, $6F, $CD, $6F, $00, $00, $80
                db      $82, $07, $00, $00, $01, $00, $CF, $6F, $00, $20, $01, $00, $0F, $00, $00, $8E
                db      $96, $93, $01, $30, $60, $84, $D8, $6F, $00, $10, $20, $30, $40, $30, $20, $10
                db      $FD, $E3, $6F, $B0, $34, $30, $16, $38, $7E, $34, $75, $3C, $7E, $40, $20, $48
                db      $00, $44, $20, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $1F, $68
                db      $07, $64, $1F, $6C, $07, $70, $00, $78, $10, $74, $00, $7C, $10, $80, $03, $88
                db      $1F, $84, $04, $8C, $1F, $02, $FF
; --- SoundBank_3F (Bank ID $3F, $7017..$7095, 127 bytes) ---
SoundBank_3F:
                dw      $701F, $7060, $7060, $7060  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $2C, $70, $2C, $70, $2E, $70, $3C, $70, $3C, $70, $3C, $70, $00, $00, $80
                db      $82, $02, $00, $00, $01, $00, $3E, $70, $0C, $20, $00, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $30, $01, $31, $01, $32, $01, $33, $01, $34, $01, $35, $01, $36
                db      $01, $37, $01, $38, $01, $39, $01, $3A, $01, $3C, $01, $8C, $00, $02, $42, $70
                db      $84, $62, $70, $B0, $39, $30, $70, $38, $13, $34, $75, $3C, $7E, $40, $15, $48
                db      $10, $44, $20, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $1F, $68
                db      $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $03, $88
                db      $06, $84, $04, $8C, $06, $02, $FF
; --- SoundBank_40 (Bank ID $40, $7096..$7108, 115 bytes) ---
SoundBank_40:
                dw      $709E, $70C4, $70C4, $70D3  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $AB, $70, $AB, $70, $AD, $70, $BB, $70, $BB, $70, $BB, $70, $00, $00, $80
                db      $82, $04, $00, $00, $01, $00, $BD, $70, $48, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $01, $25, $84, $C6, $70, $00, $08, $10, $18, $20, $28, $30, $28
                db      $20, $18, $10, $08, $FD, $D5, $70, $B0, $24, $30, $02, $38, $71, $34, $72, $3C
                db      $11, $40, $24, $48, $05, $44, $1E, $4C, $05, $50, $1A, $58, $9C, $54, $95, $5C
                db      $98, $60, $04, $68, $07, $64, $0E, $6C, $07, $70, $01, $78, $07, $74, $00, $7C
                db      $07, $80, $41, $88, $1F, $84, $20, $8C, $2F, $02, $FF
; --- SoundBank_41 (Bank ID $41, $7109..$71B4, 172 bytes) ---
SoundBank_41:
                dw      $7111, $713B, $713B, $714A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $1E, $71, $1E, $71, $20, $71, $2E, $71, $2E, $71, $2E, $71, $00, $00, $80
                db      $82, $03, $00, $00, $01, $00, $30, $71, $00, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $00, $04, $93, $02, $30, $55, $84, $3D, $71, $00, $08, $10, $18
                db      $20, $28, $30, $28, $20, $18, $10, $08, $FD, $4E, $71, $81, $71, $B0, $3C, $30
                db      $12, $38, $12, $34, $73, $3C, $73, $40, $25, $48, $7F, $44, $1B, $4C, $7F, $50
                db      $0A, $58, $0A, $54, $0A, $5C, $0A, $60, $07, $68, $08, $64, $07, $6C, $08, $70
                db      $00, $78, $0D, $74, $00, $7C, $0D, $80, $15, $88, $1F, $84, $15, $8C, $1F, $02
                db      $B0, $3C, $30, $12, $38, $12, $34, $73, $3C, $73, $40, $25, $48, $05, $44, $1B
                db      $4C, $05, $50, $0A, $58, $0A, $54, $0A, $5C, $0A, $60, $07, $68, $08, $64, $07
                db      $6C, $08, $70, $00, $78, $0D, $74, $00, $7C, $0D, $80, $15, $88, $1F, $84, $15
                db      $8C, $1F, $02, $FF
; --- SoundBank_42 (Bank ID $42, $71B5..$7235, 129 bytes) ---
SoundBank_42:
                dw      $71BD, $71E3, $71E3, $7200  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $CA, $71, $CA, $71, $CC, $71, $DA, $71, $DA, $71, $DA, $71, $00, $00, $80
                db      $82, $02, $00, $00, $01, $00, $DC, $71, $04, $20, $01, $00, $0F, $00, $00, $96
                db      $8E, $93, $01, $01, $50, $84, $E5, $71, $00, $10, $18, $20, $28, $30, $38, $40
                db      $48, $50, $58, $60, $68, $70, $68, $60, $58, $50, $48, $40, $38, $30, $28, $20
                db      $18, $10, $FD, $02, $72, $B0, $3C, $30, $72, $38, $73, $34, $72, $3C, $73, $40
                db      $1E, $48, $00, $44, $12, $4C, $00, $50, $1F, $58, $0C, $54, $1F, $5C, $0C, $60
                db      $07, $68, $1F, $64, $07, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80
                db      $15, $88, $05, $84, $15, $8C, $05, $02, $FF
; --- SoundBank_43 (Bank ID $43, $7236..$7383, 334 bytes) ---
SoundBank_43:
                dw      $723E, $727A, $727A, $727A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $4B, $72, $4B, $72, $4D, $72, $5B, $72, $5B, $72, $5B, $72, $00, $00, $80
                db      $82, $20, $00, $00, $01, $00, $5D, $72, $24, $20, $00, $00, $0F, $00, $00, $96
                db      $8D, $93, $01, $10, $30, $03, $93, $02, $10, $30, $03, $93, $03, $10, $30, $03
                db      $93, $04, $10, $30, $03, $93, $05, $10, $30, $03, $8E, $84, $84, $72, $B7, $72
                db      $EA, $72, $1D, $73, $50, $73, $B0, $3C, $30, $12, $38, $12, $34, $73, $3C, $73
                db      $40, $25, $48, $00, $44, $1B, $4C, $00, $50, $1F, $58, $0C, $54, $1F, $5C, $0C
                db      $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00
                db      $80, $15, $88, $05, $84, $15, $8C, $05, $02, $B0, $3C, $30, $12, $38, $12, $34
                db      $73, $3C, $73, $40, $25, $48, $06, $44, $1B, $4C, $06, $50, $1F, $58, $0C, $54
                db      $1F, $5C, $0C, $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00, $78, $00, $74
                db      $00, $7C, $00, $80, $15, $88, $05, $84, $15, $8C, $05, $02, $B0, $3C, $30, $12
                db      $38, $12, $34, $73, $3C, $73, $40, $25, $48, $0C, $44, $1B, $4C, $0C, $50, $1F
                db      $58, $0C, $54, $1F, $5C, $0C, $60, $07, $68, $1F, $64, $07, $6C, $1F, $70, $00
                db      $78, $00, $74, $00, $7C, $00, $80, $15, $88, $05, $84, $15, $8C, $05, $02, $B0
                db      $3C, $30, $12, $38, $12, $34, $73, $3C, $73, $40, $25, $48, $12, $44, $1B, $4C
                db      $12, $50, $1F, $58, $0C, $54, $1F, $5C, $0C, $60, $07, $68, $1F, $64, $07, $6C
                db      $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $15, $88, $05, $84, $15, $8C
                db      $05, $02, $B0, $3C, $30, $12, $38, $12, $34, $73, $3C, $73, $40, $25, $48, $1B
                db      $44, $1B, $4C, $1B, $50, $1F, $58, $0C, $54, $1F, $5C, $0C, $60, $07, $68, $1F
                db      $64, $07, $6C, $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $15, $88, $0F
                db      $84, $15, $8C, $0F, $02, $FF
; --- SoundBank_44 (Bank ID $44, $7384..$746E, 235 bytes) ---
SoundBank_44:
                dw      $738C, $73CF, $73CF, $73CF  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $99, $73, $99, $73, $9B, $73, $A9, $73, $A9, $73, $A9, $73, $00, $00, $80
                db      $82, $04, $00, $00, $01, $00, $AB, $73, $24, $20, $00, $00, $0F, $00, $00, $93
                db      $03, $14, $01, $00, $01, $0F, $01, $00, $01, $18, $01, $00, $01, $14, $01, $00
                db      $01, $0D, $01, $00, $01, $16, $01, $00, $01, $11, $01, $00, $01, $8C, $00, $03
                db      $AB, $73, $84, $D5, $73, $08, $74, $3B, $74, $B0, $22, $30, $1F, $38, $13, $34
                db      $75, $3C, $7E, $40, $40, $48, $38, $44, $29, $4C, $00, $50, $1F, $58, $1F, $54
                db      $1F, $5C, $1F, $60, $1F, $68, $1F, $64, $1F, $6C, $1F, $70, $00, $78, $00, $74
                db      $00, $7C, $00, $80, $03, $88, $06, $84, $04, $8C, $06, $02, $B0, $33, $30, $13
                db      $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $00, $50, $12
                db      $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01
                db      $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $B0
                db      $04, $30, $06, $38, $31, $34, $0D, $3C, $05, $40, $17, $48, $00, $44, $12, $4C
                db      $01, $50, $1C, $58, $4E, $54, $5C, $5C, $4D, $60, $08, $68, $04, $64, $07, $6C
                db      $09, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $13, $88, $52, $84, $10, $8C
                db      $32, $02, $FF
; --- SoundBank_45 (Bank ID $45, $746F..$74D4, 102 bytes) ---
SoundBank_45:
                dw      $7477, $749F, $749F, $749F  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $84, $74, $84, $74, $86, $74, $94, $74, $94, $74, $94, $74, $00, $00, $80
                db      $82, $0B, $00, $00, $01, $00, $96, $74, $00, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $01, $48, $14, $8E, $84, $A1, $74, $B0, $3D, $30, $02, $38, $01
                db      $34, $01, $3C, $01, $40, $23, $48, $04, $44, $04, $4C, $04, $50, $1F, $58, $1F
                db      $54, $1F, $5C, $1F, $60, $0D, $68, $08, $64, $08, $6C, $08, $70, $00, $78, $0A
                db      $74, $0A, $7C, $0A, $80, $4A, $88, $1D, $84, $1D, $8C, $1D, $02, $FF
; --- SoundBank_46 (Bank ID $46, $74D5..$755F, 139 bytes) ---
SoundBank_46:
                dw      $74DD, $752A, $752A, $752A  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $EA, $74, $EA, $74, $EC, $74, $FA, $74, $FA, $74, $FA, $74, $00, $00, $80
                db      $82, $08, $00, $00, $01, $00, $FC, $74, $48, $20, $00, $00, $0F, $00, $00, $8E
                db      $93, $01, $95, $08, $09, $0A, $0B, $01, $03, $04, $05, $06, $01, $06, $07, $08
                db      $09, $01, $08, $09, $0A, $0B, $01, $01, $02, $03, $04, $01, $04, $05, $06, $07
                db      $01, $05, $06, $07, $08, $01, $8C, $00, $03, $00, $75, $96, $84, $2C, $75, $B0
                db      $00, $30, $1F, $38, $0A, $34, $01, $3C, $02, $40, $5F, $48, $2E, $44, $2A, $4C
                db      $00, $50, $1F, $58, $1F, $54, $1F, $5C, $0D, $60, $1F, $68, $1F, $64, $1F, $6C
                db      $1F, $70, $00, $78, $00, $74, $00, $7C, $00, $80, $09, $88, $09, $84, $03, $8C
                db      $08, $02, $FF
; --- SoundBank_47 (Bank ID $47, $7560..$7611, 178 bytes) ---
SoundBank_47:
                dw      $7568, $7598, $7598, $75A7  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $75, $75, $75, $75, $77, $75, $85, $75, $85, $75, $85, $75, $00, $00, $80
                db      $82, $01, $00, $00, $01, $00, $87, $75, $20, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $01, $24, $20, $8E, $93, $02, $87, $01, $24, $80, $00, $0A, $84
                db      $9A, $75, $00, $08, $10, $18, $20, $28, $30, $28, $20, $18, $10, $08, $FD, $AB
                db      $75, $DE, $75, $B0, $24, $30, $02, $38, $71, $34, $72, $3C, $11, $40, $24, $48
                db      $00, $44, $1E, $4C, $00, $50, $1A, $58, $1F, $54, $95, $5C, $1F, $60, $04, $68
                db      $0A, $64, $0E, $6C, $0A, $70, $01, $78, $10, $74, $00, $7C, $10, $80, $41, $88
                db      $1F, $84, $20, $8C, $1F, $02, $B0, $24, $30, $02, $38, $71, $34, $72, $3C, $11
                db      $40, $24, $48, $0A, $44, $1E, $4C, $0A, $50, $1A, $58, $1F, $54, $95, $5C, $1F
                db      $60, $04, $68, $0A, $64, $0E, $6C, $0A, $70, $01, $78, $10, $74, $00, $7C, $10
                db      $80, $41, $88, $1F, $84, $20, $8C, $1F, $02, $FF
; --- SoundBank_48 (Bank ID $48, $7612..$776A, 345 bytes) ---
SoundBank_48:
                dw      $761A, $7735, $7735, $7735  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $27, $76, $27, $76, $27, $76, $29, $76, $37, $76, $45, $76, $00, $00, $80
                db      $20, $01, $00, $00, $01, $00, $53, $76, $00, $20, $00, $00, $0F, $80, $21, $01
                db      $00, $00, $01, $00, $9E, $76, $00, $20, $00, $00, $0F, $80, $22, $01, $00, $00
                db      $01, $00, $E9, $76, $00, $20, $00, $00, $0F, $8D, $82, $04, $1C, $1E, $0D, $82
                db      $05, $1E, $20, $0A, $82, $06, $20, $22, $07, $82, $07, $22, $24, $05, $82, $08
                db      $24, $26, $04, $82, $09, $26, $28, $03, $82, $0A, $28, $2A, $02, $82, $0B, $2A
                db      $2C, $02, $82, $0C, $2C, $2E, $02, $82, $0D, $2E, $30, $02, $82, $0E, $30, $32
                db      $01, $82, $0F, $32, $34, $01, $82, $0F, $34, $36, $04, $82, $0F, $36, $38, $0C
                db      $8E, $00, $20, $84, $8D, $82, $04, $1F, $21, $0D, $82, $05, $21, $23, $0A, $82
                db      $06, $23, $25, $07, $82, $07, $25, $27, $05, $82, $08, $27, $29, $04, $82, $09
                db      $29, $2B, $03, $82, $0A, $2B, $2D, $02, $82, $0B, $2D, $2F, $02, $82, $0C, $2F
                db      $31, $02, $82, $0D, $31, $33, $02, $82, $0E, $33, $35, $01, $82, $0F, $35, $37
                db      $01, $82, $0F, $37, $39, $04, $82, $0F, $39, $3B, $0C, $8E, $00, $20, $84, $94
                db      $8D, $82, $04, $2E, $30, $0D, $82, $05, $30, $32, $0A, $82, $06, $32, $34, $07
                db      $82, $07, $34, $36, $05, $82, $08, $36, $38, $04, $82, $09, $38, $3A, $03, $82
                db      $0A, $3A, $3C, $02, $82, $0B, $3C, $3E, $02, $82, $0C, $3E, $40, $02, $82, $0D
                db      $40, $42, $02, $82, $0E, $42, $44, $01, $82, $0F, $44, $46, $01, $82, $0F, $46
                db      $48, $04, $82, $0F, $48, $4A, $0C, $8E, $00, $20, $84, $37, $77, $B0, $33, $30
                db      $13, $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $00, $50
                db      $12, $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70
                db      $01, $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02
                db      $FF
; --- SoundBank_49 (Bank ID $49, $776B..$78C2, 344 bytes) ---
SoundBank_49:
                dw      $7773, $788D, $788D, $788D  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $80, $77, $80, $77, $80, $77, $82, $77, $90, $77, $9E, $77, $00, $00, $80
                db      $20, $01, $00, $00, $01, $00, $AC, $77, $00, $20, $00, $00, $0F, $80, $21, $01
                db      $00, $00, $01, $00, $F7, $77, $00, $20, $00, $00, $0F, $80, $22, $01, $00, $00
                db      $01, $00, $42, $78, $00, $20, $00, $00, $0F, $8D, $82, $0F, $38, $36, $0D, $82
                db      $0E, $36, $34, $0A, $82, $0D, $34, $32, $07, $82, $0C, $32, $30, $05, $82, $0B
                db      $30, $2E, $04, $82, $0A, $2E, $2C, $03, $82, $09, $2C, $2A, $02, $82, $08, $2A
                db      $28, $02, $82, $07, $28, $26, $02, $82, $06, $26, $24, $02, $82, $05, $24, $22
                db      $01, $82, $04, $22, $20, $01, $82, $03, $20, $1E, $04, $82, $02, $1E, $1C, $0C
                db      $8E, $00, $20, $84, $8D, $82, $0F, $3B, $39, $0D, $82, $0E, $39, $37, $0A, $82
                db      $0D, $37, $35, $07, $82, $0C, $35, $33, $05, $82, $0B, $33, $31, $04, $82, $0A
                db      $31, $2F, $03, $82, $09, $2F, $2D, $02, $82, $08, $2D, $2B, $02, $82, $07, $2B
                db      $29, $02, $82, $06, $29, $27, $02, $82, $05, $27, $25, $01, $82, $04, $25, $23
                db      $01, $82, $03, $23, $21, $04, $82, $02, $21, $1F, $0C, $8E, $00, $20, $84, $8D
                db      $82, $0F, $4A, $48, $0D, $82, $0E, $48, $46, $0A, $82, $0D, $46, $44, $07, $82
                db      $0C, $44, $42, $05, $82, $0B, $42, $40, $04, $82, $0A, $40, $3E, $03, $82, $09
                db      $3E, $3C, $02, $82, $08, $3C, $3A, $02, $82, $07, $3A, $38, $02, $82, $06, $38
                db      $36, $02, $82, $05, $36, $34, $01, $82, $04, $34, $32, $01, $82, $03, $32, $30
                db      $04, $82, $02, $30, $2E, $0C, $8E, $00, $20, $84, $8F, $78, $B0, $33, $30, $13
                db      $38, $10, $34, $15, $3C, $10, $40, $45, $48, $00, $44, $16, $4C, $00, $50, $12
                db      $58, $14, $54, $14, $5C, $0F, $60, $08, $68, $07, $64, $0B, $6C, $06, $70, $01
                db      $78, $01, $74, $04, $7C, $00, $80, $A3, $88, $A3, $84, $61, $8C, $31, $02, $FF
; --- SoundBank_4A (Bank ID $4A, $78C3..$79D4, 274 bytes) ---
SoundBank_4A:
                dw      $78CB, $7934, $7991, $799F  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $D8, $78, $D8, $78, $DA, $78, $E8, $78, $F6, $78, $04, $79, $00, $00, $80
                db      $82, $01, $00, $00, $01, $00, $12, $79, $DC, $20, $00, $00, $0F, $80, $20, $01
                db      $00, $00, $01, $00, $1D, $79, $E8, $20, $00, $00, $0D, $80, $21, $01, $00, $00
                db      $01, $00, $1D, $79, $EC, $20, $00, $00, $0D, $80, $22, $01, $00, $00, $01, $00
                db      $21, $79, $EF, $20, $00, $00, $0D, $96, $93, $01, $8D, $30, $2A, $B0, $8E, $00
                db      $A0, $84, $88, $26, $79, $84, $94, $88, $26, $79, $84, $8D, $30, $2A, $AA, $8E
                db      $86, $01, $86, $01, $87, $01, $2A, $F0, $89, $36, $79, $FF, $FF, $FF, $FF, $FF
                db      $FF, $EE, $EE, $EE, $EE, $EE, $EE, $DD, $DD, $DD, $DD, $DD, $DD, $CC, $CC, $CC
                db      $CC, $CC, $CC, $BB, $BB, $BB, $BB, $BB, $BB, $AA, $AA, $AA, $AA, $AA, $AA, $99
                db      $99, $99, $99, $99, $99, $88, $88, $88, $88, $88, $88, $77, $77, $77, $77, $77
                db      $77, $66, $66, $66, $66, $66, $66, $55, $55, $55, $55, $55, $55, $44, $44, $44
                db      $44, $44, $44, $33, $33, $33, $33, $33, $33, $22, $22, $22, $22, $22, $22, $11
                db      $11, $11, $11, $11, $11, $02, $08, $08, $08, $08, $08, $08, $08, $08, $08, $08
                db      $08, $08, $00, $FE, $A1, $79, $B0, $25, $30, $04, $38, $04, $34, $1A, $3C, $71
                db      $40, $11, $48, $0A, $44, $06, $4C, $06, $50, $1D, $58, $1D, $54, $5B, $5C, $5E
                db      $60, $02, $68, $0F, $64, $0F, $6C, $02, $70, $01, $78, $03, $74, $00, $7C, $03
                db      $80, $22, $88, $16, $84, $16, $8C, $16, $02, $FF
; --- SoundBank_4B (Bank ID $4B, $79D5..$7A3C, 104 bytes) ---
SoundBank_4B:
                dw      $79DD, $7A07, $7A07, $7A07  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $06, $EA, $79, $EA, $79, $EC, $79, $FA, $79, $FA, $79, $FA, $79, $00, $00, $80
                db      $82, $01, $00, $00, $01, $00, $FC, $79, $E8, $20, $00, $00, $0F, $00, $00, $96
                db      $93, $01, $8D, $30, $2A, $B0, $8E, $00, $5A, $84, $09, $7A, $B0, $24, $30, $7F
                db      $38, $71, $34, $15, $3C, $11, $40, $25, $48, $00, $44, $3E, $4C, $00, $50, $1F
                db      $58, $1F, $54, $1F, $5C, $1F, $60, $13, $68, $00, $64, $0E, $6C, $00, $70, $04
                db      $78, $08, $74, $05, $7C, $08, $80, $FF, $88, $16, $84, $FF, $8C, $06, $02, $FF
; --- SoundBank_4C (Bank ID $4C, $7A3D..$7AB9, 125 bytes) ---
SoundBank_4C:
                dw      $7A45, $7A6D, $7A6D, $7A84  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $52, $7A, $52, $7A, $54, $7A, $62, $7A, $62, $7A, $62, $7A, $00, $00, $80
                db      $82, $10, $00, $00, $01, $00, $64, $7A, $E0, $20, $01, $00, $0F, $00, $00, $8E
                db      $96, $93, $01, $30, $0F, $00, $02, $84, $6F, $7A, $00, $08, $10, $18, $20, $28
                db      $30, $38, $40, $48, $50, $48, $40, $38, $30, $28, $20, $18, $10, $08, $FD, $86
                db      $7A, $B0, $24, $30, $7F, $38, $71, $34, $15, $3C, $11, $40, $25, $48, $00, $44
                db      $3E, $4C, $00, $50, $1F, $58, $1F, $54, $1F, $5C, $1F, $60, $00, $68, $00, $64
                db      $00, $6C, $00, $70, $04, $78, $07, $74, $05, $7C, $07, $80, $FF, $88, $14, $84
                db      $FF, $8C, $14, $02, $FF
; --- SoundBank_38 (Bank ID $38, $7ABA..$7B1D, 100 bytes) ---
SoundBank_38:
                dw      $7AC2, $7AE8, $7AE8, $7AE8  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $C9, $7A, $C9, $7A, $CD, $7A, $00, $00, $00, $00, $80, $82, $04, $00, $00
                db      $01, $00, $DA, $7A, $08, $20, $00, $00, $96, $93, $01, $8D, $2A, $01, $03, $01
                db      $40, $10, $8E, $00, $28, $84, $EA, $7A, $B0, $07, $30, $71, $38, $74, $34, $7E
                db      $3C, $11, $40, $00, $48, $00, $44, $0A, $4C, $00, $50, $1F, $58, $1F, $54, $5F
                db      $5C, $1F, $60, $14, $68, $14, $64, $10, $6C, $14, $70, $07, $78, $0B, $74, $15
                db      $7C, $07, $80, $27, $88, $27, $84, $F6, $8C, $27, $02, $FF
; --- SoundBank_39 (Bank ID $39, $7B1E..$7B83, 102 bytes) ---
SoundBank_39:
                dw      $7B26, $7B4E, $7B4E, $7B4E  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $03, $2D, $7B, $2D, $7B, $31, $7B, $00, $00, $00, $00, $80, $82, $0A, $00, $00
                db      $01, $00, $3E, $7B, $02, $20, $00, $00, $96, $93, $01, $8D, $2E, $30, $02, $30
                db      $48, $05, $8E, $80, $80, $00, $0A, $84, $50, $7B, $B0, $25, $30, $04, $38, $04
                db      $34, $1A, $3C, $71, $40, $05, $48, $04, $44, $00, $4C, $00, $50, $1D, $58, $1D
                db      $54, $5B, $5C, $5E, $60, $05, $68, $0F, $64, $0F, $6C, $03, $70, $04, $78, $06
                db      $74, $03, $7C, $06, $80, $25, $88, $16, $84, $16, $8C, $16, $02, $FF
; --- SoundBank_3A (Bank ID $3A, $7B84..$7BC7, 68 bytes) ---
SoundBank_3A:
                dw      $7B88, $7BB9, $9305, $937B  ; ChList, FMPatches, PitchEnvs, VolEnvs
                db      $7B, $93, $7B, $97, $7B, $A5, $7B, $00, $00, $00, $00, $80, $20, $02, $00, $00
                db      $01, $00, $B3, $7B, $0C, $20, $00, $01, $0E, $80, $21, $02, $00, $00, $01, $00
                db      $B6, $7B, $0C, $20, $00, $01, $0E, $2A, $0A, $84, $38, $0A, $84, $BB, $7B, $FF
                db      $FF, $EE, $DD, $CC, $BB, $AA, $99, $99, $99, $77, $33, $02

; -----------------------------------------------------------------------------
; UNUSED ROM PADDING ($7BC8..$7FFF, 1080 bytes)
; -----------------------------------------------------------------------------
                ds      $0438, $FF


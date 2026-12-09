; =============================================================================
; SEGA SPACE HARRIER (ARCADE, 1985) - 315-5163A (i8751) MCU DISASSEMBLY
; =============================================================================
; Chip Part #     : Sega 315-5163A (IC32, Intel 8751H / MCS-51 MCU)
; Source Binary   : sharrier_rom/315-5163a.ic32 ($0000 - $0FFF, 4 KB internal EPROM)
; Processor       : Intel 8751 (MCS-51 architecture)
; Syntax          : Intel MCS-51 / 8051 Assembly (as31 compatible)
;
; -----------------------------------------------------------------------------
; MCU ARCHITECTURE & ROLE IN SPACE HARRIER
; -----------------------------------------------------------------------------
; The 315-5163A i8751 MCU acts as both the Analog ADC I/O Controller and the
; anti-piracy protection co-processor, mastering the Main M68000 bus via MOVX
; with Port 1 (P1 bits 6..3) selecting the M68000 address region:
;   - Boot Self-Check ($014B): Sums MCU ROM $0000..$0EEF and verifies == $D47D
;     (stored at $0EF0..$0EF1); halts on mismatch.
;   - Main M68000 ROM Verification ($01C9): Scans all 4 x 64 KB Main ROM banks
;     (P1 = $87/$8F/$97/$9F), checking CRC-16 (poly $8810) == $B4F1 and 16-bit
;     byte sum == $D07E while printing boot progress '4'..'0' to $C7:$8758.
;   - VBlank IRQ4 Injection ($0345): On INT0 (P3.2), supplies M68000 Level 4
;     VBlank vector $1C via P1=$EF unless Main ROM sum tamper flag $21.0 is set.
;   - 6-Channel Analog ADC Polling ($089A): Polls flight stick / throttle /
;     cabinet ADC channels 0..5 (bank $60, mux $0020, ADC $0030) every frame
;     and writes results to Main Work RAM $040492..$040497.
;   - Security Challenge & Handshake ($0678 / $0789): Periodically posts a
;     PRNG challenge (R0, R1, R2=(R0^R1)+1) to M68000 RAM and checks 5 M68000
;     handshake addresses; tampering triggers Timer 0 RAM corruption ($0457)
;     and/or disables joystick ADC polling ($22.0).
;   - Built-In ICE Monitor ($0F00..$0FF7): Unused Sega 8051 debugger stub.
;
; -----------------------------------------------------------------------------
; INTERNAL RAM MAP ($00 - $7F)
; -----------------------------------------------------------------------------
; $20.0 (bit $00) : Tamper flag (set if Main ROM CRC != $B4F1 or Sum != $D07E)
; $21.0 (bit $08) : Fatal tamper flag (set if Main ROM Sum != $D07E -> kills VBlank IRQ)
; $22.0 (bit $10) : Handshake timeout flag (locks out analog ADC joystick reads)
; $30             : Main CPU handshake active-failure counter (reload = $0A)
; $31             : Main CPU handshake zero-flag timeout counter (reload = $1E)
; $32             : Current analog ADC channel index (0..5)
; $33..$34        : 16-bit periodic security challenge frame counter (reload = $B9B0)
; $35             : 8-bit PRNG state ($35 = $35*$35 + 1)
; $36..$37        : 16-bit Timer 0 anti-tamper corruption delay counter
; $50..$7F        : MCU Hardware Stack (SP initialized to $50)
; =============================================================================

                .org    0x0000

; =============================================================================
; ROUTINE: Vec_Reset ($0000)
; Description: 8751 Reset Vector ($0000): jumps to MCU_ColdBoot ($0123)
; XREF: $0152 (ref), $01C3 (ref), $09AF (ref), $0F45 (ref), $0F70 (ref)
; =============================================================================
Vec_Reset:
                ljmp    MCU_ColdBoot

; =============================================================================
; ROUTINE: Vec_INT0 ($0003)
; Description: External Interrupt 0 Vector ($0003): jumps to INT0_VBlankVectorInject ($0345)
; =============================================================================
Vec_INT0:
                ljmp    INT0_VBlankVectorInject

                .byte   0xFF, 0xFF, 0xFF, 0xFF, 0xFF
; =============================================================================
; ROUTINE: Vec_Timer0 ($000B)
; Description: Timer 0 Overflow Vector ($000B): jumps to Timer0_AntiTamperCorrupt ($0457)
; =============================================================================
Vec_Timer0:
                ljmp    Timer0_AntiTamperCorrupt

                .byte   0xFF, 0xFF, 0xFF, 0xFF, 0xFF
; =============================================================================
; ROUTINE: Vec_INT1 ($0013)
; Description: External Interrupt 1 Vector ($0013): jumps to INT1_Unused ($0456)
; =============================================================================
Vec_INT1:
                ljmp    INT1_Unused

                .byte   0xFF, 0xFF, 0xFF, 0xFF, 0xFF
; =============================================================================
; ROUTINE: Vec_Timer1 ($001B)
; Description: Timer 1 Overflow Vector ($001B): jumps to Timer1_Unused ($0567)
; =============================================================================
Vec_Timer1:
                ljmp    Timer1_Unused

                .byte   0xFF, 0xFF, 0xFF, 0xFF, 0xFF
; =============================================================================
; ROUTINE: Vec_Serial ($0023)
; Description: Serial Port Interrupt Vector ($0023): unused (RETI)
; =============================================================================
Vec_Serial:
                reti

; --- Zero Padding (0x0024..0x0122, 255 bytes) ---
                .org    0x0123

; =============================================================================
; ROUTINE: MCU_ColdBoot ($0123)
; Description: Initializes SFRs, zeroes Internal RAM ($00..$7F), verifies own ROM sum ($0000..$0EEF == $D47D), checks all 4 Main M68000 ROM banks (CRC=$B4F1, Sum=$D07E), and enters VBlank-synced main loop
; XREF: $0000 (jump)
; =============================================================================
MCU_ColdBoot:
                mov     IE,#0x03                ; Enable EX0 (INT0) and ET0 (Timer 0); global EA still disabled
                mov     IP,#0x00                ; Default interrupt priorities
                mov     TCON,#0x05              ; Set IT0=1, IT1=1 (edge-triggered external interrupts)
                mov     TMOD,#0x11              ; Timer 0 & Timer 1 in Mode 1 (16-bit timers)
                mov     TH0,#0x00
                mov     TL0,#0x00
                mov     PSW,#0x00
                mov     SP,#0x50                ; Initialize stack pointer to Internal RAM $50
                mov     P1,#0xFF                ; Release M68000 bus (P1 = $FF) and configure P3 inputs
                mov     P3,#0xFF
                clr     a                       ; Zero all 128 bytes of Internal RAM ($00..$7F)
                mov     r0,a
Clear_IRAM_Loop:                                ; XREF: $0145 (branch)
                mov     @r0,a
                inc     r0
                cjne    r0,#0x80,Clear_IRAM_Loop
                mov     P1,#0xFF
                mov     dptr,#0xF110            ; Loop counter = $F110..$FFFF ($0EF0 = 3,824 bytes of MCU ROM)
                mov     r5,DPH
                mov     r4,DPL
                mov     dptr,#0x0000            ; Start self-checksum at MCU ROM $0000
SelfChecksum_Loop:                              ; XREF: $0175 (branch)
                clr     a
                movc    a,@a+dptr               ; Read MCU ROM byte and add to 16-bit sum in R3:R2
                add     a,r2
                mov     r2,a
                clr     a
                addc    a,r3
                mov     r3,a
                mov     P1,#0xFF
                inc     dptr
                push    DPH
                push    DPL
                mov     DPL,r4
                mov     DPH,r5
                inc     dptr
                mov     r4,DPL
                mov     r5,DPH
                mov     a,DPH
                orl     a,DPL
                pop     DPL
                pop     DPH
                jnz     SelfChecksum_Loop
                mov     dptr,#MCU_ROM_Checksum  ; Compare computed 16-bit sum against stored checksum at $0EF0 ($D47D)
                clr     a
                movc    a,@a+dptr
                clr     c
                subb    a,r2
                mov     r2,a
                inc     dptr
                clr     a
                movc    a,@a+dptr
                clr     c
                subb    a,r3
                orl     a,r2
                sjmp    SelfChecksum_OK         ; Match -> continue boot; mismatch -> halt forever at $0187
SelfChecksum_Halt:                              ; XREF: $018A (jump)
                mov     P1,#0xFF
                sjmp    SelfChecksum_Halt

SelfChecksum_OK:                                ; XREF: $0185 (branch)
                mov     P1,#0xFF
                mov     P1,#0xAF                ; Select M68000 bus bank $AF and wait ~11,008 iterations for M68K reset
                mov     dptr,#0xD500
BootDelay1_Loop:                                ; XREF: $019A (branch)
                inc     dptr
                mov     a,DPH
                orl     a,DPL
                jnz     BootDelay1_Loop
                mov     P1,#0xFF
                mov     P1,#0xA7                ; Select bank $A7 and clear M68000 handshake byte at $0384
                mov     dptr,#0x0384
                clr     a
                movx    @dptr,a
                lcall   Bus_Delay
                movx    @dptr,a
                lcall   Bus_Delay
                mov     P1,#0xFF
                mov     dptr,#0xCBEB
BootDelay2_Loop:                                ; XREF: $01B9 (branch)
                inc     dptr
                mov     a,DPH
                orl     a,DPL
                jnz     BootDelay2_Loop
                mov     P1,#0xFF
                mov     P1,#0xCF                ; Select bank $CF and copy 16-byte boot init table ($0BFD) to $0000
                mov     a,#0x2D
                mov     dptr,#0x0000
                lcall   Copy_ROMTableToXRAM
                clr     a                       ; Clear Main ROM CRC (R3:R2) and byte sum (R5:R4)
                mov     r2,a
                mov     r3,a
                mov     r4,a
                mov     r5,a
                mov     a,#0x34                 ; Display boot progress '4', then verify Main ROM bank $87
                lcall   Write_BootStatusChar
                mov     B,#0x87
                lcall   Verify_MainROM_Bank
                mov     a,#0x33                 ; Display boot progress '3', then verify Main ROM bank $8F
                lcall   Write_BootStatusChar
                mov     B,#0x8F
                lcall   Verify_MainROM_Bank
                mov     a,#0x32                 ; Display boot progress '2', then verify Main ROM bank $97
                lcall   Write_BootStatusChar
                mov     B,#0x97
                lcall   Verify_MainROM_Bank
                mov     a,#0x31                 ; Display boot progress '1', then verify Main ROM bank $9F
                lcall   Write_BootStatusChar
                mov     B,#0x9F
                lcall   Verify_MainROM_Bank
                mov     a,#0x30                 ; Display boot progress '0' (ROM verification complete)
                lcall   Write_BootStatusChar
                mov     a,#0xF1                 ; Verify Main ROM CRC-16 == $B4F1 (R2=$F1, R3=$B4)
                clr     c
                subb    a,r2
                jnz     MainROM_CRC_Fail
                mov     a,#0xB4
                clr     c
                subb    a,r3
                jz      MainROM_CheckSum
                setb    0x20.0                  ; CRC mismatch -> set tamper flag $20.0 (triggers Timer 0 sabotage + bad challenge)
MainROM_CRC_Fail:                               ; XREF: $0203 (branch)
MainROM_CheckSum:                               ; XREF: $0209 (branch)
                mov     a,#0x7E                 ; Verify Main ROM 16-bit byte sum == $D07E (R4=$7E, R5=$D0)
                clr     c
                subb    a,r4
                jnz     MainROM_Sum_Fail
                mov     a,#0xD0
                clr     c
                subb    a,r5
                jz      Enter_MainLoop
                setb    0x21.0                  ; Sum mismatch -> set $21.0 (disables VBlank IRQ4 vector!) & $20.0
                setb    0x20.0
MainROM_Sum_Fail:                               ; XREF: $0211 (branch)
Enter_MainLoop:                                 ; XREF: $0217 (branch)
                mov     a,#0x55                 ; Clear pending interrupt flags in TCON
                anl     a,TCON
                mov     TCON,a
                mov     0x34,#0xC0              ; Initialize periodic security challenge timer ($34 = $C0)
                mov     0x30,#0x0A              ; Initialize handshake failure counters ($30 = 10, $31 = 30)
                mov     0x31,#0x1E
                setb    EA                      ; Enable global interrupts (EA = 1)
                nop
                nop
                nop
                nop
                nop
                nop
MainLoop:                                       ; XREF: $025E (jump)
                mov     a,#0x55
                anl     a,TCON
                mov     TCON,a
                mov     a,#0xFA                 ; Short frame-start delay (250 loops)
MainLoop_Delay:                                 ; XREF: $0242 (branch)
                dec     a
                nop
                nop
                nop
                nop
                nop
                jnz     MainLoop_Delay
                lcall   Step_PRNG_DummyBusRead  ; Advance PRNG ($35) and perform dummy M68000 bus reads
                lcall   Poll_AnalogADC_Channels ; Poll 6 analog ADC channels (joystick/throttle) -> M68K RAM $040492..$040497
                lcall   Periodic_SecurityChallenge ; Tick periodic security challenge counter -> write challenge on wrap
                jb      0x22.0,MainLoop_PostHandshake ; Unless handshake already failed ($22.0), verify Main CPU handshake
                lcall   Check_MainCPU_Handshake
MainLoop_PostHandshake:                         ; XREF: $024D (branch)
                lcall   Write_StatusTableToMainRAM ; Write 10-byte status table (Fibonacci or Powers-of-2) to $50:$44F5
                mov     P1,#0xFF                ; Release M68000 bus (P1 = $FF) and ensure EA = 1
                setb    EA
MainLoop_WaitVBlank:                            ; XREF: $025B (branch)
                jb      P3.2,MainLoop_WaitVBlank ; Wait for next VBlank falling edge on P3.2 (INT0)
                sjmp    MainLoop

; --- Zero Padding (0x0260..0x0344, 229 bytes) ---
                .org    0x0345

; =============================================================================
; ROUTINE: INT0_VBlankVectorInject ($0345)
; Description: External Interrupt 0 ISR (triggered on VBlank): unless tamper flag $21.0 is set, asserts M68000 VBlank interrupt vector $1C (Level 4 IRQ) via P1=$EF and pulses P1.2
; XREF: $0003 (jump)
; =============================================================================
INT0_VBlankVectorInject:
                push    ACC
                push    PSW
                push    DPL
                push    DPH
                push    P1
                clr     RS1                     ; Switch to Register Bank 1 (RS1=0, RS0=1)
                setb    RS0
                clr     IE0
                jb      0x21.0,INT0_Exit        ; If Main ROM sum tamper flag $21.0 is set, suppress M68K VBlank IRQ!
                mov     P1,#0xEF                ; Assert M68000 IRQ vector $1C (Vec 28 = Level 4 VBlank) via P1=$EF & P1.2 strobe
                mov     a,#0x1C
                movx    @r0,a
                lcall   Bus_Delay
                clr     P1.2
                lcall   Bus_Delay
                setb    P1.2
INT0_Exit:                                      ; XREF: $0355 (branch)
                pop     P1
                pop     DPH
                pop     DPL
                pop     PSW
                pop     ACC
                reti

; --- Zero Padding (0x0373..0x0455, 227 bytes) ---
                .org    0x0456

; =============================================================================
; ROUTINE: INT1_Unused ($0456)
; Description: Unused External Interrupt 1 ISR
; XREF: $0013 (jump)
; =============================================================================
INT1_Unused:
                reti

; =============================================================================
; ROUTINE: Timer0_AntiTamperCorrupt ($0457)
; Description: Timer 0 Overflow ISR (only enabled if ROM tamper flag $20.0 is set): increments 16-bit counter ($37:$36); on overflow, writes pseudo-random byte into M68000 RAM via P1=$B7 to sabotage bootlegs
; XREF: $000B (jump)
; =============================================================================
Timer0_AntiTamperCorrupt:
                push    ACC
                push    PSW
                push    DPL
                push    DPH
                push    P1
                clr     TF0
                mov     DPL,0x36                ; Increment 16-bit Timer 0 anti-tamper delay counter ($37:$36)
                mov     DPH,0x37
                inc     dptr
                mov     a,DPH
                orl     a,DPL
                jnz     Timer0_SaveCounter
                setb    RS1
                clr     RS0
                mov     P1,#0xB7                ; On overflow, write pseudo-random byte into M68000 RAM (P1=$B7) to crash bootleg!
                mov     a,0x35
                mov     DPL,a
                rr      a
                rr      a
                mov     DPH,a
                rr      a
                movx    @dptr,a
                lcall   Bus_Delay
                mov     dptr,#0xFFFF
Timer0_SaveCounter:                             ; XREF: $046E (branch)
                mov     0x36,DPL
                mov     0x37,DPH
                pop     P1
                pop     DPH
                pop     DPL
                pop     PSW
                pop     ACC
                reti

; --- Zero Padding (0x0498..0x0566, 207 bytes) ---
                .org    0x0567

; =============================================================================
; ROUTINE: Timer1_Unused ($0567)
; Description: Unused Timer 1 Overflow ISR
; XREF: $001B (jump)
; =============================================================================
Timer1_Unused:
                reti

; =============================================================================
; ROUTINE: Set_M68K_Bank ($0568)
; Description: Selects M68000 bus bank in P1 bits 6..3: P1 = (P1 & $87) | R7
; XREF: $069E (call), $06AA (call), $06B5 (call), $078B (call), $07B8 (call), $089F (call), ... (+3 more)
; =============================================================================
Set_M68K_Bank:
                mov     a,P1
                anl     a,#0x87
                orl     a,r7
                mov     P1,a
                ret

; =============================================================================
; ROUTINE: Bus_Delay ($0570)
; Description: Short wait-state delay loop (4 iterations) for external M68000 bus MOVX accesses
; XREF: $01A7 (call), $01AB (call), $035E (call), $0363 (call), $0481 (call), $06A6 (call), ... (+24 more)
; =============================================================================
Bus_Delay:
                push    ACC
                mov     a,#0x04
Bus_Delay_Loop:                                 ; XREF: $0574 (branch)
                djnz    ACC,Bus_Delay_Loop
                pop     ACC
                ret

; --- Zero Padding (0x057A..0x0677, 254 bytes) ---
                .org    0x0678

; =============================================================================
; ROUTINE: Periodic_SecurityChallenge ($0678)
; Description: Increments 16-bit frame counter ($34:$33); on wrap ($FFFF->0), computes challenge (R0, R1, R2=(R0^R1)+1, or -1 if tampered) and writes to M68000 RAM ($040091, $50:$444F, $0404EF), then reloads counter to $B9B0
; XREF: $024A (call)
; =============================================================================
Periodic_SecurityChallenge:
                mov     DPL,0x33                ; Increment 16-bit challenge countdown ($34:$33); return until wrap to 0
                mov     DPH,0x34
                inc     dptr
                mov     a,DPL
                orl     a,DPH
                jnz     Challenge_SaveCounter
                mov     a,0x35                  ; Compute R0 = low($35^2) | $80, R1 = high($35^2) | $80
                mov     B,a
                mul     ab
                setb    ACC.7
                setb    B.7
                mov     r0,a
                mov     r1,B
                xrl     a,B                     ; Compute expected response R2 = (R0 ^ R1) + 1
                mov     r2,a
                inc     r2
                jnb     0x20.0,Challenge_WriteToM68K ; If tamper flag $20.0 is set, enable Timer 0 sabotage and corrupt R2 = (R0 ^ R1) - 1!
                setb    TR0
                dec     r2
                dec     r2
Challenge_WriteToM68K:                          ; XREF: $0695 (branch)
                mov     r7,#0x20
                acall   Set_M68K_Bank
                mov     dptr,#0x0091            ; Signal challenge update in progress ($040091 = $FF)
                mov     a,#0xFF
                movx    @dptr,a
                acall   Bus_Delay
                mov     r7,#0x50
                acall   Set_M68K_Bank
                mov     dptr,#0x444F            ; Write challenge seed R0 -> $50:$444F, R1 -> $0404EF, R2 -> $040091
                mov     a,r0
                movx    @dptr,a
                acall   Bus_Delay
                mov     r7,#0x20
                acall   Set_M68K_Bank
                mov     dptr,#0x04EF
                mov     a,r1
                movx    @dptr,a
                acall   Bus_Delay
                mov     dptr,#0x0091
                mov     a,r2
                movx    @dptr,a
                acall   Bus_Delay
                mov     dptr,#0xB9B0            ; Reload challenge counter to $B9B0 (~18,000 frames between challenges)
Challenge_SaveCounter:                          ; XREF: $0683 (branch)
                mov     0x33,DPL
                mov     0x34,DPH
                ret

; --- Zero Padding (0x06CF..0x0788, 186 bytes) ---
                .org    0x0789

; =============================================================================
; ROUTINE: Check_MainCPU_Handshake ($0789)
; Description: Verifies Main M68000 CPU liveness/handshake across 5 RAM locations ($040384, $040381, $0404F4, $0402F4, $50:$43E2); after $0A/$1E consecutive failures, sets $22.0 to lock out analog joystick ADC
; XREF: $0250 (call)
; =============================================================================
Check_MainCPU_Handshake:
                mov     r7,#0x20
                acall   Set_M68K_Bank
                mov     dptr,#0x0384            ; Read Main CPU handshake flag at $040384; if 0, decrement timeout $31
                movx    a,@dptr
                acall   Bus_Delay
                movx    a,@dptr
                acall   Bus_Delay
                jz      Handshake_FailZero
                mov     dptr,#0x0381            ; Validate & mutate handshake bytes: $040381 (+$B7), $0404F4 (+$BF), $0402F4 (+$AE), $50:$43E2 (+$BF)
                mov     r6,#0xB7
                lcall   Handshake_AddAndWrite
                jz      Handshake_ResetCounters
                mov     dptr,#0x04F4
                mov     r6,#0xBF
                lcall   Handshake_AddAndWrite
                jz      Handshake_ResetCounters
                mov     dptr,#0x02F4
                mov     r6,#0xAE
                lcall   Handshake_AddAndWrite
                jz      Handshake_ResetCounters
                mov     r7,#0x50
                acall   Set_M68K_Bank
                mov     dptr,#0x43E2
                mov     r6,#0xBF
                lcall   Handshake_AddAndWrite
                jnz     Handshake_FailBusy
Handshake_ResetCounters:                        ; XREF: $07A0 (branch), $07AA (branch), $07B4 (branch)
                mov     0x30,#0x0A              ; Any check == 0 -> Main CPU alive; reset failure counters ($30=10, $31=30)
                mov     0x31,#0x1E
                ret

Handshake_FailBusy:                             ; XREF: $07C2 (branch)
                mov     r0,#0x30
                ljmp    Handshake_DecCounter

Handshake_FailZero:                             ; XREF: $0796 (branch)
                mov     r0,#0x31
Handshake_DecCounter:                           ; XREF: $07CD (jump)
                dec     @r0
                mov     a,@r0
                jnz     Handshake_Return
                setb    0x22.0                  ; Failure counter hit 0 -> set $22.0 (locks out analog ADC joystick!)
Handshake_Return:                               ; XREF: $07D4 (branch)
                ret

; =============================================================================
; ROUTINE: Handshake_AddAndWrite ($07D9)
; Description: Reads M68000 RAM byte at @DPTR (double-read), adds R6, writes result back to @DPTR; returns result in A
; XREF: $079D (call), $07A7 (call), $07B1 (call), $07BF (call)
; =============================================================================
Handshake_AddAndWrite:
                movx    a,@dptr
                acall   Bus_Delay
                movx    a,@dptr
                acall   Bus_Delay
                add     a,r6
                movx    @dptr,a
                acall   Bus_Delay
                ret

; --- Zero Padding (0x07E4..0x0899, 182 bytes) ---
                .org    0x089A

; =============================================================================
; ROUTINE: Poll_AnalogADC_Channels ($089A)
; Description: If handshake-failed flag $22.0 is set, writes dummy table ($0BE0) to $040492+; otherwise polls all 6 analog ADC channels (0..5 via I/O bank $60, mux $0020, ADC $0030) and stores readings to M68000 RAM $040492..$040497
; XREF: $0247 (call)
; =============================================================================
Poll_AnalogADC_Channels:
                jnb     0x22.0,ADC_PollStart    ; If handshake failed ($22.0), overwrite $040492..$040497 with dummy table $0BE0
                mov     r7,#0x20
                lcall   Set_M68K_Bank
                mov     a,#0x10
                mov     dptr,#0x0492
                ljmp    Copy_ROMTableToXRAM

ADC_PollStart:                                  ; XREF: $089A (branch)
                mov     0x32,#0x00              ; Loop channel $32 = 0..5 (6 analog ADC inputs)
ADC_ChannelLoop:                                ; XREF: $08FD (branch)
                mov     a,0x32
                rl      a
                rl      a
                mov     r0,a
                mov     r7,#0x60                ; Select I/O bank $60, read-modify-write ADC channel mux bits (ch << 2) at $0020
                lcall   Set_M68K_Bank
                mov     dptr,#0x0020
                movx    a,@dptr
                lcall   Bus_Delay
                movx    a,@dptr
                lcall   Bus_Delay
                anl     a,#0xE3
                orl     a,r0
                movx    @dptr,a
                lcall   Bus_Delay
                mov     dptr,#0x0030            ; Trigger ADC conversion at $0030 and wait 33 loops for conversion
                movx    @dptr,a
                lcall   Bus_Delay
                mov     r7,#0x21
ADC_ConvWait:                                   ; XREF: $08D2 (branch)
                djnz    r7,ADC_ConvWait
                movx    a,@dptr                 ; Read converted 8-bit ADC sample into R2
                lcall   Bus_Delay
                movx    a,@dptr
                lcall   Bus_Delay
                mov     r2,a
                mov     r7,#0x20                ; Select Work RAM bank $20 and store sample to $040492..$040497 (XOR 1 byte-lane swap)
                lcall   Set_M68K_Bank
                mov     dptr,#0x0491
                inc     0x32
                mov     a,0x32
ADC_PtrIncLoop:                                 ; XREF: $08EA (branch)
                inc     dptr
                djnz    ACC,ADC_PtrIncLoop
                xrl     DPL,#0x01
                mov     a,r2
                movx    @dptr,a
                lcall   Bus_Delay
                movx    @dptr,a
                lcall   Bus_Delay
                mov     a,0x32
                add     a,#0xFA
                jnc     ADC_ChannelLoop
                ret

; --- Zero Padding (0x0900..0x09AA, 171 bytes) ---
                .org    0x09AB

; =============================================================================
; ROUTINE: Verify_MainROM_Bank ($09AB)
; Description: Reads 8,192 word-pairs ($2000 x 8-byte stride) from Main M68000 ROM bank B ($87/$8F/$97/$9F), accumulating 16-bit byte sum in R5:R4 and 16-bit CRC (poly $8810) in R3:R2
; XREF: $01D6 (call), $01E1 (call), $01EC (call), $01F7 (call)
; =============================================================================
Verify_MainROM_Bank:
                mov     r6,#0x00                ; Loop $2000 (8,192) iterations x 8-byte stride = 64 KB Main ROM bank
                mov     r7,#0xE0
                mov     dptr,#0x0000
VerifyROM_Loop:                                 ; XREF: $0A10 (branch)
                mov     P1,B
                movx    a,@dptr                 ; Read 2 consecutive bytes, add to 16-bit sum R5:R4, XOR into CRC R3:R2
                lcall   Bus_Delay
                movx    a,@dptr
                lcall   Bus_Delay
                push    ACC
                add     a,r4
                mov     r4,a
                clr     a
                addc    a,r5
                mov     r5,a
                pop     ACC
                xrl     0x02,a
                inc     dptr
                movx    a,@dptr
                lcall   Bus_Delay
                movx    a,@dptr
                lcall   Bus_Delay
                push    ACC
                add     a,r4
                mov     r4,a
                clr     a
                addc    a,r5
                mov     r5,a
                pop     ACC
                xrl     0x03,a
                inc     dptr
                clr     c                       ; Right-shift 16-bit CRC R3:R2 by 1; if LSB was 1, XOR with polynomial $8810
                mov     a,r3
                rrc     a
                mov     r3,a
                mov     a,r2
                rrc     a
                mov     r2,a
                jnc     VerifyROM_NextChunk
                xrl     0x03,#0x88
                xrl     0x02,#0x10
VerifyROM_NextChunk:                            ; XREF: $09E4 (branch)
                mov     P1,#0xFF
                mov     P1,B
                lcall   Bus_Delay
                inc     dptr
                inc     dptr
                inc     dptr
                inc     dptr
                inc     dptr
                inc     dptr
                push    DPL
                push    DPH
                mov     DPL,r6
                mov     DPH,r7
                inc     dptr
                mov     r6,DPL
                mov     r7,DPH
                mov     a,DPL
                orl     a,DPH
                pop     DPH
                pop     DPL
                jnz     VerifyROM_Loop
                ret

; --- Zero Padding (0x0A13..0x0ABB, 169 bytes) ---
                .org    0x0ABC

; =============================================================================
; ROUTINE: Step_PRNG_DummyBusRead ($0ABC)
; Description: Advances PRNG state $35 = ($35 * $35) + 1 and performs dummy external bus reads from ($B:A) down by $14 steps
; XREF: $0244 (call)
; =============================================================================
Step_PRNG_DummyBusRead:
                mov     a,0x35
                mov     B,a
                mul     ab
                inc     a
                mov     0x35,a
                mov     DPH,B
PRNG_DummyReadLoop:                             ; XREF: $0AD3 (branch)
                push    ACC
                mov     DPL,a
                movx    a,@dptr
                lcall   Bus_Delay
                pop     ACC
                subb    a,#0x14
                jnc     PRNG_DummyReadLoop
                ret

; =============================================================================
; ROUTINE: Write_StatusTableToMainRAM ($0AD6)
; Description: Copies 10-byte table (Fibonacci at $0BE7 or Powers-of-2 at $0BF2, selected by bit 2 of $33) to M68000 RAM bank $50:$44F5
; XREF: $0253 (call)
; =============================================================================
Write_StatusTableToMainRAM:
                mov     r6,#0x17
                mov     a,0x33
                jb      ACC.2,StatusTable_DoCopy
                mov     r6,#0x22
StatusTable_DoCopy:                             ; XREF: $0ADA (branch)
                mov     r7,#0x50
                lcall   Set_M68K_Bank
                mov     dptr,#0x44F5
                mov     a,r6
                lcall   Copy_ROMTableToXRAM
                ret

; --- Zero Padding (0x0AEC..0x0BCC, 225 bytes) ---
                .org    0x0BCD

; =============================================================================
; ROUTINE: Copy_ROMTableToXRAM ($0BCD)
; Description: Copies length-prefixed ROM table (indexed by A relative to $0BCF/$0BD6) to external M68000 RAM starting at @DPTR
; XREF: $01C6 (call), $08A7 (jump), $0AE8 (call)
; =============================================================================
Copy_ROMTableToXRAM:
                mov     r3,a                    ; R3 = table offset; R2 = length byte at ($0BCF + A)
                movc    a,@a+pc
                mov     r2,a
                mov     a,r3
                add     a,#0xFA                 ; Adjust offset by -6 to point to first payload byte relative to $0BD6
                mov     r3,a
Copy_ROMTable_Loop:                             ; XREF: $0BDC (branch)
                mov     a,r3
                movc    a,@a+pc                 ; Copy R2 bytes from MCU ROM into external M68000 RAM @DPTR++
                movx    @dptr,a
                lcall   Bus_Delay
                inc     dptr
                inc     r3
                djnz    r2,Copy_ROMTable_Loop
                ret

; -----------------------------------------------------------------------------
; DATA TABLES: Protection & Status Payloads (0x0BDF..0x0C0C)
; Accessed via Copy_ROMTableToXRAM (0x0BCD) using length-prefixed blocks:
; -----------------------------------------------------------------------------
Tbl_ADC_FailureFill:                            ; Offset 0x10 -> M68K 0x040492 (6 bytes)
                .byte   0x06, 0x03, 0x01, 0x00, 0x07, 0x00, 0x07
Tbl_Fibonacci10:                                ; Offset 0x17 -> M68K 0x50:0x44F5 (10 bytes: Fibonacci)
                .byte   0x0A, 0x00, 0x01, 0x01, 0x02, 0x03, 0x05, 0x08, 0x0D, 0x15, 0x22
Tbl_PowersOfTwo10:                              ; Offset 0x22 -> M68K 0x50:0x44F5 (10 bytes: Powers of 2)
                .byte   0x0A, 0x00, 0x01, 0x00, 0x04, 0x00, 0x08, 0x00, 0x10, 0x00, 0x20
Tbl_BootInit16:                                 ; Offset 0x2D -> M68K 0xCF:0x0000 (16 bytes)
                .byte   0x10, 0x0F, 0x00, 0x0F, 0x00, 0x0F, 0x00, 0x0F, 0x00, 0x0F, 0x00, 0x0F, 0x00, 0x0F, 0x00, 0x00, 0x00

; --- Zero Padding (0x0C0D..0x0DEE, 482 bytes) ---
                .org    0x0DEF

; =============================================================================
; ROUTINE: Write_BootStatusChar ($0DEF)
; Description: Writes ASCII boot progress digit A ('4'..'0') to M68000 display/status address $C7:$8758
; XREF: $01D0 (call), $01DB (call), $01E6 (call), $01F1 (call), $01FC (call)
; =============================================================================
Write_BootStatusChar:
                mov     P1,#0xC7
                mov     dptr,#0x8758
                movx    @dptr,a
                lcall   Bus_Delay
                ret

; --- Zero Padding (0x0DFA..0x0EEF, 246 bytes) ---
                .org    0x0EF0

; -----------------------------------------------------------------------------
; MCU ROM SELF-CHECKSUM (0x0EF0..0x0EF1)
; 16-bit little-endian byte sum of 0x0000..0x0EEF (verified at 0x014B..0x0185)
; -----------------------------------------------------------------------------
MCU_ROM_Checksum:
                .byte   0x7D, 0xD4                      ; Sum = 0xD47D (0xD47D)

; --- Zero Padding (0x0EF2..0x0EFF, 14 bytes) ---
                .org    0x0F00

; =============================================================================
; ROUTINE: Ice_Monitor_Entry_EA ($0F00)
; Description: Unreferenced Intel 8051 ICE / Debugger Monitor Stub (entry with EA=1): saves PSW/TR0/TR1 and enters host command wait loop ($0F1F)
; =============================================================================
Ice_Monitor_Entry_EA:
                push    PSW
                setb    F0
                sjmp    Ice_SaveTimers

; =============================================================================
; ROUTINE: Ice_Monitor_Entry_DI ($0F06)
; Description: ICE Monitor Stub entry with EA=0
; =============================================================================
Ice_Monitor_Entry_DI:
                push    PSW
                clr     F0
Ice_SaveTimers:                                 ; XREF: $0F04 (jump)
                jbc     TR0,Ice_TR0_WasSet
                clr     RS0
                sjmp    Ice_CheckTR1

Ice_TR0_WasSet:                                 ; XREF: $0F0A (branch)
                setb    RS0
Ice_CheckTR1:                                   ; XREF: $0F0F (jump)
                jbc     TR1,Ice_TR1_WasSet
                clr     RS1
                sjmp    Ice_WaitLoop

Ice_TR1_WasSet:                                 ; XREF: $0F13 (branch)
                setb    RS1
                sjmp    Ice_WaitLoop

Ice_HostFetch:                                  ; XREF: $0F21 (jump), $0F4E (jump), $0F58 (jump), $0F66 (jump), $0F6A (jump)
                movc    a,@a+pc
Ice_WaitLoop:                                   ; XREF: $0F18 (jump), $0F1C (jump), $0F1F (jump), $0F43 (jump), $0F48 (jump), $0F6E (jump), ... (+6 more)
                sjmp    Ice_WaitLoop

                sjmp    Ice_HostFetch

; =============================================================================
; ROUTINE: Ice_Monitor_CmdTable ($0F23)
; Description: ICE Monitor host command dispatch jump table (15 AJMP entries for register/stack/XRAM/ROM inspection & resume)
; =============================================================================
Ice_Monitor_CmdTable:
                ajmp    Ice_Cmd_Ping

                ajmp    Ice_Cmd_ZeroDPTR

                ajmp    Ice_Cmd_PeekSP1

                ajmp    Ice_Cmd_PeekSP2

                ajmp    Ice_Cmd_PeekSP0

                ajmp    Ice_Cmd_ReadTL0

                ajmp    Ice_Cmd_SetBit20

                ajmp    Ice_Cmd_LoadDPTR_XRAM

                ajmp    Ice_Cmd_WriteXRAM

                ajmp    Ice_Cmd_AdjustRetPC

                ajmp    Ice_Cmd_PatchRetDPTR

                ajmp    Ice_Cmd_PatchStackAcc

                ajmp    Ice_Cmd_Resume

                ajmp    Ice_Cmd_ClearRegs

                ajmp    Ice_Cmd_ReadROM

Ice_Cmd_Ping:                                   ; XREF: $0F23 (jump)
                mov     a,#0xCC
                ajmp    Ice_WaitLoop

Ice_Cmd_ZeroDPTR:                               ; XREF: $0F25 (jump)
                mov     dptr,#0x0000
                ajmp    Ice_WaitLoop

Ice_Cmd_PeekSP0:                                ; XREF: $0F2B (jump)
                pop     ACC
                push    ACC
                ajmp    Ice_HostFetch

Ice_Cmd_PeekSP1:                                ; XREF: $0F27 (jump)
                dec     SP
                pop     ACC
                push    ACC
                inc     SP
                ajmp    Ice_HostFetch

Ice_Cmd_PeekSP2:                                ; XREF: $0F29 (jump)
                dec     SP
                dec     SP
                pop     ACC
                push    ACC
                inc     SP
                inc     SP
                ajmp    Ice_HostFetch

Ice_Cmd_ReadTL0:                                ; XREF: $0F2D (jump)
                mov     a,TL0
                ajmp    Ice_HostFetch

Ice_Cmd_SetBit20:                               ; XREF: $0F2F (jump)
                setb    0x20.0
                ajmp    Ice_WaitLoop

Ice_Cmd_LoadDPTR_XRAM:                          ; XREF: $0F31 (jump)
                mov     dptr,#0x0000
                clr     a
                movx    a,@dptr
                mov     B,a
                inc     dptr
                clr     a
                movx    a,@dptr
                mov     DPH,B
                mov     DPL,a
                ajmp    Ice_ReadROM_AtDPTR

Ice_Cmd_WriteXRAM:                              ; XREF: $0F33 (jump)
                movx    @dptr,a
                inc     dptr
                ajmp    Ice_WaitLoop

Ice_Cmd_AdjustRetPC:                            ; XREF: $0F35 (jump)
                dec     SP
                pop     B
                pop     ACC
                clr     c
                jb      F0,0x0F93
                subb    a,#0x06
                sjmp    0x0F95

                subb    a,#0x07
                jnc     0x0F99
                dec     B
                push    ACC
                push    B
                inc     SP
                ajmp    Ice_WaitLoop

Ice_Cmd_PatchRetDPTR:                           ; XREF: $0F37 (jump)
                dec     SP
                dec     SP
                dec     SP
                push    DPL
                push    DPH
                inc     SP
                ajmp    Ice_WaitLoop

Ice_Cmd_PatchStackAcc:                          ; XREF: $0F39 (jump)
                dec     SP
                push    ACC
                ajmp    Ice_WaitLoop

Ice_Cmd_ClearRegs:                              ; XREF: $0F3D (jump)
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                nop
                mov     0x00,#0x00
                ajmp    Ice_WaitLoop

Ice_Cmd_ReadROM:                                ; XREF: $0F3F (jump)
                mov     DPH,0x7E
                nop
                mov     DPL,0x7F
Ice_ReadROM_AtDPTR:                             ; XREF: $0F7F (jump)
                clr     a
                movc    a,@a+dptr
                ajmp    Ice_WaitLoop

Ice_Cmd_Resume:                                 ; XREF: $0F3B (jump)
                jnb     RS0,0x0FE7
                setb    TR0
                jnb     RS1,0x0FEC
                setb    TR1
                jb      F0,0x0FF2
                pop     PSW
                ret

                pop     PSW
                setb    EA
                ret

                clr     a

; --- Zero Padding (0x0FF8..0x0FFF, 8 bytes) ---
                .byte   0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00


; =============================================================================
; SEGA SPACE HARRIER (ARCADE, 1985) - SUB M68000 CPU DISASSEMBLY
; =============================================================================
; Lead Programmer : Yu Suzuki (Sega AM2, Nov 1985)
; Source Binary   : sharrier_subcpu.rom ($000000 - $03FFFF, 256 KB image; 64 KB active ROM)
; Processor       : Motorola MC68000 @ 10 MHz (Sub CPU / Road & Ground Processor)
; Syntax          : Motorola 68000 Assembly (Re-assemblable)
;
; -----------------------------------------------------------------------------
; SUB-CPU ARCHITECTURE & ROLE
; -----------------------------------------------------------------------------
; The Sub M68000 CPU runs in lockstep with the Main M68000 CPU via 16 KB of
; shared RAM ($00C7C000..$00C7FFFF on Sub CPU <-> $124000..$127FFF on Main CPU).
; Every VBlank (60 Hz), the Sub CPU:
;   1. Computes the 224-scanline Road/Ground perspective line-map ($C7F000),
;      supporting both normal ground and indoor dual floor+ceiling stages.
;   2. Integrates 256 per-depth-row 20.12 fixed-point lateral scroll positions
;      ($C7E800) with perspective wrap-around ($0013CA) and converts them to
;      Road Hardware H-Scroll register values ($C7F200).
;   3. Generates the 222-entry ground shadow Y lookup table ($C7F400 / Main
;      $127400) used by the Main CPU to project player and enemy shadows.
;   4. During VBlank IRQ4, DMA-copies the staging buffers and the active
;      checkerboard stripe animation frame ($001990) into Road Hardware RAM
;      ($00C68000..$00C687FF), and services Main CPU self-test requests.
;
; -----------------------------------------------------------------------------
; SUB-CPU MEMORY MAP
; -----------------------------------------------------------------------------
; $000000 - $0003FF : M68000 Exception Vector Table
; $000400 - $0007FF : Sega In-Circuit Emulator (ICE) / Debugger Monitor Stub
; $000800 - $000873 : ICE Monitor Workspace RAM Image
; $000874 - $000FEF : Unused EPROM Space (uninitialized dev RAM pattern)
; $000FF0 - $000FF3 : Sub-CPU EPROM CRC-16 Checksums (Even=$457B, Odd=$D5E3)
; $000FF4 - $000FFF : Unused EPROM Space
; $001000 - $0013C9 : Sub-CPU Program Code (Boot, Main Loop, VBlank, Road Math)
; $0013CA - $0017C9 : 256-Entry 20.12 Fixed-Point Scroll Wrap Period Table
; $0017CA - $00198F : Shadow Y Builder, DMA Copies, Self-Test & CRC-16 Routines
; $001990 - $00598F : 32-Frame Road Checkerboard Stripe Tables (32 x 512 bytes)
; $005990 - $00FFFF : Unused EPROM Space (uninitialized dev RAM pattern)
; $010000 - $03FFFF : Zero-Filled ROM Image Padding (192 KB of $00)
; $C68000 - $C681FF : Road Hardware Line-Map RAM (256 words)
; $C68200 - $C683FF : Road Hardware H-Scroll RAM (256 words)
; $C68400 - $C685FF : Road Hardware Color / Depth Gradient RAM (256 words)
; $C68600 - $C687FF : Road Hardware Checkerboard Stripe RAM (256 words)
; $C7C000 - $C7FFFF : Shared Sub/Main CPU RAM (16 KB <-> Main $124000..$127FFF)
; =============================================================================

; -----------------------------------------------------------------------------
; Sega ICE Monitor Workspace RAM ($000800 - $000873)
; -----------------------------------------------------------------------------
Ice_SavedPC_Hi               equ     $00000800  ; Saved PC high word (word-swapped)
Ice_SavedPC_Lo               equ     $00000802  ; Saved PC low word
Ice_SavedSR                  equ     $00000804  ; Saved Status Register (SR)
Ice_SavedRegs_D0A7           equ     $00000808  ; Saved D0-D7 / A0-A7 register block (64 bytes)
Ice_SavedSSP                 equ     $00000844  ; Saved Supervisor Stack Pointer (A7)
Ice_SavedUSP                 equ     $00000848  ; Saved User Stack Pointer (USP)
Ice_ExceptionMsgPtr          equ     $0000084C  ; Pointer to active ICE exception message string
Ice_FaultStatusWord          equ     $00000860  ; Bus/Addr error status word (bit 0 = breakpoint flag)
Ice_FaultAccessAddr_Hi       equ     $00000862  ; Bus/Addr error access address high word
Ice_FaultAccessAddr_Lo       equ     $00000864  ; Bus/Addr error access address low word
Ice_FaultInstrReg            equ     $00000866  ; Bus/Addr error instruction register
Ice_CommandCode              equ     $00000868  ; ICE host command mailbox (bit 15 = pending)
Ice_CmdParam                 equ     $0000086A  ; ICE command parameter word / message ptr output
Ice_CmdFlags                 equ     $0000086B  ; ICE Cmd 3 flags (bit 0 = write, bit 1 = word)
Ice_CmdAddress               equ     $0000086C  ; ICE command target/source address
Ice_CmdDataWord              equ     $0000086E  ; ICE Cmd 3 word data buffer
Ice_CmdDataByte              equ     $0000086F  ; ICE Cmd 3 byte data buffer
Ice_CmdLength                equ     $00000870  ; ICE Cmd 2 destination address

; -----------------------------------------------------------------------------
; Sega Space Harrier Road / Ground Hardware RAM ($00C68000 - $00C687FF)
; -----------------------------------------------------------------------------
HW_RoadLineMapRAM            equ     $00C68000  ; Road HW scanline-to-depth-row map (256 words / 512 bytes)
HW_RoadLineMapRAM_Odd        equ     $00C68001  ; Road HW RAM odd byte-lane base (for RAM test)
HW_RoadHScrollRAM            equ     $00C68200  ; Road HW horizontal scroll offset table (256 words / 512 bytes)
HW_RoadColorRAM              equ     $00C68400  ; Road HW depth gradient / palette index table (256 words / 512 bytes)
HW_RoadStripeRAM             equ     $00C68600  ; Road HW checkerboard stripe pattern table (256 words / 512 bytes)

; -----------------------------------------------------------------------------
; Shared Main/Sub CPU RAM ($00C7C000 - $00C7FFFF <-> Main CPU $124000 - $127FFF)
; -----------------------------------------------------------------------------
ShRAM_GroundHeight           equ     $00C7C002  ; Main $124002 (.w): Visible ground height in scanlines (0..$E0)
ShRAM_HorizonY               equ     $00C7C004  ; Main $124004 (.w): Computed horizon Y scanline (sky height)
ShRAM_LateralScrollVel       equ     $00C7C006  ; Main $124006 (.w): Ground horizontal scroll velocity (signed)
ShRAM_ScrollPhaseZ           equ     $00C7C00A  ; Main $12400A (.w): Ground checkerboard Z scroll phase (bits 4..0 = frame)
ShRAM_CeilingModeFlag        equ     $00C7C00C  ; Main $12400C (.b): Nonzero enables dual ground+ceiling split-horizon mode
ShRAM_CeilingGapRows         equ     $00C7C00D  ; Main $12400D (.b): Scanline gap between floor & ceiling horizons
ShRAM_NearPlaneDeltaX        equ     $00C7C00E  ; Main $12400E (.w): Computed near-plane horizontal pan delta X
ShRAM_CameraPanTarget        equ     $00C7C01C  ; Main $12401C (.w): Target horizontal camera pan offset
ShRAM_CameraPanCurrent       equ     $00C7C01E  ; Main $12401E (.w): Smoothed current camera pan offset
ShRAM_DepthWindowMin         equ     $00C7C0E2  ; Main $1240E2 (.w): Ceiling mode visible depth row min clamp
ShRAM_DepthWindowMax         equ     $00C7C0E4  ; Main $1240E4 (.w): Ceiling mode visible depth row max clamp
ShRAM_PriorityMaskFlag       equ     $00C7C118  ; Main $124118 (.w): Nonzero enables 3-band road priority bit masking
ShRAM_CmdClearHScroll        equ     $00C7C300  ; Main $124300 (.b): Request flag to zero HW_RoadHScrollRAM ($C68200)
ShRAM_CmdClearColor          equ     $00C7C301  ; Main $124301 (.b): Request flag to zero HW_RoadColorRAM ($C68400)
ShRAM_CmdClearLineMap        equ     $00C7C302  ; Main $124302 (.b): Request flag to zero HW_RoadLineMapRAM ($C68000)
ShRAM_CmdInitGradient        equ     $00C7C303  ; Main $124303 (.b): Request flag to rebuild HW_RoadColorRAM gradient
ShRAM_WatchdogFlag           equ     $00C7C304  ; Main $124304 (.w): Watchdog heartbeat (Main writes $5555, Sub clears)
ShRAM_SelfTestCmd            equ     $00C7C3F0  ; Main $1243F0 (.w): Self-test trigger ($5555 = run, $AAAA = done)
ShRAM_TestRes_OddROM         equ     $00C7C3F2  ; Main $1243F2 (.w): Odd EPROM CRC-16 result ($5555=OK, $AAAA=NG)
ShRAM_TestRes_EvenROM        equ     $00C7C3F4  ; Main $1243F4 (.w): Even EPROM CRC-16 result ($5555=OK, $AAAA=NG)
ShRAM_TestRes_OddRAM         equ     $00C7C3F6  ; Main $1243F6 (.w): Road RAM odd-lane test result ($5555=OK, $AAAA=NG)
ShRAM_TestRes_EvenRAM        equ     $00C7C3F8  ; Main $1243F8 (.w): Road RAM even-lane test result ($5555=OK, $AAAA=NG)
SubRAM_ScrollAccum           equ     $00C7E800  ; Main $126800 (256.l): Per-depth-row 32-bit fixed-point X scroll accumulators
SubRAM_ScrollPixels          equ     $00C7EC00  ; Main $126C00 (256.w): Per-depth-row signed integer X scroll offsets
SubRAM_LineMapBuf            equ     $00C7F000  ; Main $127000 (256.w): Staging buffer for HW_RoadLineMapRAM ($C68000)
SubRAM_HScrollBuf            equ     $00C7F200  ; Main $127200 (256.w): Staging buffer for HW_RoadHScrollRAM ($C68200)
ShRAM_ShadowYTable           equ     $00C7F400  ; Main $127400 (222.w): Ground shadow Y-to-horizon lookup table for Main CPU
SubRAM_VBlankFlag            equ     $00C7F800  ; Main $127800 (.w): VBlank sync counter (decremented by IRQ4, cleared by main loop)
SubRAM_StackTop              equ     $00C7FE00  ; Sub-CPU User/Runtime Stack Pointer base
SubRAM_InitSSP               equ     $00C80000  ; Sub-CPU Initial Supervisor Stack Pointer (Vector 0)


; -----------------------------------------------------------------------------
; DATA / TABLE: Vector_Table ($000000)
; M68000 Exception Vector Table ($000000..$0003FF)
; -----------------------------------------------------------------------------
Vector_Table:
                dc.l    SubRAM_InitSSP                  ; Vec  0 ($00): Reset: Initial Supervisor Stack Pointer (SSP = $00C80000)
                dc.l    Reset_Entry                     ; Vec  1 ($04): Reset: Initial Program Counter (PC = Reset_Entry $00001000)
                dc.l    Ice_BusError_Handler            ; Vec  2 ($08): Bus Error
                dc.l    Ice_AddressError_Handler        ; Vec  3 ($0C): Address Error
                dc.l    Ice_IllegalInst_Handler         ; Vec  4 ($10): Illegal Instruction
                dc.l    Ice_ZeroDivide_Handler          ; Vec  5 ($14): Integer Divide by Zero
                dc.l    Ice_CHK_Handler                 ; Vec  6 ($18): CHK Instruction
                dc.l    Ice_TRAPV_Handler               ; Vec  7 ($1C): TRAPV Instruction
                dc.l    Ice_PrivViolation_Handler       ; Vec  8 ($20): Privilege Violation
                dc.l    Ice_Trace_Handler               ; Vec  9 ($24): Trace
                dc.l    Ice_Line1010_Handler            ; Vec 10 ($28): Line 1010 Emulator
                dc.l    Ice_Line1111_Handler            ; Vec 11 ($2C): Line 1111 Emulator
                dc.l    $FFFFFFFF                       ; Vec 12 ($30): Reserved Vector #12 ($30)
                dc.l    $FFFFFFFF                       ; Vec 13 ($34): Reserved Vector #13 ($34)
                dc.l    $FFFFFFFF                       ; Vec 14 ($38): Reserved Vector #14 ($38)
                dc.l    $FFFFFFFF                       ; Vec 15 ($3C): Reserved Vector #15 ($3C)
                dc.l    $FFFFFFFF                       ; Vec 16 ($40): Reserved Vector #16 ($40)
                dc.l    $FFFFFFFF                       ; Vec 17 ($44): Reserved Vector #17 ($44)
                dc.l    $FFFFFFFF                       ; Vec 18 ($48): Reserved Vector #18 ($48)
                dc.l    $FFFFFFFF                       ; Vec 19 ($4C): Reserved Vector #19 ($4C)
                dc.l    $FFFFFFFF                       ; Vec 20 ($50): Reserved Vector #20 ($50)
                dc.l    $FFFFFFFF                       ; Vec 21 ($54): Reserved Vector #21 ($54)
                dc.l    $FFFFFFFF                       ; Vec 22 ($58): Reserved Vector #22 ($58)
                dc.l    $FFFFFFFF                       ; Vec 23 ($5C): Reserved Vector #23 ($5C)
                dc.l    Unused_IRQ_Handler              ; Vec 24 ($60): Spurious Interrupt
                dc.l    Unused_IRQ_Handler              ; Vec 25 ($64): Level 1 Interrupt Autovector
                dc.l    Unused_IRQ_Handler              ; Vec 26 ($68): Level 2 Interrupt Autovector
                dc.l    Unused_IRQ_Handler              ; Vec 27 ($6C): Level 3 Interrupt Autovector
                dc.l    VBlank_IRQ4_Handler             ; Vec 28 ($70): Level 4 Interrupt Autovector (VBlank_IRQ4_Handler)
                dc.l    Unused_IRQ_Handler              ; Vec 29 ($74): Level 5 Interrupt Autovector
                dc.l    Unused_IRQ_Handler              ; Vec 30 ($78): Level 6 Interrupt Autovector
                dc.l    Ice_NMI_IRQ7_Handler            ; Vec 31 ($7C): Level 7 Interrupt Autovector (NMI -> Ice_NMI_IRQ7_Handler)
                dc.l    Unused_IRQ_Handler              ; Vec 32 ($80): TRAP #00 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 33 ($84): TRAP #01 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 34 ($88): TRAP #02 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 35 ($8C): TRAP #03 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 36 ($90): TRAP #04 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 37 ($94): TRAP #05 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 38 ($98): TRAP #06 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 39 ($9C): TRAP #07 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 40 ($A0): TRAP #08 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 41 ($A4): TRAP #09 Vector
                dc.l    Trap10_SetIPL                   ; Vec 42 ($A8): TRAP #10 Vector (Set IPL -> Trap10_SetIPL)
                dc.l    Unused_IRQ_Handler              ; Vec 43 ($AC): TRAP #11 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 44 ($B0): TRAP #12 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 45 ($B4): TRAP #13 Vector
                dc.l    Unused_IRQ_Handler              ; Vec 46 ($B8): TRAP #14 Vector
                dc.l    Ice_Trap15_Breakpoint           ; Vec 47 ($BC): TRAP #15 Vector (Debugger Breakpoint -> Ice_Trap15_Breakpoint)

; -----------------------------------------------------------------------------
; User Interrupt Vectors / Unused Vector Space ($0000C0..$0003FF)
; -----------------------------------------------------------------------------
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0800FFFF, $0000FFFF, $0000F7FF
                dc.l    $F7FF0000, $EFFF0000, $F7FF0000, $FFFF0800, $FFFF0000, $F7FF0000, $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF0002, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0002FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000F7FF, $0000FFBF, $0000FFBF
                dc.l    $0000FFFF, $0000FFBF, $0000DFFF, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000F7FF, $0000F7FF, $0000F7BF
                dc.l    $0000F7FF, $0000FFFF, $0000DFFF, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $F7FF0000
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $0000FFFF, $0000F7FF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $0000FFBF, $0000F7FF, $0000FFFF, $FFFF0000, $DFFF0000, $FFFF0000, $FFFF0000, $DFFF0000
                dc.l    $FFFF0000, $F7FF0000, $FFFF0000, $0000DFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000F7FF
                dc.l    $0000F7FF, $0000EFFF, $0000FFFF, $D7FF0000, $F7FF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $F7FF0000, $E7FF0800, $B7FF0000, $0000FFFF, $0000FFFF, $0002FFFF
                dcb.l   5, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $0000DFFF, $0000FFFF, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000

; =============================================================================
; SUBROUTINE / HANDLER: Ice_NMI_IRQ7_Handler ($000400)
; Description: Sega ICE Monitor Level 7 NMI entry: ignores NMI if PC is already inside monitor ($400..$7FE), else saves CPU state
; XREF: $00007C (vec), $0004B0 (branch), $00050E (branch), $000536 (branch), $000556 (branch), $00057A (branch), $0005A0 (branch), $0005CA (branch), ... (+3 more)
; =============================================================================
Ice_NMI_IRQ7_Handler:
                cmpi.l  #$00000400,$2(sp)
                bmi.w   Ice_SaveContext
                cmpi.l  #$000007FE,$2(sp)
                bpl.w   Ice_SaveContext
                rte
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_SaveContext ($00041A)
; Description: Saves PC, SR, D0-D7/A0-A7, and USP into Monitor RAM ($000800..$00084B)
; XREF: $000408 (branch), $000414 (branch)
; =============================================================================
Ice_SaveContext:
                bclr    #$0,(Ice_FaultStatusWord).l

Ice_SaveContext_Loop:                                   ; XREF: $0004C4 (branch)
                move.w  (sp)+,(Ice_SavedSR).l
                move.w  (sp)+,(Ice_SavedPC_Lo).l
                move.w  (sp)+,(Ice_Workspace_RAM_Image).l

Ice_SaveContext_Skip:                                   ; XREF: $00064C (ref)
                movem.l d0-d7/a0-sp,(Ice_SavedRegs_D0A7).l
                move.w  sr,d0
                btst    #$D,d0
                bne.w   Ice_SaveUSP
                move.l  #Str_Ice_EntryUserMode,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_EnterCommandLoop
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_EntryUserMode ($000454)
; ICE Monitor error string: 'Error! Entry Mode=User'
; XREF: $000446 (ref)
; -----------------------------------------------------------------------------
Str_Ice_EntryUserMode:
                dc.b    $16, 'Error! Entry Mode=User', $00 ; Pascal string (len=22, even-aligned)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_SaveUSP ($00046C)
; Description: Saves User Stack Pointer (USP) to $000848 when exception occurred in Supervisor mode
; XREF: $000442 (branch)
; =============================================================================
Ice_SaveUSP:
                move.l  usp,a0
                move.l  a0,(Ice_SavedUSP).l
                bra.w   Ice_EnterCommandLoop
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_RestoreInterruptMask ($000478)
; Description: Copies saved interrupt mask bits from $000804 into SR
; =============================================================================
Ice_RestoreInterruptMask:
                move.w  (Ice_SavedSR).l,d0
                ori.w   #$F8FF,d0
                move.w  sr,d1
                and.w   d1,d0
                move.w  d0,sr
; =============================================================================
; SUBROUTINE / HANDLER: Ice_EnterCommandLoop ($000488)
; Description: Byte-swaps saved register block and enters ICE Monitor command loop
; XREF: $000450 (branch), $000474 (branch)
; =============================================================================
Ice_EnterCommandLoop:
                lea     (Ice_EnterCommandLoop2).l,a6
                jmp     (Ice_SwapRegisterWords).l
; -----------------------------------------------------------------------------


Ice_EnterCommandLoop2:                                  ; XREF: $000488 (ref)
                bra.w   Ice_CommandLoop_Loop
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_BusAddrError_Pop ($000498)
; Description: Pops extra 4-word 68000 Bus/Address Error stack frame to $000860..$000866 before saving context
; XREF: $0004D2 (branch), $0004EE (branch)
; =============================================================================
Ice_BusAddrError_Pop:
                move.w  (sp)+,(Ice_FaultStatusWord).l
                move.w  (sp)+,(Ice_FaultAccessAddr_Hi).l
                move.w  (sp)+,(Ice_FaultAccessAddr_Lo).l
                move.w  (sp)+,(Ice_FaultInstrReg).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Trap15_Breakpoint ($0004B4)
; Description: TRAP #15 Breakpoint handler: sets breakpoint flag at $000860, backs up PC by 2, and enters monitor
; XREF: $0000BC (vec)
; =============================================================================
Ice_Trap15_Breakpoint:
                bset    #$0,(Ice_FaultStatusWord).l
                subi.l  #$00000002,$2(sp)
                bra.w   Ice_SaveContext_Loop
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_BusError_Handler ($0004C8)
; Description: Vector 2: Bus Error exception handler
; XREF: $000008 (vec)
; =============================================================================
Ice_BusError_Handler:
                move.l  #Str_Ice_BusError,(Ice_ExceptionMsgPtr).l
                bra.s   Ice_BusAddrError_Pop
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_BusError ($0004D4)
; ICE Monitor exception string: '---Bus Error---'
; XREF: $0004C8 (ref)
; -----------------------------------------------------------------------------
Str_Ice_BusError:
                dc.b    $0F, '---Bus Error---' ; Pascal string (len=15)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_AddressError_Handler ($0004E4)
; Description: Vector 3: Address Error exception handler
; XREF: $00000C (vec)
; =============================================================================
Ice_AddressError_Handler:
                move.l  #Str_Ice_AddressError,(Ice_ExceptionMsgPtr).l
                bra.s   Ice_BusAddrError_Pop
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_AddressError ($0004F0)
; ICE Monitor exception string: '---Address Error---'
; XREF: $0004E4 (ref)
; -----------------------------------------------------------------------------
Str_Ice_AddressError:
                dc.b    $13, '---Address Error---' ; Pascal string (len=19)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_IllegalInst_Handler ($000504)
; Description: Vector 4: Illegal Instruction exception handler
; XREF: $000010 (vec)
; =============================================================================
Ice_IllegalInst_Handler:
                move.l  #Str_Ice_IllegalInst,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_IllegalInst ($000512)
; ICE Monitor exception string: '---Illegal Instruction---'
; XREF: $000504 (ref)
; -----------------------------------------------------------------------------
Str_Ice_IllegalInst:
                dc.b    $19, '---Illegal Instruction---' ; Pascal string (len=25)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_ZeroDivide_Handler ($00052C)
; Description: Vector 5: Zero Divide exception handler
; XREF: $000014 (vec)
; =============================================================================
Ice_ZeroDivide_Handler:
                move.l  #Str_Ice_ZeroDivide,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_ZeroDivide ($00053A)
; ICE Monitor exception string: '---Zero Divide---'
; XREF: $00052C (ref)
; -----------------------------------------------------------------------------
Str_Ice_ZeroDivide:
                dc.b    $11, '---Zero Divide---' ; Pascal string (len=17)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_CHK_Handler ($00054C)
; Description: Vector 6: CHK Instruction exception handler
; XREF: $000018 (vec)
; =============================================================================
Ice_CHK_Handler:
                move.l  #Str_Ice_CHK,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_CHK ($00055A)
; ICE Monitor exception string: '---CHK Instruction---'
; XREF: $00054C (ref)
; -----------------------------------------------------------------------------
Str_Ice_CHK:
                dc.b    $15, '---CHK Instruction---' ; Pascal string (len=21)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_TRAPV_Handler ($000570)
; Description: Vector 7: TRAPV Instruction exception handler
; XREF: $00001C (vec)
; =============================================================================
Ice_TRAPV_Handler:
                move.l  #Str_Ice_TRAPV,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_TRAPV ($00057E)
; ICE Monitor exception string: '---TRAPV Instruction---'
; XREF: $000570 (ref)
; -----------------------------------------------------------------------------
Str_Ice_TRAPV:
                dc.b    $17, '---TRAPV Instruction---' ; Pascal string (len=23)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_PrivViolation_Handler ($000596)
; Description: Vector 8: Privilege Violation exception handler
; XREF: $000020 (vec)
; =============================================================================
Ice_PrivViolation_Handler:
                move.l  #Str_Ice_PrivViolation,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_PrivViolation ($0005A4)
; ICE Monitor exception string: '---Privilege  Violation--- '
; XREF: $000596 (ref)
; -----------------------------------------------------------------------------
Str_Ice_PrivViolation:
                dc.b    $1B, '---Privilege  Violation--- ' ; Pascal string (len=27)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Trace_Handler ($0005C0)
; Description: Vector 9: Trace exception handler
; XREF: $000024 (vec)
; =============================================================================
Ice_Trace_Handler:
                move.l  #Str_Ice_Trace,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_Trace ($0005CE)
; ICE Monitor exception string: '---Trace---'
; XREF: $0005C0 (ref)
; -----------------------------------------------------------------------------
Str_Ice_Trace:
                dc.b    $0B, '---Trace---' ; Pascal string (len=11)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Line1010_Handler ($0005DA)
; Description: Vector 10: Line 1010 Emulator exception handler
; XREF: $000028 (vec)
; =============================================================================
Ice_Line1010_Handler:
                move.l  #Str_Ice_Line1010,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_Line1010 ($0005E8)
; ICE Monitor exception string: '---1010 Exception---'
; XREF: $0005DA (ref)
; -----------------------------------------------------------------------------
Str_Ice_Line1010:
                dc.b    $14, '---1010 Exception---', $00 ; Pascal string (len=20, even-aligned)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Line1111_Handler ($0005FE)
; Description: Vector 11: Line 1111 Emulator exception handler
; XREF: $00002C (vec)
; =============================================================================
Ice_Line1111_Handler:
                move.l  #Str_Ice_Line1111,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_Line1111 ($00060C)
; ICE Monitor exception string: '---1111 Exception---'
; XREF: $0005FE (ref)
; -----------------------------------------------------------------------------
Str_Ice_Line1111:
                dc.b    $14, '---1111 Exception---', $00 ; Pascal string (len=20, even-aligned)

; =============================================================================
; SUBROUTINE / HANDLER: Ice_ColdInit ($000622)
; Description: Initializes ICE Monitor workspace ($000800..$000868) and default register state
; =============================================================================
Ice_ColdInit:
                move.w  sr,-(sp)
                bra.w   Ice_NMI_IRQ7_Handler
; -----------------------------------------------------------------------------

                clr.l   (Ice_ExceptionMsgPtr).l
                lea     (Ice_Workspace_RAM_Image).l,a0

Ice_ColdInit_Loop:                                      ; XREF: $00063C (branch)
                clr.w   (a0)+
                cmpa.l  #$00000844,a0
                bcs.s   Ice_ColdInit_Loop
                move.l  sp,usp
                move.l  sp,(Ice_SavedSSP).l
                move.l  sp,(Ice_SavedUSP).l
                move.l  #Ice_SaveContext_Skip,d0
                swap    d0
                move.l  d0,(Ice_Workspace_RAM_Image).l
                move.w  #$2700,(Ice_SavedSR).l
                bclr    #$0,(Ice_FaultStatusWord).l
                lea     (Ice_CommandLoop).l,a6
                jmp     (Ice_SwapRegisterWords).l
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_CommandLoop ($000676)
; Description: Polls monitor command mailbox ($000868) and dispatches host debugger commands (0..3)
; XREF: $00066A (ref), $0006F2 (branch), $000714 (branch), $00078E (branch), $0007B8 (branch), $0007C4 (branch), $0007DC (branch), $0007E8 (branch)
; =============================================================================
Ice_CommandLoop:
                clr.w   (Ice_CommandCode).l

Ice_CommandLoop_Loop:                                   ; XREF: $000494 (branch), $000682 (branch), $0006AA (branch), $0006E2 (branch), $0006FC (branch)
                move.w  (Ice_CommandCode).l,d0
                bpl.s   Ice_CommandLoop_Loop
                andi.w  #$00FF,d0
                lea     (Tbl_Ice_CommandDispatch).l,a0

Ice_CommandLoop_Loop2:                                  ; XREF: $0006A0 (branch)
                cmp.b   (a0),d0
                beq.w   Ice_CommandLoop_Skip
                adda.l  #$00000004,a0
                cmpa.l  #$000007FE,a0
                bcs.s   Ice_CommandLoop_Loop2
                bclr    #$7,(Ice_CommandCode).l
                bra.s   Ice_CommandLoop_Loop
; -----------------------------------------------------------------------------


Ice_CommandLoop_Skip:                                   ; XREF: $000690 (branch)
                move.l  (a0),d1
                andi.l  #$00FFFFFF,d1
                movea.l d1,a0
                jmp     (a0)
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_SwapRegisterWords ($0006B8)
; Description: Swaps 16-bit halves of all 16 saved 32-bit registers in $000808..$00084B
; XREF: $00048E (branch), $000670 (branch), $00073C (branch)
; =============================================================================
Ice_SwapRegisterWords:
                lea     (Ice_SavedRegs_D0A7).l,a0

Ice_SwapRegisterWords_Loop:                             ; XREF: $0006CA (branch)
                move.l  (a0),d0
                swap    d0
                move.l  d0,(a0)+
                cmpa.l  #$0000084C,a0
                bcs.s   Ice_SwapRegisterWords_Loop
                jmp     (a6)
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Cmd0_QueryStatus ($0006CE)
; Description: Monitor Command 0: checks breakpoint status or returns exception message pointer
; XREF: $0007F2 (tbl)
; =============================================================================
Ice_Cmd0_QueryStatus:
                btst    #$0,(Ice_FaultStatusWord).l
                beq.w   Ice_Cmd0_QueryStatus_Skip
                move.w  #$0002,(Ice_CommandCode).l
                bra.s   Ice_CommandLoop_Loop
; -----------------------------------------------------------------------------


Ice_Cmd0_QueryStatus_Skip:                              ; XREF: $0006D6 (branch)
                move.l  (Ice_ExceptionMsgPtr).l,d0
                swap    d0
                move.l  d0,(Ice_CmdParam).l
                beq.s   Ice_CommandLoop
                move.w  #$0001,(Ice_CommandCode).l
                bra.w   Ice_CommandLoop_Loop
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Cmd1_ResumeExec ($000700)
; Description: Monitor Command 1: restores USP, D0-D7/A0-A7, PC, and SR from $000800..$00084B and executes RTE
; XREF: $0007F6 (tbl)
; =============================================================================
Ice_Cmd1_ResumeExec:
                move.w  sr,d0
                btst    #$D,d0
                bne.w   Ice_Cmd1_ResumeExec_Skip
                move.l  #Str_Ice_RunAborted,(Ice_ExceptionMsgPtr).l
                bra.w   Ice_CommandLoop
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / STRING: Str_Ice_RunAborted ($000718)
; ICE Monitor error string: 'Run Aborted! Mode=User'
; XREF: $00070A (ref)
; -----------------------------------------------------------------------------
Str_Ice_RunAborted:
                dc.b    $16, 'Run Aborted! Mode=User', $00 ; Pascal string (len=22, even-aligned)


Ice_Cmd1_ResumeExec_Skip:                               ; XREF: $000706 (branch)
                clr.l   (Ice_ExceptionMsgPtr).l
                lea     (Ice_ResumeUserProgram).l,a6
                jmp     (Ice_SwapRegisterWords).l
; -----------------------------------------------------------------------------


Ice_ResumeUserProgram:                                  ; XREF: $000736 (ref)
                movea.l (Ice_SavedUSP).l,a0
                move.l  a0,usp
                movem.l (Ice_SavedRegs_D0A7).l,d0-d7/a0-sp
                move.w  (Ice_Workspace_RAM_Image).l,-(sp)
                move.w  (Ice_SavedPC_Lo).l,-(sp)
                move.w  (Ice_SavedSR).l,-(sp)
                clr.w   (Ice_CommandCode).l
                rte
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Cmd2_BlockCopy ($00076C)
; Description: Monitor Command 2: copies D3 bytes from ($00086C) to ($000870)
; XREF: $0007EE (tbl)
; =============================================================================
Ice_Cmd2_BlockCopy:
                move.w  (Ice_CmdParam).l,d3
                move.l  (Ice_CmdAddress).l,d2
                swap    d2
                movea.l d2,a0
                move.l  (Ice_CmdLength).l,d2
                swap    d2
                movea.l d2,a1

Ice_Cmd2_BlockCopy_Loop:                                ; XREF: $00078C (branch)
                move.b  (a0)+,(a1)+
                subi.w  #$0001,d3
                bne.s   Ice_Cmd2_BlockCopy_Loop
                jmp     (Ice_CommandLoop).l
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Ice_Cmd3_ReadWriteMem ($000794)
; Description: Monitor Command 3: reads or writes a byte or word at address ($00086C)
; XREF: $0007FA (tbl)
; =============================================================================
Ice_Cmd3_ReadWriteMem:
                movea.w (Ice_CmdAddress).l,a0
                btst    #$0,(Ice_CmdFlags).l
                bne.w   Ice_Cmd3_Write
                btst    #$1,(Ice_CmdFlags).l
                bne.w   Ice_Cmd3_ReadWord
                move.b  (a0),(Ice_CmdDataByte).l
                jmp     (Ice_CommandLoop).l
; -----------------------------------------------------------------------------


Ice_Cmd3_ReadWord:                                      ; XREF: $0007AE (branch)
                move.w  (a0),(Ice_CmdDataWord).l
                jmp     (Ice_CommandLoop).l
; -----------------------------------------------------------------------------


Ice_Cmd3_Write:                                         ; XREF: $0007A2 (branch)
                btst    #$1,(Ice_CmdFlags).l
                bne.w   Ice_Cmd3_WriteWord
                move.b  (Ice_CmdDataByte).l,(a0)
                jmp     (Ice_CommandLoop).l
; -----------------------------------------------------------------------------


Ice_Cmd3_WriteWord:                                     ; XREF: $0007D2 (branch)
                move.w  (Ice_CmdDataWord).l,(a0)
                jmp     (Ice_CommandLoop).l
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / TABLE: Tbl_Ice_CommandDispatch ($0007EE)
; ICE Monitor command dispatch table (Commands 0..3)
; XREF: $000688 (ref)
; -----------------------------------------------------------------------------
Tbl_Ice_CommandDispatch:
                dc.l    ($02<<24)|Ice_Cmd2_BlockCopy      ; Command 2 -> Ice_Cmd2_BlockCopy
                dc.l    ($00<<24)|Ice_Cmd0_QueryStatus    ; Command 0 -> Ice_Cmd0_QueryStatus
                dc.l    ($01<<24)|Ice_Cmd1_ResumeExec     ; Command 1 -> Ice_Cmd1_ResumeExec
                dc.l    ($03<<24)|Ice_Cmd3_ReadWriteMem   ; Command 3 -> Ice_Cmd3_ReadWriteMem
                dc.w    $004E                           ; End-of-table sentinel ($0007FE)

; -----------------------------------------------------------------------------
; DATA / IMAGE: Ice_Workspace_RAM_Image ($000800..$000873)
; ICE Monitor workspace image ($000800..$000873)
; -----------------------------------------------------------------------------
Ice_Workspace_RAM_Image:
                dc.l    $19440000, $03180000, $D5E30000, $FFFF00DE, $00000000, $FFFF0000, $00DD0000, $FFF0FFFF
                dc.l    $000C0000, $FFFFFFED, $F0010000, $F40000C7, $EE0000C7, $08517FDF, $0195FED7, $58693DFF
                dc.l    $0180FBDF, $000000C8, $FE0000C7, $00000000, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF
                dcb.l   5, $00000000

; -----------------------------------------------------------------------------
; UNUSED EPROM SPACE ($000874..$000FEF, 1916 bytes)
; Uninitialized Sega development system RAM image pattern
; -----------------------------------------------------------------------------
                dc.l    $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $FFFF0000, $FFBF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $0800F7FF, $0000FFFF, $0000FFFF, $0800FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000
                dc.l    $FFFF0000, $FFFF0800, $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF0040, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0002, $F7FF0000, $FFFF0000
                dc.l    $0000DFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $F7FF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dcb.l   4, $F7FF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF
                dc.l    $F7BF0000, $FFFF0000, $FFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $0000F7FF, $0000F7FF, $0000FFFF, $0000E7FF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000, $FFFF0000, $0000F7FF, $0000F7FF, $0000D7FF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $F7FF0000, $F7FF0000, $F7FF0800, $FFFF0000, $F7FF0000, $F7FF0800, $F7FF0000, $F7FF0000
                dcb.l   4, $0000FFFF
                dc.l    $0040FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0040, $FFFF0000, $DFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0002FFFF, $0000FFFF, $0000FFFF, $0002FFFF, $0000FFFF, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   5, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0008FFFF
                dcb.l   4, $0000FFFF
                dc.l    $0002FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dc.l    $0000DFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $D7FF0000, $FFFF0000
                dcb.l   4, $F7FF0000
                dc.l    $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000EFFF, $0000FFFF, $0000F7FF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFBF0000, $FFFF0000, $FFBF0000, $F7FF0000
                dc.l    $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000, $0800FFFF, $0000F7FF, $0000D7FF, $0000FFFF, $0000E7FF, $0000F7FF
                dc.l    $0000F7FF, $0000F7FF, $F7FF0000, $FFFF0000, $F7FF0800, $FFFF0000, $E7FF0000, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0002, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF0040, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000FEFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000F7FF, $0000F7FF, $0000DFFF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $F7FF0002, $FFFF0000, $D7FF0800, $FFFF0000, $F7FF0000, $EFFF0000, $FFFF0000, $F7FF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000F7FF, $0000DFFF, $0000FFFF
                dc.l    $FFFF0000, $F7FF0000, $DFFD0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000D7FF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $F7FF0800, $FFFF0000, $FFFF0000, $FFFF0800, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000DFFF, $0000FFFF
                dc.l    $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000F7FF, $0800FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0800, $F7FF0800, $F7FF0800, $F7FF0000, $FFFF0800, $F7FF0000, $F7FF0000, $F7FF0000
                dc.l    $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $DFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000DFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FEFF0000
                dcb.l   6, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF
                dcb.l   4, $F7FF0000

; -----------------------------------------------------------------------------
; DATA / TABLE: Tbl_SubCPU_ROM_CRC16 ($000FF0..$000FF3)
; Expected 16-bit CRC checksums for Sub-CPU Even ($0FF0) and Odd ($0FF2) EPROMs ($1000..$EFFF)
; -----------------------------------------------------------------------------
Tbl_SubCPU_ROM_CRC16:
                dc.w    $457B                           ; Even EPROM CRC-16 ($1000..$EFFC, poly $8810)
                dc.w    $D5E3                           ; Odd  EPROM CRC-16 ($1001..$EFFD, poly $8810)

; -----------------------------------------------------------------------------
; UNUSED EPROM SPACE ($000FF4..$000FFF, 12 bytes)
; Uninitialized Sega development system RAM image pattern
; -----------------------------------------------------------------------------
                dc.l    $FFFF0000, $F7FF0000, $FFFF0000

; =============================================================================
; SUBROUTINE / HANDLER: Reset_Entry ($001000)
; Description: Sub-CPU Reset entry (Vector 1): drops to User mode (SR=$0700, IPL=7) and jumps to SubCPU_ColdBoot ($001024)
; XREF: $000004 (vec), $001888 (ref), $001924 (ref)
; =============================================================================
Reset_Entry:
                pea     (SubCPU_ColdBoot).l             ; Push SubCPU_ColdBoot ($001024) as return PC
                move.w  #$0700,-(sp)                    ; Push SR = $0700 (User mode, IPL = 7 / all maskable IRQs disabled)
                rte                                     ; Pop SR & PC -> enter SubCPU_ColdBoot in User mode
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Trap10_SetIPL ($00100C)
; Description: TRAP #10 handler: sets Interrupt Priority Level (bits 10..8 of stacked SR) from D0.w bits 2..0
; XREF: $0000A8 (vec)
; =============================================================================
Trap10_SetIPL:
                andi.w  #$0007,d0                       ; Mask requested IPL to 0..7
                asl.w   #8,d0                           ; Shift IPL into SR bits 10..8
                move.w  (sp)+,d1                        ; Pop caller's stacked SR
                andi.w  #$F8FF,d1                       ; Clear old IPL bits (10..8)
                or.w    d0,d1                           ; Insert new IPL bits
                move.w  d1,-(sp)                        ; Push updated SR back onto exception frame
                rte                                     ; Return to caller with new IPL
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Unused_IRQ_Handler ($00101E)
; Description: Default handler for unused interrupts and TRAP vectors: halts CPU with STOP #$2700
; XREF: $000060 (vec), $000064 (vec), $000068 (vec), $00006C (vec), $000074 (vec), $000078 (vec), $000080 (vec), $000084 (vec), ... (+12 more)
; =============================================================================
Unused_IRQ_Handler:
                stop    #$2700                          ; Halt CPU in Supervisor mode with all IRQs masked
                rte                                     ; Return from interrupt (unreachable unless NMI)
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: SubCPU_ColdBoot ($001024)
; Description: Sub-CPU cold boot: sets stack to $C7FE00, masks IRQs, initializes Road Hardware RAM, enables VBlank IRQ (IPL=3), and enters main loop
; XREF: $001000 (ref)
; =============================================================================
SubCPU_ColdBoot:
                lea     (SubRAM_StackTop).l,sp          ; Initialize Sub-CPU User stack pointer to $00C7FE00
                moveq   #$7,d0                          ; Request IPL = 7 (disable maskable IRQs during init)
                trap    #10                             ; Apply IPL via TRAP #10
                bsr.w   Init_RoadHardwareRAM            ; Clear all Road HW RAM banks and build default depth gradient
                moveq   #$3,d0                          ; Request IPL = 3 (enable Level 4 VBlank IRQ)
                trap    #10                             ; Apply IPL via TRAP #10

SubCPU_MainLoop:                                        ; XREF: $001064 (branch)
                bsr.w   Wait_VBlank                     ; Wait for VBlank IRQ4 frame tick
                bsr.w   Build_RoadScanlineMap           ; Compute 224-scanline Road line-map table ($C7F000) & HorizonY ($C7C004)
                bsr.w   Apply_RoadPriorityMask          ; Optionally apply 3-band priority bitmask to Road line-map
                bsr.w   Update_GroundLateralScroll      ; Advance 256-row fixed-point lateral scroll accumulators ($C7E800 -> $C7EC00)
                bsr.w   Build_RoadHScrollTable          ; Convert signed pixel scroll offsets to Road HW H-Scroll values ($C7F200)
                bsr.w   Build_GroundShadowYTable        ; Build 222-entry ground shadow Y lookup table ($C7F400) for Main CPU
                bsr.w   Check_ClearRoadHScrollRAM       ; Service Main CPU request to clear HW_RoadHScrollRAM ($C68200)
                bsr.w   Check_ClearRoadColorRAM         ; Service Main CPU request to clear HW_RoadColorRAM ($C68400)
                bsr.w   Check_ClearRoadLineMapRAM       ; Service Main CPU request to clear HW_RoadLineMapRAM ($C68000)
                bsr.w   Check_InitRoadDepthGradient     ; Service Main CPU request to rebuild HW_RoadColorRAM depth gradient
                clr.w   (ShRAM_WatchdogFlag).l          ; Clear Main CPU watchdog heartbeat ($124304) to prove Sub-CPU is alive
                bra.s   SubCPU_MainLoop                 ; Loop forever (1 iteration per VBlank)
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Check_ClearRoadHScrollRAM ($001066)
; Description: If Main CPU set ShRAM_CmdClearHScroll ($C7C300), zeroes HW_RoadHScrollRAM ($C68200..$C683FF) and clears flag
; XREF: $00104E (call)
; =============================================================================
Check_ClearRoadHScrollRAM:
                tst.b   (ShRAM_CmdClearHScroll).l       ; Check Main CPU clear H-Scroll RAM request
                beq.w   ClearRoadHScrollRAM_Done

ClearRoadHScrollRAM_Exec:                               ; XREF: $001126 (call)
                lea     (HW_RoadHScrollRAM).l,a0        ; Point A0 to HW_RoadHScrollRAM ($C68200)
                move.w  #$007F,d0                       ; 128 longwords = 512 bytes

ClearRoadHScrollRAM_Loop:                               ; XREF: $00107C (branch)
                clr.l   (a0)+                           ; Zero 4 bytes
                dbf     d0,ClearRoadHScrollRAM_Loop
                clr.b   (ShRAM_CmdClearHScroll).l       ; Acknowledge request by clearing flag

ClearRoadHScrollRAM_Done:                               ; XREF: $00106C (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Check_ClearRoadColorRAM ($001088)
; Description: If Main CPU set ShRAM_CmdClearColor ($C7C301), zeroes HW_RoadColorRAM ($C68400..$C685FF) and clears flag
; XREF: $001052 (call)
; =============================================================================
Check_ClearRoadColorRAM:
                tst.b   (ShRAM_CmdClearColor).l         ; Check Main CPU clear Color RAM request
                beq.w   ClearRoadColorRAM_Done

ClearRoadColorRAM_Exec:                                 ; XREF: $00112A (call)
                lea     (HW_RoadColorRAM).l,a0          ; Point A0 to HW_RoadColorRAM ($C68400)
                move.w  #$007F,d0                       ; 128 longwords = 512 bytes

ClearRoadColorRAM_Loop:                                 ; XREF: $00109E (branch)
                clr.l   (a0)+                           ; Zero 4 bytes
                dbf     d0,ClearRoadColorRAM_Loop
                clr.b   (ShRAM_CmdClearColor).l         ; Acknowledge request by clearing flag

ClearRoadColorRAM_Done:                                 ; XREF: $00108E (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Check_ClearRoadLineMapRAM ($0010AA)
; Description: If Main CPU set ShRAM_CmdClearLineMap ($C7C302), zeroes HW_RoadLineMapRAM ($C68000..$C681FF) and clears flag
; XREF: $001056 (call)
; =============================================================================
Check_ClearRoadLineMapRAM:
                tst.b   (ShRAM_CmdClearLineMap).l       ; Check Main CPU clear Line-Map RAM request
                beq.w   ClearRoadLineMapRAM_Done

ClearRoadLineMapRAM_Exec:                               ; XREF: $001130 (call)
                lea     (HW_RoadLineMapRAM).l,a0        ; Point A0 to HW_RoadLineMapRAM ($C68000)
                move.w  #$007F,d0                       ; 128 longwords = 512 bytes

ClearRoadLineMapRAM_Loop:                               ; XREF: $0010C0 (branch)
                clr.l   (a0)+                           ; Zero 4 bytes
                dbf     d0,ClearRoadLineMapRAM_Loop
                clr.b   (ShRAM_CmdClearLineMap).l       ; Acknowledge request by clearing flag

ClearRoadLineMapRAM_Done:                               ; XREF: $0010B0 (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Check_InitRoadDepthGradient ($0010CC)
; Description: If Main CPU set ShRAM_CmdInitGradient ($C7C303), fills HW_RoadColorRAM ($C68400) with 256 packed depth-gradient words (0..$3F) and clears flag
; XREF: $00105A (call)
; =============================================================================
Check_InitRoadDepthGradient:
                tst.b   (ShRAM_CmdInitGradient).l       ; Check Main CPU init depth gradient request
                beq.w   InitRoadDepthGradient_Done

InitRoadDepthGradient_Exec:                             ; XREF: $00112E (call)
                lea     (HW_RoadColorRAM).l,a0          ; Point A0 to HW_RoadColorRAM ($C68400)
                move.w  #$00FF,d0                       ; 256 words = 512 bytes
                moveq   #$0,d3                          ; Start depth counter D3 = 0

InitRoadDepthGradient_Loop:                             ; XREF: $0010F8 (branch)
                move.w  d3,d1                           ; D1 = D3 >> 1 (color index 0..$3F, 2 scanlines per step)
                asr.w   #1,d1
                move.w  d1,d2                           ; Pack D1 into both high and low bytes: (D1 << 8) | D1
                asl.w   #8,d2
                or.w    d1,d2
                move.w  d2,(a0)+                        ; Write packed color/gradient word to HW_RoadColorRAM
                cmpi.w  #$007E,d3                       ; Clamp depth counter at $7E (max color index $3F)
                beq.w   InitRoadDepthGradient_Next
                addq.w  #1,d3                           ; Increment depth counter if < $7E

InitRoadDepthGradient_Next:                             ; XREF: $0010F2 (branch)
                dbf     d0,InitRoadDepthGradient_Loop
                clr.b   (ShRAM_CmdInitGradient).l       ; Acknowledge request by clearing flag

InitRoadDepthGradient_Done:                             ; XREF: $0010D2 (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: VBlank_IRQ4_Handler ($001104)
; Description: Level 4 VBlank IRQ: copies staging buffers & checkerboard stripe frame to Road Hardware RAM, runs self-test if requested, and signals main loop
; XREF: $000070 (vec)
; =============================================================================
VBlank_IRQ4_Handler:
                movem.l d0-d7/a0-a6,-(sp)               ; Save all working registers on stack
                bsr.w   Copy_RoadHScrollToHW            ; DMA-copy H-Scroll staging buffer ($C7F200) -> HW_RoadHScrollRAM ($C68200)
                bsr.w   Copy_RoadStripePatternToHW      ; DMA-copy current checkerboard frame -> HW_RoadStripeRAM ($C68600)
                bsr.w   Copy_RoadLineMapToHW            ; DMA-copy Line-Map staging buffer ($C7F000) -> HW_RoadLineMapRAM ($C68000)
                bsr.w   Check_SubCPU_SelfTest           ; Check if Main CPU requested Sub-CPU ROM/RAM self-test ($5555)
                subi.w  #$0001,(SubRAM_VBlankFlag).l    ; Decrement VBlank flag ($C7F800) to wake SubCPU_MainLoop
                movem.l (sp)+,d0-d7/a0-a6               ; Restore registers
                rte                                     ; Return from VBlank interrupt
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Init_RoadHardwareRAM ($001126)
; Description: Cold-boot Road Hardware RAM initializer: clears H-Scroll, Color, and Line-Map RAM and loads initial depth gradient
; XREF: $00102E (call)
; =============================================================================
Init_RoadHardwareRAM:
                bsr.w   ClearRoadHScrollRAM_Exec        ; Clear HW_RoadHScrollRAM ($C68200)
                bsr.w   ClearRoadColorRAM_Exec          ; Clear HW_RoadColorRAM ($C68400)
                bsr.s   InitRoadDepthGradient_Exec      ; Populate HW_RoadColorRAM ($C68400) with default depth gradient
                bsr.s   ClearRoadLineMapRAM_Exec        ; Clear HW_RoadLineMapRAM ($C68000)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Wait_VBlank ($001134)
; Description: Spins until VBlank_IRQ4_Handler decrements SubRAM_VBlankFlag ($C7F800), then clears it
; XREF: $001036 (call), $00113A (branch)
; =============================================================================
Wait_VBlank:
                tst.w   (SubRAM_VBlankFlag).l           ; Poll VBlank sync flag until nonzero
                beq.s   Wait_VBlank
                clr.w   (SubRAM_VBlankFlag).l           ; Acknowledge VBlank by clearing flag
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Build_RoadScanlineMap ($001144)
; Description: Builds 224-scanline Road HW line-map in SubRAM_LineMapBuf ($C7F000). Handles both Ceiling/Split-Horizon mode ($C7C00C != 0) and Normal Ground mode ($C7C00C == 0)
; XREF: $00103A (call)
; =============================================================================
Build_RoadScanlineMap:
                tst.b   (ShRAM_CeilingModeFlag).l       ; Check if Ceiling/Split-Horizon mode is enabled ($C7C00C)
                beq.w   Build_RoadScanlineMap_Normal    ; If 0, jump to Normal single-horizon ground mode ($001284)
                lea     (SubRAM_LineMapBuf).l,a0        ; A0 = base of SubRAM_LineMapBuf ($C7F000)
                move.w  #$00E0,d0                       ; D0 = 224 ($E0) - ShRAM_GroundHeight -> horizon scanline index
                sub.w   (ShRAM_GroundHeight).l,d0
                add.w   d0,d0                           ; Convert scanline index to word offset (* 2)
                adda.w  d0,a0                           ; A0 = pointer to horizon scanline (walks downward for floor)
                lea     (a0),a1                         ; A1 = pointer to horizon scanline (walks upward for gap & ceiling)
                move.w  #$00FF,d4                       ; D4 = $00FF (maximum road texture depth row index)
                move.w  (ShRAM_DepthWindowMin).l,d2     ; D2 = ShRAM_DepthWindowMin (lower visible depth clamp)
                move.w  (ShRAM_DepthWindowMax).l,d7     ; D7 = ShRAM_DepthWindowMax (upper visible depth clamp)
                move.w  #$0400,d5                       ; D5 = $0400 (Road HW enable / priority bit for visible road rows)
                moveq   #$8,d6                          ; D6 = 8 (fixed-point fractional shift count)
                move.w  #$00DF,d3                       ; D3 = 223 ($DF) remaining screen scanlines counter
                move.w  (ShRAM_GroundHeight).l,d0       ; D0 = ShRAM_GroundHeight (floor scanline count)
                beq.w   NormalMode_FillSky              ; If ground height == 0, fill entire screen with sky ($0200+)
                move.l  #$0000FE01,d1                   ; D1 = $0000FE01 / GroundHeight (8.8 fixed-point depth step per scanline)
                divu.w  d0,d1
                andi.l  #$0000FFFF,d1
                movea.l d1,a2                           ; A2 = fixed-point depth increment per scanline
                movea.l #$00000000,a3                   ; A3 = 0 (running 8.8 fixed-point depth accumulator)
                move.w  #$0200,d1                       ; D1 = $0200 (fallback solid/sky line index when outside depth window)

CeilingMode_FloorLoop:                                  ; XREF: $0011C4 (branch)
                adda.l  a2,a3                           ; Advance depth accumulator: A3 += step
                move.l  a3,d0
                asr.l   d6,d0                           ; D0 = integer depth row (A3 >> 8)
                cmp.w   d4,d0                           ; Past max depth row ($FF)? Done with floor, move to ceiling gap
                bgt.w   CeilingMode_GapStart
                cmp.w   d2,d0                           ; If depth row < DepthWindowMin, substitute fallback line ($0200+)
                blt.w   CeilingMode_FloorSkyFill
                cmp.w   d7,d0                           ; If depth row > DepthWindowMax, substitute fallback line ($0200+)
                ble.w   CeilingMode_FloorStore

CeilingMode_FloorSkyFill:                               ; XREF: $0011B0 (branch)
                move.w  d1,d0
                addq.w  #1,d1

CeilingMode_FloorStore:                                 ; XREF: $0011B6 (branch)
                or.w    d5,d0                           ; OR in $0400 road enable/priority bit
                move.w  d0,(a0)+                        ; Store floor line-map entry and advance downward (A0)+
                subq.w  #1,d3                           ; Decrement remaining scanline count; loop while >= 0
                bpl.s   CeilingMode_FloorLoop
                bra.w   Build_RoadScanlineMap_Done
; -----------------------------------------------------------------------------


CeilingMode_GapStart:                                   ; XREF: $0011AA (branch)
                move.w  d3,(ShRAM_HorizonY).l           ; Save remaining sky/horizon scanline count to ShRAM_HorizonY ($C7C004)
                clr.w   d1                              ; D1 = ShRAM_CeilingGapRows (gap scanlines between floor and ceiling)
                move.b  (ShRAM_CeilingGapRows).l,d1
                move.w  #$0200,d0                       ; D0 = $0200 (sky/gap background line index)

CeilingMode_GapLoop:                                    ; XREF: $0011E6 (branch)
                move.w  d0,-(a1)                        ; Store gap scanline walking upward -(A1)
                addq.w  #1,d0
                subq.w  #1,d3
                bmi.w   Build_RoadScanlineMap_Done
                dbf     d1,CeilingMode_GapLoop
                move.w  #$00FF,d0                       ; Compute ceiling height = $FF - CeilingGapRows - GroundHeight
                clr.w   d1
                move.b  (ShRAM_CeilingGapRows).l,d1
                sub.w   d1,d0
                sub.w   (ShRAM_GroundHeight).l,d0
                bmi.w   Build_RoadScanlineMap_Done      ; If negative, no room left for ceiling -> exit
                move.l  #$0000FE01,d1                   ; D1 = $0000FE01 / CeilingHeight (8.8 fixed-point depth step for ceiling)
                divu.w  d0,d1
                andi.l  #$0000FFFF,d1
                movea.l d1,a2
                movea.l #$00000000,a3
                move.w  #$0200,d1

CeilingMode_RoofLoop:                                   ; XREF: $00123E (branch)
                adda.l  a2,a3                           ; Advance ceiling depth accumulator: A3 += step
                move.l  a3,d0
                asr.l   d6,d0                           ; D0 = integer depth row (A3 >> 8)
                cmp.w   d4,d0                           ; Stop if depth row > $FF
                bgt.w   Build_RoadScanlineMap_Done
                cmp.w   d2,d0
                blt.w   CeilingMode_RoofSkyFill
                cmp.w   d7,d0
                ble.w   CeilingMode_RoofStore

CeilingMode_RoofSkyFill:                                ; XREF: $00122A (branch)
                move.w  d1,d0
                addq.w  #1,d1

CeilingMode_RoofStore:                                  ; XREF: $001230 (branch)
                or.w    d5,d0
                move.w  d0,-(a1)                        ; Store ceiling line-map entry walking upward -(A1)
                subq.w  #1,d3
                bpl.s   CeilingMode_RoofLoop

Build_RoadScanlineMap_Done:                             ; XREF: $0011C6 (branch), $0011E2 (branch), $0011FE (branch), $001224 (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Apply_RoadPriorityMask ($001242)
; Description: If ShRAM_PriorityMaskFlag ($C7C118) is nonzero, applies 3-band road priority bitmask (bit 10 / byte bit 2) to SubRAM_LineMapBuf: set 0..55, clear 56..159, set 160..223
; XREF: $00103E (call)
; =============================================================================
Apply_RoadPriorityMask:
                tst.w   (ShRAM_PriorityMaskFlag).l      ; Check ShRAM_PriorityMaskFlag ($C7C118); skip if 0
                beq.w   Apply_RoadPriorityMask_Done
                lea     (SubRAM_LineMapBuf).l,a0        ; A0 = SubRAM_LineMapBuf ($C7F000)
                move.w  #$0037,d0                       ; Top band: 56 scanlines ($00..$37)

Apply_RoadPriorityMask_TopLoop:                         ; XREF: $00125E (branch)
                bset    #$2,(a0)                        ; Set bit 2 of high byte (= bit 10, $0400 road priority bit)
                lea     $2(a0),a0
                dbf     d0,Apply_RoadPriorityMask_TopLoop
                move.w  #$0067,d0                       ; Middle band: 104 scanlines ($38..$9F)

Apply_RoadPriorityMask_MidLoop:                         ; XREF: $00126E (branch)
                bclr    #$2,(a0)                        ; Clear bit 2 of high byte (= bit 10, $0400 road priority bit)
                lea     $2(a0),a0
                dbf     d0,Apply_RoadPriorityMask_MidLoop
                move.w  #$003F,d0                       ; Bottom band: 64 scanlines ($A0..$DF)

Apply_RoadPriorityMask_BotLoop:                         ; XREF: $00127E (branch)
                bset    #$2,(a0)                        ; Set bit 2 of high byte (= bit 10, $0400 road priority bit)
                lea     $2(a0),a0
                dbf     d0,Apply_RoadPriorityMask_BotLoop

Apply_RoadPriorityMask_Done:                            ; XREF: $001248 (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Build_RoadScanlineMap_Normal ($001284)
; Description: Normal single-horizon ground mode: fills ground scanlines from horizon down with ($0400 | depth_row) and sky scanlines above horizon with $0200+
; XREF: $00114A (branch)
; =============================================================================
Build_RoadScanlineMap_Normal:
                lea     (SubRAM_LineMapBuf).l,a0        ; A0 = SubRAM_LineMapBuf ($C7F000)
                move.w  #$00E0,d0                       ; D0 = 224 ($E0) - ShRAM_GroundHeight -> horizon scanline index
                sub.w   (ShRAM_GroundHeight).l,d0
                add.w   d0,d0
                adda.w  d0,a0                           ; A0 = horizon scanline (walks down for ground), A1 = same (walks up for sky)
                lea     (a0),a1
                move.w  #$00FF,d4
                move.w  #$0400,d5
                moveq   #$8,d6
                move.w  #$00DF,d3
                move.w  (ShRAM_GroundHeight).l,d0       ; D0 = ShRAM_GroundHeight; if 0, all 224 scanlines are sky
                beq.w   NormalMode_FillSky
                move.l  #$0000FE01,d1                   ; D1 = $0000FE01 / GroundHeight (8.8 fixed-point depth step)
                divu.w  d0,d1
                andi.l  #$0000FFFF,d1
                moveq   #$0,d2                          ; D2 = 0 (running 8.8 fixed-point depth accumulator)

NormalMode_GroundLoop:                                  ; XREF: $0012D4 (branch)
                add.l   d1,d2                           ; Advance depth accumulator: D2 += step
                move.l  d2,d0
                asr.l   d6,d0                           ; D0 = integer depth row (D2 >> 8)
                cmp.w   d4,d0                           ; Reached depth $FF? Fill remaining scanlines above horizon with sky
                bgt.w   NormalMode_FillSky
                or.w    d5,d0                           ; OR in $0400 road enable/priority bit and store to (A0)+
                move.w  d0,(a0)+
                subq.w  #1,d3
                bpl.s   NormalMode_GroundLoop
                bra.w   NormalMode_Done
; -----------------------------------------------------------------------------


NormalMode_FillSky:                                     ; XREF: $001184 (branch), $0012AE (branch), $0012CA (branch)
                move.w  d3,(ShRAM_HorizonY).l           ; Save remaining sky scanline count as ShRAM_HorizonY ($C7C004)
                move.w  #$0200,d0                       ; Fill all scanlines above horizon upward -(A1) with sky rows $0200, $0201, ...

NormalMode_SkyLoop:                                     ; XREF: $0012E8 (branch)
                move.w  d0,-(a1)
                addq.w  #1,d0
                dbf     d3,NormalMode_SkyLoop

NormalMode_Done:                                        ; XREF: $0012D6 (branch)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Update_GroundLateralScroll ($0012EE)
; Description: Integrates 256 per-depth-row 32-bit fixed-point horizontal scroll accumulators ($C7E800) with perspective wrap-around periods ($0013CA), outputs pixel offsets ($C7EC00) and near-plane delta X ($C7C00E)
; XREF: $001042 (call)
; =============================================================================
Update_GroundLateralScroll:
                moveq   #$0,d2                          ; Initialize unused camera lean delta D2 = 0, D3 = 0
                moveq   #$0,d3
                move.w  (ShRAM_CameraPanTarget).l,d0    ; D0 = (CameraPanTarget - CameraPanCurrent) >> 3
                sub.w   (ShRAM_CameraPanCurrent).l,d0
                asr.w   #3,d0
                beq.w   LateralScroll_BeginRows         ; If delta == 0, skip pan smoothing
                cmpi.w  #$0001,d0                       ; Clamp positive pan step to +1
                ble.w   LateralScroll_CheckMinPan
                move.w  #$0001,d0
                bra.w   LateralScroll_ApplyPan
; -----------------------------------------------------------------------------


LateralScroll_CheckMinPan:                              ; XREF: $001308 (branch)
                cmpi.w  #$FFFF,d0                       ; Clamp negative pan step to -1
                bge.w   LateralScroll_ApplyPan
                move.w  #$FFFF,d0

LateralScroll_ApplyPan:                                 ; XREF: $001310 (branch), $001318 (branch)
                add.w   d0,(ShRAM_CameraPanCurrent).l   ; Update ShRAM_CameraPanCurrent += clamped step
                ext.l   d0                              ; Compute fixed-point camera lean parallax terms in D3 and D2...
                moveq   #$C,d6
                asl.l   d6,d0
                move.l  d0,d3
                asr.l   #8,d0
                move.l  d0,d2
                asl.l   #3,d0
                add.l   d0,d3
                clr.l   d3                              ; ...immediately zeroed out (disabled camera banking feature)
                clr.l   d2

LateralScroll_BeginRows:                                ; XREF: $001300 (branch)
                moveq   #$C,d6                          ; D6 = 12 (20.12 fixed-point fractional shift count)
                move.w  (ShRAM_LateralScrollVel).l,d0   ; D0 = sign-extended ShRAM_LateralScrollVel << 1 (per-row velocity gradient)
                ext.l   d0
                asl.l   #1,d0
                move.l  d0,d1                           ; D1 = D0 * 8 (starting velocity at far horizon depth row 0)
                muls.w  #$0008,d1
                lea     (SubRAM_ScrollAccum).l,a0       ; A0 = SubRAM_ScrollAccum ($C7E800, 256 longs)
                lea     (Tbl_GroundScrollWrapPeriods).l,a1 ; A1 = Tbl_GroundScrollWrapPeriods ($0013CA, 256 longs)
                lea     (SubRAM_ScrollPixels).l,a2      ; A2 = SubRAM_ScrollPixels ($C7EC00, 256 words)
                move.w  #$00FF,d7                       ; Loop over all 256 depth rows ($00..$FF)

LateralScroll_RowLoop:                                  ; XREF: $001398 (branch)
                move.l  (a1)+,d4                        ; D4 = positive wrap period for this depth row
                move.l  d1,d5                           ; D5 = (D1 + D3) + current accumulator (A0)
                add.l   d3,d5
                add.l   (a0),d5
                bpl.w   LateralScroll_WrapPos           ; If accumulator >= 0, wrap against +D4; else wrap against -D4
                neg.l   d4
                cmp.l   d4,d5
                bgt.w   LateralScroll_StoreRow
                sub.l   d4,d5
                bra.w   LateralScroll_StoreRow
; -----------------------------------------------------------------------------


LateralScroll_WrapPos:                                  ; XREF: $00136A (branch)
                cmp.l   d4,d5
                blt.w   LateralScroll_StoreRow
                sub.l   d4,d5

LateralScroll_StoreRow:                                 ; XREF: $001372 (branch), $001378 (branch), $00137E (branch)
                move.l  d5,(a0)+                        ; Store wrapped 20.12 fixed-point accumulator back to (A0)+
                asr.l   d6,d5                           ; Convert 20.12 fixed-point to signed integer pixels (round toward zero if negative)
                bpl.w   LateralScroll_WritePixel
                bcc.w   LateralScroll_WritePixel
                addq.l  #1,d5

LateralScroll_WritePixel:                               ; XREF: $001388 (branch), $00138C (branch)
                move.w  d5,(a2)+                        ; Store integer pixel X scroll offset to SubRAM_ScrollPixels (A2)+
                add.l   d0,d1                           ; Increase perspective scroll velocity for next nearer depth row: D1 += D0
                sub.l   d2,d3
                dbf     d7,LateralScroll_RowLoop
                sub.l   d0,d1                           ; Convert near-plane velocity (D1 - D0) >> 12 and publish to ShRAM_NearPlaneDeltaX ($C7C00E)
                asr.l   d6,d1
                move.w  d1,(ShRAM_NearPlaneDeltaX).l
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Build_RoadHScrollTable ($0013A8)
; Description: Converts 256 signed pixel scroll offsets ($C7EC00) into Road HW H-Scroll register values ($0E48 - offset) in SubRAM_HScrollBuf ($C7F200)
; XREF: $001046 (call)
; =============================================================================
Build_RoadHScrollTable:
                lea     (SubRAM_ScrollPixels).l,a0      ; A0 = SubRAM_ScrollPixels ($C7EC00)
                lea     (SubRAM_HScrollBuf).l,a1        ; A1 = SubRAM_HScrollBuf ($C7F200)
                move.w  #$0E48,d2                       ; D2 = $0E48 (Road HW center/origin H-Scroll offset)
                move.w  #$00FF,d1                       ; Loop over all 256 depth rows

Build_RoadHScrollTable_Loop:                            ; XREF: $0013C4 (branch)
                move.w  (a0)+,d0                        ; Load signed pixel offset, negate, add $0E48 -> Road HW H-Scroll value
                neg.w   d0
                add.w   d2,d0
                move.w  d0,(a1)+
                dbf     d1,Build_RoadHScrollTable_Loop
                rts
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / TABLE: Tbl_GroundScrollWrapPeriods ($0013CA..$0017C9)
; 256-entry 32-bit fixed-point (20.12) lateral scroll wrap-around periods for depth rows $00..$FF
; XREF: $001352 (ref)
; -----------------------------------------------------------------------------
Tbl_GroundScrollWrapPeriods:
                dc.l    $00001F25, $0000230A, $000026EF, $00002AD4  ; Depth rows $00..$03
                dc.l    $00002EB8, $0000329D, $00003682, $00003A67  ; Depth rows $04..$07
                dc.l    $00003E4B, $00004230, $00004615, $000049FA  ; Depth rows $08..$0B
                dc.l    $00004DDE, $000051C3, $000055A8, $0000598D  ; Depth rows $0C..$0F
                dc.l    $00005D71, $00006156, $0000653B, $00006920  ; Depth rows $10..$13
                dc.l    $00006D04, $000070E9, $000074CE, $000078B3  ; Depth rows $14..$17
                dc.l    $00007C97, $0000807C, $00008461, $00008846  ; Depth rows $18..$1B
                dc.l    $00008C2A, $0000900F, $000093F4, $000097D9  ; Depth rows $1C..$1F
                dc.l    $00009BBD, $00009FA2, $0000A387, $0000A76C  ; Depth rows $20..$23
                dc.l    $0000AB50, $0000AF35, $0000B31A, $0000B6FF  ; Depth rows $24..$27
                dc.l    $0000BAE3, $0000BEC8, $0000C2AD, $0000C692  ; Depth rows $28..$2B
                dc.l    $0000CA76, $0000CE5B, $0000D240, $0000D624  ; Depth rows $2C..$2F
                dc.l    $0000DA09, $0000DDEE, $0000E1D3, $0000E5B7  ; Depth rows $30..$33
                dc.l    $0000E99C, $0000ED81, $0000F166, $0000F54A  ; Depth rows $34..$37
                dc.l    $0000F92F, $0000FD14, $000100F9, $000104DD  ; Depth rows $38..$3B
                dc.l    $000108C2, $00010CA7, $0001108C, $00011470  ; Depth rows $3C..$3F
                dc.l    $00011855, $00011C3A, $0001201F, $00012403  ; Depth rows $40..$43
                dc.l    $000127E8, $00012BCD, $00012FB2, $00013396  ; Depth rows $44..$47
                dc.l    $0001377B, $00013B60, $00013F45, $00014329  ; Depth rows $48..$4B
                dc.l    $0001470E, $00014AF3, $00014ED8, $000152BC  ; Depth rows $4C..$4F
                dc.l    $000156A1, $00015A86, $00015E6B, $0001624F  ; Depth rows $50..$53
                dc.l    $00016634, $00016A19, $00016DFE, $000171E2  ; Depth rows $54..$57
                dc.l    $000175C7, $000179AC, $00017D91, $00018175  ; Depth rows $58..$5B
                dc.l    $0001855A, $0001893F, $00018D24, $00019108  ; Depth rows $5C..$5F
                dc.l    $000194ED, $000198D2, $00019CB7, $0001A09B  ; Depth rows $60..$63
                dc.l    $0001A480, $0001A865, $0001AC49, $0001B02E  ; Depth rows $64..$67
                dc.l    $0001B413, $0001B7F8, $0001BBDC, $0001BFC1  ; Depth rows $68..$6B
                dc.l    $0001C3A6, $0001C78B, $0001CB6F, $0001CF54  ; Depth rows $6C..$6F
                dc.l    $0001D339, $0001D71E, $0001DB02, $0001DEE7  ; Depth rows $70..$73
                dc.l    $0001E2CC, $0001E6B1, $0001EA95, $0001EE7A  ; Depth rows $74..$77
                dc.l    $0001F25F, $0001F644, $0001FA28, $0001FE0D  ; Depth rows $78..$7B
                dc.l    $000201F2, $000205D7, $000209BB, $00020DA0  ; Depth rows $7C..$7F
                dc.l    $00021185, $0002156A, $0002194E, $00021D33  ; Depth rows $80..$83
                dc.l    $00022118, $000224FD, $000228E1, $00022CC6  ; Depth rows $84..$87
                dc.l    $000230AB, $00023490, $00023874, $00023C59  ; Depth rows $88..$8B
                dc.l    $0002403E, $00024423, $00024807, $00024BEC  ; Depth rows $8C..$8F
                dc.l    $00024FD1, $000253B6, $0002579A, $00025B7F  ; Depth rows $90..$93
                dc.l    $00025F64, $00026349, $0002672D, $00026B12  ; Depth rows $94..$97
                dc.l    $00026EF7, $000272DB, $000276C0, $00027AA5  ; Depth rows $98..$9B
                dc.l    $00027E8A, $0002826E, $00028653, $00028A38  ; Depth rows $9C..$9F
                dc.l    $00028E1D, $00029201, $000295E6, $000299CB  ; Depth rows $A0..$A3
                dc.l    $00029DB0, $0002A194, $0002A579, $0002A95E  ; Depth rows $A4..$A7
                dc.l    $0002AD43, $0002B127, $0002B50C, $0002B8F1  ; Depth rows $A8..$AB
                dc.l    $0002BCD6, $0002C0BA, $0002C49F, $0002C884  ; Depth rows $AC..$AF
                dc.l    $0002CC69, $0002D04D, $0002D432, $0002D817  ; Depth rows $B0..$B3
                dc.l    $0002DBFC, $0002DFE0, $0002E3C5, $0002E7AA  ; Depth rows $B4..$B7
                dc.l    $0002EB8F, $0002EF73, $0002F358, $0002F73D  ; Depth rows $B8..$BB
                dc.l    $0002FB22, $0002FF06, $000302EB, $000306D0  ; Depth rows $BC..$BF
                dc.l    $00030AB5, $00030E99, $0003127E, $00031663  ; Depth rows $C0..$C3
                dc.l    $00031A48, $00031E2C, $00032211, $000325F6  ; Depth rows $C4..$C7
                dc.l    $000329DB, $00032DBF, $000331A4, $00033589  ; Depth rows $C8..$CB
                dc.l    $0003396E, $00033D52, $00034137, $0003451C  ; Depth rows $CC..$CF
                dc.l    $00034900, $00034CE5, $000350CA, $000354AF  ; Depth rows $D0..$D3
                dc.l    $00035893, $00035C78, $0003605D, $00036442  ; Depth rows $D4..$D7
                dc.l    $00036826, $00036C0B, $00036FF0, $000373D5  ; Depth rows $D8..$DB
                dc.l    $000377B9, $00037B9E, $00037F83, $00038368  ; Depth rows $DC..$DF
                dc.l    $0003874C, $00038B31, $00038F16, $000392FB  ; Depth rows $E0..$E3
                dc.l    $000396DF, $00039AC4, $00039EA9, $0003A28E  ; Depth rows $E4..$E7
                dc.l    $0003A672, $0003AA57, $0003AE3C, $0003B221  ; Depth rows $E8..$EB
                dc.l    $0003B605, $0003B9EA, $0003BDCF, $0003C1B4  ; Depth rows $EC..$EF
                dc.l    $0003C598, $0003C97D, $0003CD62, $0003D147  ; Depth rows $F0..$F3
                dc.l    $0003D52B, $0003D910, $0003DCF5, $0003E0DA  ; Depth rows $F4..$F7
                dc.l    $0003E4BE, $0003E8A3, $0003EC88, $0003F06D  ; Depth rows $F8..$FB
                dc.l    $0003F451, $0003F836, $0003FC1B, $00040000  ; Depth rows $FC..$FF

; =============================================================================
; SUBROUTINE / HANDLER: Build_GroundShadowYTable ($0017CA)
; Description: Builds 222-entry linear Y interpolation table at ShRAM_ShadowYTable ($C7F400 / Main $127400) mapping 0..221 from HorizonY ($C7C004) to 221 ($DD) for Main CPU shadow projection
; XREF: $00104A (call)
; =============================================================================
Build_GroundShadowYTable:
                move.w  #$00DD,d0                       ; D0 = $00DD (221) - ShRAM_HorizonY (vertical span of ground in pixels)
                sub.w   (ShRAM_HorizonY).l,d0
                andi.l  #$0000FFFF,d0
                asl.l   #8,d0                           ; Scale span by 256 and divide by 221 ($DD) -> 16.16 fixed-point Y step
                divs.w  #$00DD,d0
                ext.l   d0
                asl.l   #8,d0
                moveq   #$0,d1                          ; D1 = 0 (running 16.16 fixed-point Y offset)
                move.w  (ShRAM_HorizonY).l,d2           ; D2 = ShRAM_HorizonY (starting screen Y at horizon)
                move.w  #$00DD,d3                       ; Loop 222 entries ($00..$DD)
                lea     (ShRAM_ShadowYTable).l,a0       ; A0 = ShRAM_ShadowYTable ($C7F400 / Main $127400)

Build_GroundShadowYTable_Loop:                          ; XREF: $001800 (branch)
                move.l  d1,d4                           ; Extract integer part (swap D4), add HorizonY, store screen Y to (A0)+
                swap    d4
                add.w   d2,d4
                move.w  d4,(a0)+
                add.l   d0,d1                           ; Advance 16.16 fixed-point Y accumulator: D1 += D0
                dbf     d3,Build_GroundShadowYTable_Loop
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Copy_RoadLineMapToHW ($001806)
; Description: Copies 512 bytes (256 words) from SubRAM_LineMapBuf ($C7F000) to HW_RoadLineMapRAM ($C68000)
; XREF: $001110 (call)
; =============================================================================
Copy_RoadLineMapToHW:
                lea     (SubRAM_LineMapBuf).l,a0        ; Source = SubRAM_LineMapBuf ($C7F000)
                lea     (HW_RoadLineMapRAM).l,a1        ; Dest   = HW_RoadLineMapRAM ($C68000)
                move.w  #$0007,d0                       ; 8 blocks x 64 bytes = 512 bytes
                bsr.w   FastCopy_64ByteBlocks
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Copy_RoadHScrollToHW ($00181C)
; Description: Copies 512 bytes (256 words) from SubRAM_HScrollBuf ($C7F200) to HW_RoadHScrollRAM ($C68200)
; XREF: $001108 (call)
; =============================================================================
Copy_RoadHScrollToHW:
                lea     (SubRAM_HScrollBuf).l,a0        ; Source = SubRAM_HScrollBuf ($C7F200)
                lea     (HW_RoadHScrollRAM).l,a1        ; Dest   = HW_RoadHScrollRAM ($C68200)
                move.w  #$0007,d0                       ; 8 blocks x 64 bytes = 512 bytes
                bsr.w   FastCopy_64ByteBlocks
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Copy_RoadStripePatternToHW ($001832)
; Description: Selects animation frame (ShRAM_ScrollPhaseZ & $1F) from Tbl_RoadCheckerboardFrames ($001990) and copies 512 bytes to HW_RoadStripeRAM ($C68600)
; XREF: $00110C (call)
; =============================================================================
Copy_RoadStripePatternToHW:
                move.w  (ShRAM_ScrollPhaseZ).l,d0       ; Load ground Z scroll phase ($C7C00A)
                andi.w  #$001F,d0                       ; Mask to 32 animation frames (0..31)
                add.w   d0,d0                           ; Multiply frame index by 512 bytes (x2, then << 8)
                asl.w   #8,d0
                lea     (Tbl_RoadCheckerboardFrames).l,a0 ; Index into Tbl_RoadCheckerboardFrames ($001990)
                adda.w  d0,a0
                lea     (HW_RoadStripeRAM).l,a1         ; Dest   = HW_RoadStripeRAM ($C68600)
                move.w  #$0007,d0                       ; 8 blocks x 64 bytes = 512 bytes (falls through to FastCopy_64ByteBlocks)
; =============================================================================
; SUBROUTINE / HANDLER: FastCopy_64ByteBlocks ($001852)
; Description: Unrolled block copy: copies (D0+1) x 64 bytes (16 longwords per iteration) from (A0)+ to (A1)+
; XREF: $001816 (call), $00182C (call), $001872 (branch)
; =============================================================================
FastCopy_64ByteBlocks:
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                move.l  (a0)+,(a1)+
                dbf     d0,FastCopy_64ByteBlocks
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Check_SubCPU_SelfTest ($001878)
; Description: Diagnostic self-test triggered by Main CPU writing $5555 to ShRAM_SelfTestCmd ($C7C3F0): verifies even/odd EPROM CRC-16s and Road RAM byte lanes, then writes $AAAA
; XREF: $001114 (call)
; =============================================================================
Check_SubCPU_SelfTest:
                move.w  (ShRAM_SelfTestCmd).l,d0        ; Check if Main CPU wrote self-test trigger $5555 to $C7C3F0
                cmpi.w  #$5555,d0
                beq.w   SelfTest_Run
                rts
; -----------------------------------------------------------------------------


SelfTest_Run:                                           ; XREF: $001882 (branch)
                lea     (Reset_Entry).w,a0              ; Test Even EPROM byte lane: $001000..$00EFFC ($3800 x 2 = 28,672 bytes)
                move.w  #$37FF,d1
                bsr.w   Calc_EPROM_CRC16
                lea     (ShRAM_TestRes_EvenROM).l,a0
                cmp.w   (Tbl_SubCPU_ROM_CRC16).w,d0     ; Compare computed CRC-16 against expected word at ($0FF0).w ($457B)
                bsr.w   Store_TestResultWord            ; Write $5555 (OK) or $AAAA (NG) to ShRAM_TestRes_EvenROM ($C7C3F4)
                lea     ($1001).w,a0                    ; Test Odd EPROM byte lane: $001001..$00EFFD ($3800 x 2 = 28,672 bytes)
                move.w  #$37FF,d1
                bsr.w   Calc_EPROM_CRC16
                lea     (ShRAM_TestRes_OddROM).l,a0
                cmp.w   ($0FF2).w,d0                    ; Compare computed CRC-16 against expected word at ($0FF2).w ($D5E3)
                bsr.w   Store_TestResultWord            ; Write $5555 (OK) or $AAAA (NG) to ShRAM_TestRes_OddROM ($C7C3F2)
                moveq   #$2,d6                          ; Test Road HW RAM odd byte lane ($C68001, 1024 bytes), up to 3 attempts

SelfTest_OddRAM_Loop:                                   ; XREF: $0018D2 (branch)
                lea     (HW_RoadLineMapRAM_Odd).l,a0
                move.w  #$03FF,d0
                bsr.w   Test_RAM_ByteLane
                tst.w   d0
                beq.w   SelfTest_OddRAM_Store
                dbf     d6,SelfTest_OddRAM_Loop

SelfTest_OddRAM_Store:                                  ; XREF: $0018CE (branch)
                lea     (ShRAM_TestRes_OddRAM).l,a0     ; Write $5555 (OK) or $AAAA (NG) to ShRAM_TestRes_OddRAM ($C7C3F6)
                bsr.w   Store_TestResultWord
                moveq   #$2,d6                          ; Test Road HW RAM even byte lane ($C68000, 1024 bytes), up to 3 attempts

SelfTest_EvenRAM_Loop:                                  ; XREF: $0018F6 (branch)
                lea     (HW_RoadLineMapRAM).l,a0
                move.w  #$03FF,d0
                bsr.w   Test_RAM_ByteLane
                tst.w   d0
                beq.w   SelfTest_EvenRAM_Store
                dbf     d6,SelfTest_EvenRAM_Loop

SelfTest_EvenRAM_Store:                                 ; XREF: $0018F2 (branch)
                lea     (ShRAM_TestRes_EvenRAM).l,a0    ; Write $5555 (OK) or $AAAA (NG) to ShRAM_TestRes_EvenRAM ($C7C3F8)
                bsr.w   Store_TestResultWord
                move.w  #$AAAA,(ShRAM_SelfTestCmd).l    ; Signal self-test completion ($AAAA) to Main CPU at $C7C3F0
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Store_TestResultWord ($00190E)
; Description: Writes $5555 (PASS) if Z=1 or $AAAA (FAIL) if Z=0 to (A0)
; XREF: $00189E (call), $0018B8 (call), $0018DC (call), $001900 (call)
; =============================================================================
Store_TestResultWord:
                bne.w   Store_TestResultFail
                move.w  #$5555,(a0)
                rts
; -----------------------------------------------------------------------------


Store_TestResultFail:                                   ; XREF: $00190E (branch)
                move.w  #$AAAA,(a0)
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Dev_ComputeROMChecksums ($00191E)
; Description: Unreferenced development utility: computes even/odd EPROM CRC-16s, writes them to ($0FF0).w and ($0FF2).w in dev RAM, and halts in infinite loop
; =============================================================================
Dev_ComputeROMChecksums:
                lea     (SubRAM_StackTop).l,sp          ; Dev-only entry point: set stack to $C7FE00
                lea     (Reset_Entry).w,a0              ; Compute Even EPROM CRC-16 and write to ($0FF0).w
                move.w  #$37FF,d1
                bsr.w   Calc_EPROM_CRC16
                move.w  d0,(Tbl_SubCPU_ROM_CRC16).w
                lea     ($1001).w,a0                    ; Compute Odd EPROM CRC-16 and write to ($0FF2).w
                move.w  #$37FF,d1
                bsr.w   Calc_EPROM_CRC16
                move.w  d0,($0FF2).w

Dev_CRC_Halt:                                           ; XREF: $001944 (branch)
                bra.s   Dev_CRC_Halt                    ; Halt forever after writing checksums
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Calc_EPROM_CRC16 ($001946)
; Description: Computes 16-bit CRC (polynomial $8810) over (D1+1) x 2 bytes on a single byte lane (stride 2) starting at A0; returns CRC in D0.w
; XREF: $001890 (call), $0018AA (call), $00192C (call), $00193C (call)
; =============================================================================
Calc_EPROM_CRC16:
                moveq   #$0,d0                          ; Initialize CRC-16 accumulator D0 = $0000

Calc_EPROM_CRC16_Loop:                                  ; XREF: $001962 (branch)
                move.b  (a0),d2                         ; XOR first byte of pair into D0.b, advance A0 by 2, swap bytes
                eor.b   d2,d0
                addq.w  #2,a0
                ror.w   #8,d0
                move.b  (a0),d2                         ; XOR second byte of pair into D0.b, advance A0 by 2, swap bytes
                eor.b   d2,d0
                addq.w  #2,a0
                ror.w   #8,d0
                lsr.w   #1,d0                           ; Shift CRC right by 1; if LSB was 1, XOR with polynomial $8810
                bcc.w   Calc_EPROM_CRC16_Next
                eori.w  #$8810,d0

Calc_EPROM_CRC16_Next:                                  ; XREF: $00195A (branch)
                dbf     d1,Calc_EPROM_CRC16_Loop
                rts
; -----------------------------------------------------------------------------

; =============================================================================
; SUBROUTINE / HANDLER: Test_RAM_ByteLane ($001968)
; Description: Non-destructive invert-and-verify RAM test on a single byte lane (stride 2) for (D0+1) bytes starting at A0; returns D0=0 (OK) or D0=1 (FAIL)
; XREF: $0018C8 (call), $0018EC (call), $001982 (branch)
; =============================================================================
Test_RAM_ByteLane:
                move.b  (a0),d1                         ; Save original byte in D1, invert in RAM and D1, verify match
                not.b   (a0)
                not.b   d1
                cmp.b   (a0),d1
                bne.w   Test_RAM_ByteLane_RestoreFail
                not.b   (a0)                            ; Invert back to restore original byte, verify match
                not.b   d1
                cmp.b   (a0),d1
                bne.w   Test_RAM_ByteLane_Fail
                lea     $2(a0),a0                       ; Advance to next byte on same lane (A0 += 2)
                dbf     d0,Test_RAM_ByteLane
                moveq   #$0,d0                          ; Return D0 = 0 (RAM test passed)
                rts
; -----------------------------------------------------------------------------


Test_RAM_ByteLane_RestoreFail:                          ; XREF: $001970 (branch)
                not.b   (a0)                            ; Restore original byte on first-pass failure and return D0 = 1 (FAIL)

Test_RAM_ByteLane_Fail:                                 ; XREF: $00197A (branch)
                moveq   #$1,d0
                rts
; -----------------------------------------------------------------------------

; -----------------------------------------------------------------------------
; DATA / TABLE: Tbl_RoadCheckerboardFrames ($001990..$00598F)
; 32-frame x 256-word (16 KB) Road HW checkerboard stripe color/palette tables ($0002 / $0008)
; XREF: $001840 (ref)
; -----------------------------------------------------------------------------
Tbl_RoadCheckerboardFrames:
; --- Checkerboard Frame $00 ($001990..$001B8F) ---
                dc.w    $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $01 ($001B90..$001D8F) ---
                dc.w    $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $02 ($001D90..$001F8F) ---
                dc.w    $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $03 ($001F90..$00218F) ---
                dc.w    $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $04 ($002190..$00238F) ---
                dc.w    $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $05 ($002390..$00258F) ---
                dc.w    $0008, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $06 ($002590..$00278F) ---
                dc.w    $0008, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $07 ($002790..$00298F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $08 ($002990..$002B8F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $09 ($002B90..$002D8F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $0A ($002D90..$002F8F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $0B ($002F90..$00318F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $0C ($003190..$00338F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $0D ($003390..$00358F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $0E ($003590..$00378F) ---
                dc.w    $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $0F ($003790..$00398F) ---
                dc.w    $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $10 ($003990..$003B8F) ---
                dc.w    $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
; --- Checkerboard Frame $11 ($003B90..$003D8F) ---
                dc.w    $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $12 ($003D90..$003F8F) ---
                dc.w    $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $13 ($003F90..$00418F) ---
                dc.w    $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $14 ($004190..$00438F) ---
                dc.w    $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $15 ($004390..$00458F) ---
                dc.w    $0002, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $16 ($004590..$00478F) ---
                dc.w    $0002, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $17 ($004790..$00498F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $18 ($004990..$004B8F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $19 ($004B90..$004D8F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $1A ($004D90..$004F8F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $1B ($004F90..$00518F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $1C ($005190..$00538F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $1D ($005390..$00558F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0008, $0008
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $1E ($005590..$00578F) ---
                dc.w    $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
; --- Checkerboard Frame $1F ($005790..$00598F) ---
                dc.w    $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0002, $0002, $0008, $0008, $0008, $0002, $0002, $0002
                dc.w    $0008, $0008, $0008, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0008
                dc.w    $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002
                dc.w    $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0002, $0008, $0008, $0008, $0008, $0008, $0008, $0008, $0008

; -----------------------------------------------------------------------------
; UNUSED EPROM SPACE ($005990..$00FFFF, 42608 bytes)
; Uninitialized Sega development system RAM image pattern
; -----------------------------------------------------------------------------
                dcb.l   4, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFFF0002, $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF0002, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000DFFF, $F7FF0000
                dcb.l   7, $FFFF0000
                dc.l    $0000F7FF, $0000F7FF, $0800F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000F7FF
                dc.l    $E7FF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $FFBF0000, $FFFF0000
                dc.l    $0000FFEF, $0000FFFF, $0000F7FF, $0000F7FF, $0000FFFF, $0000FFFF, $0000D7FF, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $F7FF0000, $DFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $F7FF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   4, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $0000FFFF, $0800FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF, $D7FF0000, $F7FF0000, $FFFF0000, $D7FF0000
                dcb.l   4, $F7FF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000F7FF, $DFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   5, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000, $0000FFFF, $0000FFFF, $0040FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0002F7FF, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF0002
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0002
                dcb.l   6, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dc.l    $F7FF0000, $F7FF0000, $DFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $F7FF0000, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $000046FB, $00007FFD, $000080CB, $00000861, $0000FFFF, $0000FFFF
                dc.l    $0000F79F, $00000000, $FFFF0000, $FFFF0000, $D7FF0000
                dcb.l   5, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $F7FF0000, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dc.l    $0000FFFF, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000F7FF
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $D7FF0000, $DFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000BFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $0000FFFF, $0000F7FF, $0000F7FF, $0000F7FF, $0000DFFF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000
                dc.l    $FFFF0000, $FFFF0000, $0000DFFF, $0000F7FF, $0000DFFF
                dcb.l   5, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0800, $FFBF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7BF0000, $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $000AFFFF
                dcb.l   7, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000DFFF, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0002, $FFFF0000, $FFFF0000, $F7FF0000
                dc.l    $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $0000F7FF, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFBF0000
                dc.l    $F7FF0000, $F7FF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $FFFF0000, $F7FF0000, $FFBF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $0000FFFF, $0000F7FF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF
                dcb.l   5, $F7FF0000
                dc.l    $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0040
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0002, $FFFF0002, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $0000F7BF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $DFFF0000, $D7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000F7FF, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000, $F7FF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $F7FF0000, $DFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $F7FF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0800, $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000F7FF
                dcb.l   7, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000DFFF, $0000F7FF, $0000D7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $D7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $D7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0002, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dc.l    $0000F7FF, $0000F7FF, $0000F7FF
                dcb.l   5, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $FFFF0000, $F7FF0000, $E7FF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $DFFF0000, $F7FF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000F7FF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $0000F7FF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $0000F7FF, $0000FFFF, $0000F7FF, $0000F7FF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000DFFF, $0000FFFF, $0000FFFF, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $DFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0002FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $F7FF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0002FFFF
                dcb.l   6, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000F7FF
                dcb.l   8, $FFFF0000
                dc.l    $0000F7FF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $F7FF0000, $FFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $F7FF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000, $DFFF0000, $BFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0800, $F7FF0000, $F7BF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dc.l    $0000F7FF, $0000F7FF, $0000F7FF, $0000FFFF, $0000F7FF, $0000F7FF, $0000F7FF, $0000FFFF
                dc.l    $FFFF0000, $DFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $F7FF0000, $F7FF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $0000F7FF, $0000FFFF, $0000D7FF, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $F7FF0000, $FFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFFF0002
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000EFFF, $0000FFFF, $0000FFFF, $F7FF0000, $F7FF0000
                dcb.l   6, $FFFF0000
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF
                dcb.l   4, $0000F7FF
                dc.l    $0000FFFF, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000
                dc.l    $F7FF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000, $F7FF0000
                dc.l    $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0800, $FFFF0000, $F7FF0000, $FFFF0000, $D7FF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000
                dc.l    $0000F7FF
                dcb.l   7, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $0000F7FF, $0000F7FF, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $F7FF0000, $F7FF0000, $E7FF0000, $F7FF0000, $FFFF0000, $F7EF0000, $D7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000F7FF
                dcb.l   8, $FFFF0000
                dc.l    $0000F7FF
                dcb.l   7, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000F7FF
                dcb.l   7, $0000FFFF
                dc.l    $F7FF0000, $F7FF0000, $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $0000F7FF
                dcb.l   5, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0800, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0002
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF, $0000D7FF, $0000FFFF, $D7FF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $F7FF0100, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $D7FF0000, $FFFF0000, $F7FF0000
                dc.l    $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000D7FF, $0000FFFF, $0000F7FF, $0000DFFF
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0002FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0800
                dcb.l   4, $FFFF0000
                dc.l    $FFFF0002, $FFFF0000, $FFFF0000, $0002FFFF
                dcb.l   7, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF0002, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000, $FFFF0000, $D7FF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000F7FF, $F7FF0000, $FFFF0000, $DFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $F7FF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dc.l    $FFFF0000, $0000F7FF, $0000FFFF, $0000F7FF, $0000DFFF
                dcb.l   4, $0000FFFF
                dc.l    $F7FF0000, $F7FF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $F7FF0000, $F7FF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $F7FF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $F7BF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $DFFF0000, $F7FF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $F7FF0000, $F7FF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $0000F7FF, $0000F7FF, $F7FF0000, $FFFF0000, $F7FF0000, $DFFF0000
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF0002, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000
                dcb.l   5, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0002, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000F7FF, $0000F7FF, $0000F7FF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000, $FFFF0000, $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000F7FF, $0000F7FF, $0000F7FF, $0000FFFF, $FFFF0000
                dcb.l   4, $F7FF0000
                dc.l    $FFFF0000, $F7FF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $F7FF0000
                dcb.l   4, $FFFF0000
                dc.l    $F7FF0000, $FFFF0000, $0000F7FF, $0000F7FF, $0000FFFF, $0000FFFF, $0000F7FF, $0000FFFF
                dc.l    $0000F7FF, $0000FFFF, $F7FF0000
                dcb.l   5, $FFFF0000
                dc.l    $D7FF0000, $F7FF0000
                dcb.l   7, $0000FFFF
                dc.l    $00000040
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000FEEF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $F7FF0000
                dcb.l   7, $FFFF0000
                dc.l    $FFFFFFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   7, $0000FFFF
                dc.l    $8000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFEF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $EFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $0000FFFF, $0000EFFF
                dcb.l   6, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $8000FFFF
                dcb.l   6, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0004, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $8000FFFF, $FF970000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EF9F0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFB0000
                dcb.l   5, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFF70000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000EFFF, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $EFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $FFFF8004, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF0004
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0010, $FFFF0000, $EFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFF30000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0100FFFF, $0000FFFF, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF0800, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0100
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000
                dcb.l   6, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $FFF70000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFB0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFF70000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000
                dcb.l   6, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000EFFF, $FFFF0000, $FFFF0000, $FFF70000, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000
                dc.l    $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0100FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $FFFF0002, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $0000EFFF
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0100FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $0000BD77
                dcb.l   7, $0000FFFF
                dc.l    $FF9F0000
                dcb.l   7, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFF70000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $EF9F0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFBF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFEF8000, $FFFF0000, $FFFF0000, $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $8000FFFF, $FFFF8000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFF70000
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000EFFF, $EFBF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFBF0000, $FFFF0000, $FFBF0000
                dc.l    $FFFF0000, $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $EFFF0000, $FFF70000
                dcb.l   6, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFD0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $EFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   6, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000EFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $EFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFF70000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0004, $FFFF0000, $FFFF0000, $0000BD77
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $EFDF0000, $FFDF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFDF0000, $EFDF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000EFFF, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000
                dc.l    $FFFF8000, $8000FFFF, $8000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $00000060, $0000FBFF, $00000D64, $00006F7C, $0000FFFF
                dc.l    $0000FFFF, $00009DFF, $00000D7D, $FFFF0000, $FFDF0000, $FFFF0000, $FFDF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EF9F0000, $FFDF0000, $FFFF0000, $FFDF0000, $EFBF0000, $FFFF0000, $FFBF0000, $FFBF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $EFFF0000, $FFFF0000, $FFEF0000
                dcb.l   5, $FFFF0000
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFEF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFF70000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFF7, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0004, $FFFF0000, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $0000EFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFEF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFEF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dc.l    $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $8000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $FFF70000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000
                dc.l    $FFFF0000, $EFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0100, $FFFF0000, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFF70000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dc.l    $8000FFFF, $8000FFFF
                dcb.l   6, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFF7
                dcb.l   5, $0000FFFF
                dc.l    $EFF70000, $EFFF0000
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000EFFF
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF
                dc.l    $0000FFFF, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF, $0000EFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFB0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFEF, $8000FFFF, $0000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF0004, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0004, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF8000, $FFFF8000, $FFFF8004, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFF70000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFF70000, $FFFF0000, $EFFF0000, $FFFF0000, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0004FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $FFFF8000
                dcb.l   7, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000
                dcb.l   6, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF0000, $FFFF8000
                dcb.l   6, $FFFF0000
                dc.l    $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000EFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0200FFFF
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8100, $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF9000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $0000FFFF, $0000EFFF, $0000EFFF, $0000FFFF, $0000EFFF
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF0100, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8100, $FFFF0000, $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFF70000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $0000FFFF
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $8000FFFF
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   5, $8000FFFF
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFF70000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0100, $FFFF8000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   4, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0002
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFF70000
                dcb.l   7, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0400, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $EFFF0000, $0000EFFF, $0000EFFF, $0000EFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF1000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8004, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   6, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFF70000, $FFFF0000, $FFFF0000, $FFFF0000, $EFF70000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFF70000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF1000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $0000FFF7, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000
                dcb.l   7, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0002
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dcb.l   4, $8000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFB0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $EFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8000
                dcb.l   8, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $0000EFFF, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000, $FFEF0000, $EFFF0000
                dc.l    $EFFF0000, $FFFF0000, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $FFFF0000, $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8008
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFF70000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $EFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8010, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF8004, $FFFF0000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFEF8000, $FFFF0000
                dcb.l   4, $FFFF8000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFF70000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   7, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF8000
                dcb.l   6, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFFF8000, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dcb.l   4, $8000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF8100, $FFFF0000, $FFFF1000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000, $0000FFFF
                dcb.l   4, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $FFFF0000, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $0000FFFF, $0000FFF7
                dcb.l   6, $0000FFFF
                dc.l    $FFFB0000
                dcb.l   7, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0004, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $0000F6FF, $0000FBFF, $0000E6E6, $0000E2F4, $0000FFFF
                dc.l    $0000FFFF, $0000DFEF, $00000064, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFF70000, $FFFF0000, $EFF70000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFF70000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   7, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFB0000, $FFFF0000, $FFFF0000, $FFFF0000, $FFF70000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $EFFF0000, $FFF70000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $8000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0002, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FEFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF8000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8010, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $FFFF0000, $EFFF0000
                dcb.l   6, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF
                dcb.l   5, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8004, $FFFF0000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $FFFF8000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000
                dcb.l   6, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF0004, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF8000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0100
                dcb.l   4, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8010, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF0010, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0010, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8010, $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0002, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $EFFF0000, $FFFF0004
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $0000EFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF
                dc.l    $0000FFFF, $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $FFFF8000, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF
                dc.l    $0000FFFF, $FFFF0010, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0002, $FFFF0000, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $0004FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   4, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0004, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   7, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   4, $FFFF8000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $EFFF0000, $EFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000EFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000EFFF, $EFFF0000
                dcb.l   7, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0010FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8004, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   6, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0004FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   4, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0004, $FFFF8000, $FFFF8000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000, $FFFF8004
                dc.l    $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000, $EFFF0000
                dc.l    $0000FFFF, $8000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   5, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $FFFF8000, $FFFF0000
                dcb.l   5, $FFFF8000
                dc.l    $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   6, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   4, $0000FFFF
                dcb.l   8, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF8000, $FFFF8010, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $FFFF8000, $FFFF8000, $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $0000EFFF
                dcb.l   7, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFB0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $FFFF0010, $FFFF0000, $FFFF0000, $EFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8002, $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF0000
                dc.l    $FFFF8000, $FFFF0000, $FFFF8000, $FFFF0000
                dcb.l   7, $0000FFFF
                dc.l    $8000FFFF, $FFFF8000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF
                dc.l    $0000FFFF, $FFFF0000, $FFFF8000, $FFFF0000, $FFFF0000, $FFFF0020, $FFFF0000, $FFFF0000
                dc.l    $FFFF0000, $0000FFFF, $0000FFFF, $0000EFFF
                dcb.l   5, $0000FFFF
                dcb.l   4, $FFFF0000
                dc.l    $EFFF0000, $FFFF0000, $FFFF0000, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $EFFF0000
                dcb.l   6, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   8, $FFFF0000
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000
                dcb.l   5, $FFFF0000
                dc.l    $EFFF0000, $EFFF0000, $0000FFFF, $0000FFFF, $8000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $0000FFFF
                dc.l    $FFFF0000, $FFFF8000, $FFFF8000
                dcb.l   5, $FFFF0000
                dc.l    $0000FFFF, $8000FFFF
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $0000FFFF, $FFFF0000, $FFFF0000, $FFFF8000, $FFFF8000, $FFFF8000, $FFFF0000
                dc.l    $FFFF0000, $FFFF0000
                dcb.l   4, $0000FFFF
                dc.l    $8000FFFF, $8000FFFF, $0000FFFF, $0000FFFF, $FFFF8000, $FFFF8000, $FFFF0000, $FFFF8000
                dcb.l   4, $FFFF0000
                dc.l    $0000FFFF, $0000FFFF, $0000FFFF, $0000EFFF, $0000FFFF, $0000FFFF, $0000FFFF, $0000D074
                dcb.l   4, $FFFF0000
                dc.l    $EFEF0000, $FFFF0000, $FFFF0000, $FFFF0004
                dcb.l   8, $0000FFFF
                dc.l    $FFFF0000, $FFFF0000, $EFFF0000
                dcb.l   5, $FFFF0000
                dcb.l   8, $0000FFFF
                dcb.l   7, $FFFF0000
                dc.l    $FFFF0004
                dcb.l   8, $0000FFFF
                dc.l    $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0000, $EFFF0000, $FFFF0004



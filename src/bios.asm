; SYSTEM.ORIC - UCSD p-System for Oric-1/Atmos
; For ca65 assembler
;
; Memory: $C000-$CFFF BIOS, $D000-$EFFF interpreter

.include "oric_hardware.i"

; Unit numbers for CSP I/O calls (from pcode_constants.i)
UNIT_CONSOLE = 1
UNIT_SYSTERM = 2
UNIT_GRAPHIC = 3
UNIT_PRINTER = 4
UNIT_REMIN   = 5
UNIT_REMOUT  = 6
UNIT_DISK1   = 9

; Segment offsets (address - $C000)
OFS_DWRITE = $0000
OFS_DREAD  = $0003
OFS_CSPTBL = $0100
OFS_COLD   = $0152
OFS_CONCK  = $0899
OFS_CINIT  = $09F8
OFS_PINIT  = $0A27
OFS_GRINIT = $0A3F
OFS_DINIT  = $0A84
OFS_CWRITE = $0A9F
OFS_PWRITE = $0AD1
OFS_CREAD  = $0B3B
OFS_CSTAT  = $0BCA
OFS_DSTAT  = $0C68
OFS_HANDLERS = $0D00

; Scratch buffers for set operations (32 words each).  This is the disk
; workspace area; set operations never overlap disk I/O.
SET_A = $0400
SET_B = $0440
SET_MAX_WORDS = 32

;===============================================================================
; Zero page variables
;===============================================================================
.zeropage
con_ptr:    .res 2
int_tmp:    .res 2
int_ptr:    .res 2
int_tmp2:   .res 2
int_ptr2:   .res 2
csp_ret:    .res 2
dsk_buf:    .res 2
cur_trk:    .res 1

; p-machine call/frame helpers
trv_prev:   .res 2          ; static-chain walk pointer
call_dict:  .res 2          ; procedure dictionary entry
call_attr:  .res 2          ; procedure attribute table (data-size field)
call_newkp: .res 2          ; new markstack base
call_dest:  .res 2          ; parameter destination (newkp + 12)
call_seg:   .res 2          ; resolved segment address
call_tmp:   .res 2
call_proc:  .res 1
call_segno: .res 1
call_count: .res 2

; Set-operation workspace
set_dst:    .res 2
set_size:   .res 1
set_size_a: .res 1
set_size_b: .res 1
set_n:      .res 1
set_mode:   .res 1
set_low:    .res 2
set_high:   .res 2
set_start:  .res 1
set_end:    .res 1
set_w:      .res 1
set_wi:     .res 1
set_bit:    .res 1
set_mask2:  .res 2

; Floating-point scratch (packed 4-byte UCSD reals)
fp_res:     .res 4          ; sign, mantissa high/mid/low
fp_saved:   .res 4          ; saved TOS real for FLO

; Keep indirect pointers in zero page; all other FP/string buffers live in
; BIOSDATA so they cannot overwrite the p-machine registers at $50-$63.
fp_ptr:     .res 2
fp_tmp:     .res 2
fp_raw:     .res 4

; String/packed-array constant helper state
str_mode:   .res 1          ; 0 = packed array, 1 = string (include length byte)
str_found:  .res 2
str_code:   .res 2
str_len:    .res 1
str_link:   .res 2

;===============================================================================
; BIOS segment ($C000-$CFFF)
;===============================================================================
.segment "BIOS"

.export COLD_START, MAINLOOP

;===============================================================================
; $C000: DWRITE - Disk write sector 
;===============================================================================
    jmp     disk_write

;===============================================================================
; $C003: DREAD - Disk read sector
;===============================================================================
    jmp     disk_read

; Pad to $C100 (offset $0100): 256 - 6 = 250 bytes
    .res    OFS_CSPTBL - OFS_DREAD - 3, $EA

;===============================================================================
; $C100: CSPTBL - CSP routine jump table (35 entries = 70 bytes)
;===============================================================================
CSPTBL:
    .addr   csp_ioc         ; 0  IOC
    .addr   csp_new         ; 1  NEW
    .addr   csp_mvl         ; 2  MVL
    .addr   csp_mvr         ; 3  MVR
    .addr   csp_exit        ; 4  EXIT
    .addr   csp_uread       ; 5  UREAD
    .addr   csp_uwrite      ; 6  UWRITE
    .addr   csp_ids         ; 7  IDS
    .addr   csp_trs         ; 8  TRS
    .addr   csp_tim         ; 9  TIM
    .addr   csp_flc         ; 10 FLC
    .addr   csp_unimpl      ; 11 SCN
    .addr   csp_ustat       ; 12 USTAT
    .addr   csp_unimpl      ; 13
    .addr   csp_unimpl      ; 14
    .addr   csp_lds         ; 15 LDS
    .addr   csp_unimpl      ; 16 ULS
    .addr   csp_tnc         ; 17 TNC
    .addr   csp_rnd         ; 18 RND
    .addr   csp_unimpl      ; 19 SIN
    .addr   csp_unimpl      ; 20 COS
    .addr   csp_unimpl      ; 21 LOG
    .addr   csp_unimpl      ; 22 ATAN
    .addr   csp_unimpl      ; 23 LN
    .addr   csp_unimpl      ; 24 EXP
    .addr   csp_unimpl      ; 25 SQRT
    .addr   csp_mrk         ; 26 MRK
    .addr   csp_rls         ; 27 RLS
    .addr   csp_ior         ; 28 IOR
    .addr   csp_ubusy       ; 29 UBUSY
    .addr   csp_unimpl      ; 30 POT
    .addr   csp_uwait       ; 31 UWAIT
    .addr   csp_uclr        ; 32 UCLR
    .addr   csp_hlt         ; 33 HLT
    .addr   csp_memav       ; 34 MEMAV

; CSPTBL ends at offset $C146. Pad to $C152.
csp_unimpl:
    jmp     csp_unimpl_handler
    .res    9, $EA

;===============================================================================
; $C152: COLD - Cold start entry
;===============================================================================
COLD_START:
    ldx     #$FF
    txs
    cld
    sei
    lda     #$FF
    sta     VIA_DDRB
    lda     #$0F
    sta     VIA_DDRA
    jsr     con_init
    jsr     disk_init

    ; Install 6502 vectors in RAM ($FFFA-$FFFF). Microdisc ROM is disabled by
    ; disk_init/FDC_CTRL_READY, so the system must provide its own vectors.
    lda     #<nmi_handler
    sta     $FFFA
    lda     #>nmi_handler
    sta     $FFFB
    lda     #<COLD_START
    sta     $FFFC
    lda     #>COLD_START
    sta     $FFFD
    lda     #<irq_handler
    sta     $FFFE
    lda     #>irq_handler
    sta     $FFFF

    ; Initialize p-machine / SYSCOM state
    lda     #0
    sta     IORSLT
    sta     IORSLT+1
    sta     XEQERR
    sta     XEQERR+1
    sta     BASE
    sta     BASE+1
    sta     MP
    sta     MP+1
    sta     JTAB
    sta     JTAB+1
    sta     SEG
    sta     SEG+1
    sta     BOMBP
    sta     BOMBP+1
    sta     BOMBIPC
    sta     BOMBIPC+1
    lda     #UNIT_DISK1
    sta     SYSUNIT

    lda     #<HEAP_START
    sta     NP
    lda     #>HEAP_START
    sta     NP+1
    lda     #<RAM_TOP
    sta     KP
    sta     STKBASE
    lda     #>RAM_TOP
    sta     KP+1
    sta     STKBASE+1

    ; Banner
    ldx     #0
@msg_loop:
    lda     welcome_msg, x
    beq     @msg_done
    jsr     con_write
    inx
    bne     @msg_loop
@msg_done:

    ; Start built-in boot p-code (bring-up stub)
    lda     #<boot_pcode
    sta     IPC
    lda     #>boot_pcode
    sta     IPC+1
    cli
    jmp     MAINLOOP

welcome_msg:
    .byte   $0D
    .byte   "UCSD Pascal Oric Port 1.3", $0D, $0D
    .byte   0

; Pad to $C899 (offset $0899)
; COLD code ~69 bytes, welcome_msg ~29 bytes, total ~98 = $62
; $C152 + $62 = $C1B4 → padding to $C899 = $C899 - $C1B4 = $06E5
    .res    $06E5, $EA

;===============================================================================
; $C899: CONCK - Console check
;===============================================================================
CONCK_ENTRY:
    jmp     con_check

    .res    OFS_CINIT - OFS_CONCK - 3, $EA

;===============================================================================
; $C9F8: CINIT - Console init
;===============================================================================
CINIT_ENTRY:
    jmp     con_init

    .res    OFS_PINIT - OFS_CINIT - 3, $EA

;===============================================================================
; $CA27: PINIT - Printer init
;===============================================================================
PINIT_ENTRY:
    jmp     pr_init

    .res    OFS_GRINIT - OFS_PINIT - 3, $EA

;===============================================================================
; $CA3F: GRINIT - Graphics init
;===============================================================================
GRINIT_ENTRY:
    jmp     gr_init

    .res    OFS_DINIT - OFS_GRINIT - 3, $EA

;===============================================================================
; $CA84: DINIT - Disk init
;===============================================================================
DINIT_ENTRY:
    jmp     disk_init

    .res    OFS_CWRITE - OFS_DINIT - 3, $EA

;===============================================================================
; $CA9F: CWRITE - Console write
;===============================================================================
CWRITE_ENTRY:
    jmp     con_write

    .res    OFS_PWRITE - OFS_CWRITE - 3, $EA

;===============================================================================
; $CAD1: PWRITE - Printer write
;===============================================================================
PWRITE_ENTRY:
    jmp     pr_write

    .res    OFS_CREAD - OFS_PWRITE - 3, $EA

;===============================================================================
; $CB3B: CREAD - Console read
;===============================================================================
CREAD_ENTRY:
    jmp     con_read

    .res    OFS_CSTAT - OFS_CREAD - 3, $EA

;===============================================================================
; $CBCA: CSTAT - Console status
;===============================================================================
CSTAT_ENTRY:
    jmp     con_status

    .res    OFS_DSTAT - OFS_CSTAT - 3, $EA

;===============================================================================
; $CC68: DSTAT - Disk status
;===============================================================================
DSTAT_ENTRY:
    jmp     disk_status

; Pad to $CD00 (real handler code area)
    .res    OFS_HANDLERS - OFS_DSTAT - 3, $EA

;===============================================================================
; Actual BIOS handler implementations at $CD00
;===============================================================================

; Text video address calculation
; Input: con_currow (0-27), con_curcol (0-39)
; Output: con_ptr = TEXT_SCREEN + row*40 + col
calc_video_addr:
    lda     con_currow
    sta     con_ptr
    lda     #0
    sta     con_ptr+1
    ; *5
    asl     con_ptr         ; *2
    rol     con_ptr+1
    asl     con_ptr         ; *4
    rol     con_ptr+1
    clc
    lda     con_ptr
    adc     con_currow
    sta     con_ptr         ; *5
    bcc     :+
    inc     con_ptr+1
:   ; *8
    asl     con_ptr
    rol     con_ptr+1
    asl     con_ptr
    rol     con_ptr+1
    asl     con_ptr
    rol     con_ptr+1       ; *40
    ; +col
    clc
    lda     con_ptr
    adc     con_curcol
    sta     con_ptr
    bcc     :+
    inc     con_ptr+1
:   ; +TEXT_SCREEN
    clc
    lda     con_ptr
    adc     #<TEXT_SCREEN
    sta     con_ptr
    lda     con_ptr+1
    adc     #>TEXT_SCREEN
    sta     con_ptr+1
    ldy     #0
    rts

;===============================================================================
; con_init - Initialize console
;===============================================================================
con_init:
    ; Clear text screen $BB80-$BFDF (1120 bytes) to spaces
    lda     #<TEXT_SCREEN
    sta     con_ptr
    lda     #>TEXT_SCREEN
    sta     con_ptr+1
    lda     #$20
    ldx     #4              ; 4 * 256 = 1024 bytes
    ldy     #0
@clr_page:
:   sta     (con_ptr), y
    iny
    bne     :-
    inc     con_ptr+1
    dex
    bne     @clr_page
    ; Remaining 96 bytes ($BF80-$BFDF)
    ldy     #0
:   sta     $BF80, y
    iny
    cpy     #$60
    bne     :-
    ; Set initial attributes on first line (ink/paper/mode)
    lda     #$00 | COLOR_WHITE
    sta     TEXT_SCREEN
    lda     #$10 | COLOR_BLACK
    sta     TEXT_SCREEN+1
    lda     #ATTR_MODE | 0           ; VIDEO: TEXT 40x28 50Hz
    sta     TEXT_SCREEN+2
    lda     #3              ; start after attribute bytes
    sta     con_curcol
    lda     #0
    sta     con_currow
    sta     kbd_wptr
    sta     kbd_rptr
    sta     kbd_count

    ; Initialize VIA for keyboard scanning
    lda     #$FF
    sta     VIA_DDRA           ; Port A = all outputs (PSG data bus)
    lda     VIA_DDRB
    ora     #$07               ; PB0-2 = outputs (column select)
    and     #$F7               ; PB3 = input (key sense)
    sta     VIA_DDRB
    lda     #AY_PCR_INACTIVE
    sta     VIA_PCR            ; CA2=0, CB2=0 (PSG inactive)
    rts

;===============================================================================
; con_write - Write character to console
; Entry: A = character
;===============================================================================
con_write:
    cmp     #$8D
    beq     @cr
    cmp     #$0D
    beq     @cr
    cmp     #$0A
    beq     @lf
    cmp     #$08
    beq     @bs
    cmp     #$20
    bcc     @done
    and     #$7F
    jsr     calc_video_addr
    sta     (con_ptr), y
    inc     con_curcol
    lda     con_curcol
    cmp     #40
    bne     @done
    lda     #3
    sta     con_curcol
    inc     con_currow
    lda     con_currow
    cmp     #28
    bne     @done
    dec     con_currow
    jsr     scroll_up
    rts
@cr:
    lda     #3
    sta     con_curcol
@lf:
    inc     con_currow
    lda     con_currow
    cmp     #28
    bne     @done
    dec     con_currow
    jsr     scroll_up
@done:
    rts
@bs:
    lda     con_curcol
    cmp     #4              ; keep attribute bytes intact
    bcc     @done
    dec     con_curcol
    rts

;===============================================================================
; scroll_up
;===============================================================================
scroll_up:
    ; Copy 1080 bytes: rows 1-27 -> rows 0-26
    lda     #<TEXT_SCREEN
    sta     con_ptr
    lda     #>TEXT_SCREEN
    sta     con_ptr+1
    lda     #<(TEXT_SCREEN+40)
    sta     int_ptr
    lda     #>(TEXT_SCREEN+40)
    sta     int_ptr+1
    ldx     #4              ; 4*256 = 1024
    ldy     #0
@copy_page:
:   lda     (int_ptr), y
    sta     (con_ptr), y
    iny
    bne     :-
    inc     con_ptr+1
    inc     int_ptr+1
    dex
    bne     @copy_page
    ; Copy remaining 56 bytes (1024..1079)
    ldy     #0
:   lda     (int_ptr), y
    sta     (con_ptr), y
    iny
    cpy     #56
    bne     :-
    ; Clear last line (row 27 at offset 1080) and restore attributes
    lda     #$20
    ldy     #0
:   sta     TEXT_SCREEN+1080, y
    iny
    cpy     #40
    bne     :-
    lda     #$00 | COLOR_WHITE
    sta     TEXT_SCREEN+1080
    lda     #$10 | COLOR_BLACK
    sta     TEXT_SCREEN+1081
    lda     #ATTR_MODE | 0
    sta     TEXT_SCREEN+1082
    rts

;===============================================================================
; con_check - Console check (CONCK)
;===============================================================================
con_check:
    jsr     con_status
    beq     @no_key
    jsr     con_read
    rts
@no_key:
    lda     #0
    rts

;===============================================================================
; con_read - Console read (CREAD)
;===============================================================================
con_read:
    lda     kbd_count
    bne     @get_buf
@wait:
    jsr     scan_kbd
    bcc     @wait
    ldx     kbd_wptr
    sta     kbd_buf, x
    inx
    txa
    and     #$3F
    sta     kbd_wptr
    inc     kbd_count
@get_buf:
    sei
    ldx     kbd_rptr
    lda     kbd_buf, x
    inx
    txa
    and     #$3F
    sta     kbd_rptr
    dec     kbd_count
    cli
    ora     #$80
    rts

;===============================================================================
; con_status - Console status (CSTAT)
;===============================================================================
con_status:
    lda     kbd_count
    bne     @ready
    jsr     scan_kbd
    bcc     @no_key
    ldx     kbd_wptr
    sta     kbd_buf, x
    inx
    txa
    and     #$3F
    sta     kbd_wptr
    inc     kbd_count
@ready:
    lda     #$FF
    rts
@no_key:
    lda     #0
    rts

;===============================================================================
; scan_kbd - Keyboard matrix scan (stub to CODE segment)
;===============================================================================
scan_kbd:
    jmp     scan_kbd_full

;===============================================================================
; disk_init
;===============================================================================
disk_init:
    lda     #FDC_CTRL_READY
    sta     FDC_CTRL
    lda     #FDC_CMD_FORCEINT
    sta     FDC_CMD
    lda     #0
    sta     cur_trk
    lda     #FDC_CMD_RESTORE
    sta     FDC_CMD
    jsr     _fdc_wait
    rts

;===============================================================================
; disk_read, disk_write, disk_status
;===============================================================================
disk_read:
    jmp     fdc_read_sector

disk_write:
    jmp     fdc_write_sector

disk_status:
    jmp     fdc_get_status

;===============================================================================
; csp_unimpl_handler - Unimplemented CSP returns 0
;===============================================================================
csp_unimpl_handler:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    jmp     (csp_ret)

;===============================================================================
; pr_init, pr_write (printer)
;===============================================================================
pr_init:
    lda     #$FF
    sta     VIA_DDRA
    lda     #$10
    sta     VIA_DDRB
    rts

pr_write:
    pha
    sta     VIA_ORA
    lda     VIA_ORB
    and     #$EF
    sta     VIA_ORB
    nop
    nop
    lda     VIA_ORB
    ora     #$10
    sta     VIA_ORB
    ldx     #$10
:   dex
    bne     :-
    pla
    rts

;===============================================================================
; gr_init (graphics)
;===============================================================================
gr_init:
    lda     #$18 | $01
    sta     TEXT_SCREEN
    lda     #0
    ldx     #0
:   sta     HIRES_SCREEN, x
    sta     HIRES_SCREEN+256, x
    sta     HIRES_SCREEN+512, x
    sta     HIRES_SCREEN+768, x
    sta     HIRES_SCREEN+1024, x
    sta     HIRES_SCREEN+1280, x
    sta     HIRES_SCREEN+1536, x
    sta     HIRES_SCREEN+1792, x
    inx
    bne     :-
    ldx     #0
:   sta     HIRES_SCREEN+2048, x
    sta     HIRES_SCREEN+2304, x
    sta     HIRES_SCREEN+2560, x
    sta     HIRES_SCREEN+2816, x
    sta     HIRES_SCREEN+3072, x
    sta     HIRES_SCREEN+3328, x
    sta     HIRES_SCREEN+3584, x
    sta     HIRES_SCREEN+3840, x
    sta     HIRES_SCREEN+4096, x
    sta     HIRES_SCREEN+4352, x
    sta     HIRES_SCREEN+4608, x
    sta     HIRES_SCREEN+4864, x
    sta     HIRES_SCREEN+5120, x
    sta     HIRES_SCREEN+5376, x
    sta     HIRES_SCREEN+5632, x
    sta     HIRES_SCREEN+5888, x
    sta     HIRES_SCREEN+6144, x
    sta     HIRES_SCREEN+6400, x
    sta     HIRES_SCREEN+6656, x
    sta     HIRES_SCREEN+6912, x
    sta     HIRES_SCREEN+7168, x
    sta     HIRES_SCREEN+7424, x
    sta     HIRES_SCREEN+7680, x
    inx
    bne     :-
    rts

;===============================================================================
; BIOSDATA segment variables
;===============================================================================
.segment "BIOSDATA"
con_curcol: .res 1
con_currow: .res 1
con_tmp:    .res 1
kbd_buf:    .res 64
kbd_wptr:   .res 1
kbd_rptr:   .res 1
kbd_count:  .res 1
kbd_shift:  .res 1
kbd_col:    .res 1
kbd_row:    .res 1

; Internal FP work areas: sign, exponent, mantissa (3 bytes, high->low), guard.
; These are zero-initialized BSS in the interpreter RAM area; every operation
; writes all six bytes before reading them.
.segment "BSS"
fp_a:       .res 6
fp_b:       .res 6
fp_c:       .res 6

;===============================================================================
; p-code Interpreter at $D000
;===============================================================================
.segment "CODE"

;===============================================================================
; JMPTBL - p-code instruction jump table ($D000-$D0FF)
;===============================================================================
JMPTBL:
    .addr P_ABI,  P_ABR,  P_ADI,  P_ADR
    .addr P_LAND, P_DIF,  P_DVI,  P_DVR
    .addr P_CHK,  P_FLO,  P_FLT,  P_INN
    .addr P_INT,  P_LOR,  P_MODI, P_MPI
    .addr P_MPR,  P_NGI,  P_NGR,  P_LNOT
    .addr P_SRS,  P_SBI,  P_SBR,  P_SGS
    .addr P_SQI,  P_SQR,  P_STO,  P_IXS
    .addr P_UNI,  P_LDE,  P_CSP,  P_LDCN
    .addr P_ADJ,  P_FJP,  P_INC,  P_IND
    .addr P_IXA,  P_LAO,  P_LSA,  P_LAE
    .addr P_MOV,  P_LDO,  P_SAS,  P_SRO
    .addr P_XJP,  P_RNP,  P_CIP,  P_EQU
    .addr P_GEQ,  P_GRT,  P_LDA,  P_LDC
    .addr P_LEQ,  P_LES,  P_LOD,  P_NEQ
    .addr P_STR,  P_UJP,  P_LDP,  P_STP
    .addr P_LDM,  P_STM,  P_LDB,  P_STB
    .addr P_IXP,  P_RBP,  P_CBP,  P_EQUI
    .addr P_GEQI, P_GTRI, P_LLA,  P_LDCI
    .addr P_LEQI, P_LESI, P_LDL,  P_NEQI
    .addr P_STL,  P_CXP,  P_CLP,  P_CGP
    .addr P_LPA,  P_STE,  P_NOP,  P_EFJ
    .addr P_NFJ,  P_BPT,  P_XIT,  P_NOP2
    .addr P_SLDL, P_SLDL, P_SLDL, P_SLDL
    .addr P_SLDL, P_SLDL, P_SLDL, P_SLDL
    .addr P_SLDL, P_SLDL, P_SLDL, P_SLDL
    .addr P_SLDL, P_SLDL, P_SLDL, P_SLDL
    .addr P_SLDO, P_SLDO, P_SLDO, P_SLDO
    .addr P_SLDO, P_SLDO, P_SLDO, P_SLDO
    .addr P_SLDO, P_SLDO, P_SLDO, P_SLDO
    .addr P_SLDO, P_SLDO, P_SLDO, P_SLDO
    .addr P_SIND0, P_SIND1, P_SIND2, P_SIND3
    .addr P_SIND4, P_SIND5, P_SIND6, P_SIND7

;===============================================================================
; MAINLOOP - Main p-code dispatch
;===============================================================================
MAINLOOP:
    ldy     #0
    lda     (IPC), y
    bpl     do_SLDC
    cmp     #$D8
    bcc     @dispatch
    cmp     #$E8
    bcc     do_SLDL_op      ; $D8-$E7
    cmp     #$F8
    bcc     do_SLDO_op      ; $E8-$F7
    bcs     do_SIND_op      ; $F8-$FF
@dispatch:
    asl     a
    tax
    lda     JMPTBL, x
    sec
    sbc     #1
    sta     int_tmp
    lda     JMPTBL+1, x
    sbc     #0
    pha
    lda     int_tmp
    pha
    inc     IPC
    bne     :+
    inc     IPC+1
:   rts

do_SLDC:
    tax                     ; save constant
    tya                     ; high byte = 0
    pha
    txa                     ; low byte = constant (top of stack)
    pha
    inc     IPC
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP

; Short Load Local ($D8-$E7), n = 1..16
do_SLDL_op:
    sec
    sbc     #$D7            ; A = 1..16
    asl     a               ; word offset
    clc
    adc     #11             ; high byte of MP+10+2*n
    tay
    lda     (MP), y
    pha
    dey
    lda     (MP), y
    pha
    inc     IPC
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP

; Short Load Global ($E8-$F7), n = 1..16
do_SLDO_op:
    sec
    sbc     #$E7            ; A = 1..16
    asl     a
    clc
    adc     #11             ; high byte of BASE+10+2*n
    tay
    lda     (BASE), y
    pha
    dey
    lda     (BASE), y
    pha
    inc     IPC
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP

; Short Index and Load ($F8-$FF), n = 0..7
do_SIND_op:
    and     #$07
    sta     int_tmp         ; index
    ; pop pointer
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    clc
    lda     int_ptr
    adc     int_tmp
    sta     int_ptr
    bcc     :+
    inc     int_ptr+1
:   ldy     #1
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    inc     IPC
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP

;===============================================================================
; P_SLDL / P_SLDO / P_SINDx - handled specially in MAINLOOP dispatch
; (table entries remain for completeness but should not be reached)
;===============================================================================
P_SLDL:
P_SLDO:
P_SIND0:
P_SIND1:
P_SIND2:
P_SIND3:
P_SIND4:
P_SIND5:
P_SIND6:
P_SIND7:
    jmp     MAINLOOP

;===============================================================================
; LDCN - Load Constant NIL
;===============================================================================
P_LDCN:
    lda     #0
    pha
    pha
    jmp     MAINLOOP

;===============================================================================
; FJP - False Jump
;===============================================================================
P_FJP:
    pla
    and     #1
    beq     @do_jump
    pla                             ; discard high byte of condition
    inc     IPC                     ; skip jump operand
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP
@do_jump:
    pla                             ; discard high byte of condition
    jmp     do_UJP

;===============================================================================
; UJP - Unconditional Jump (+ do_UJP)
;===============================================================================
P_UJP:
do_UJP:
    ldy     #0
    lda     (IPC), y
    bmi     @jt_jump
    ; short forward jump: target = (operand address + 1) + offset
    clc
    adc     IPC
    sta     int_tmp
    lda     IPC+1
    adc     #0
    sta     int_tmp+1
    clc
    lda     int_tmp
    adc     #1
    sta     IPC
    lda     int_tmp+1
    adc     #0
    sta     IPC+1
    jmp     MAINLOOP
@jt_jump:
    ; long jump: Z = JTAB + (signed operand), then IPC = Z - word@Z
    clc
    adc     JTAB
    sta     int_tmp
    lda     #$FF
    adc     JTAB+1
    sta     int_tmp+1
    ldy     #0
    lda     (int_tmp), y
    sta     int_ptr
    iny
    lda     (int_tmp), y
    sta     int_ptr+1
    sec
    lda     int_tmp
    sbc     int_ptr
    sta     IPC
    lda     int_tmp+1
    sbc     int_ptr+1
    sta     IPC+1
    jmp     MAINLOOP

;===============================================================================
; LDCI - Load Integer Constant
;===============================================================================
P_LDCI:
    ldy     #1
    lda     (IPC), y
    pha
    dey
    lda     (IPC), y
    pha
    clc
    lda     IPC
    adc     #2
    sta     IPC
    bcc     :+
    inc     IPC+1
:   jmp     MAINLOOP

;===============================================================================
; CSP - Call Standard Procedure
;===============================================================================
P_CSP:
    ldy     #0
    lda     (IPC), y
    asl     a
    tax
    lda     #>(csp_return-1)
    pha
    lda     #<(csp_return-1)
    pha
    lda     $C101, x
    pha
    lda     $C100, x
    pha
    inc     IPC
    bne     :+
    inc     IPC+1
:   rts

csp_return:
    jmp     MAINLOOP

;===============================================================================
; ADI - Add Integers
;===============================================================================
P_ADI:
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    clc
    adc     int_tmp
    sta     int_tmp
    pla
    adc     int_tmp+1
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; SBI - Subtract Integers
;===============================================================================
P_SBI:
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    sec
    sbc     int_tmp
    sta     int_tmp
    pla
    sbc     int_tmp+1
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; MPI - Multiply Integers
;===============================================================================
P_MPI:
    jsr     mul16
    jmp     MAINLOOP

;===============================================================================
; DVI - Divide Integers
;===============================================================================
P_DVI:
    jsr     div16
    pla                             ; discard remainder low
    pla                             ; discard remainder high
    jmp     MAINLOOP

;===============================================================================
; MODI - Modulo Integers
;===============================================================================
P_MODI:
    jsr     div16
    pla
    sta     int_tmp                 ; remainder low
    pla
    sta     int_tmp+1               ; remainder high
    pla                             ; discard quotient low
    pla                             ; discard quotient high
    lda     int_tmp+1
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; NGI - Negate Integer
;===============================================================================
P_NGI:
    pla
    eor     #$FF
    clc
    adc     #1
    sta     int_tmp
    pla
    eor     #$FF
    adc     #0
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; STO - Store Indirect Word
;===============================================================================
P_STO:
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    lda     int_tmp
    ldy     #0
    sta     (int_ptr), y
    lda     int_tmp+1
    iny
    sta     (int_ptr), y
    jmp     MAINLOOP

;===============================================================================
; LDO - Load Global Word
;===============================================================================
P_LDO:
    jsr     get_big
    clc
    tya
    adc     BASE
    sta     int_ptr
    txa
    adc     BASE+1
    sta     int_ptr+1
    ldy     #11
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    jmp     MAINLOOP

;===============================================================================
; SRO - Store Global Word
;===============================================================================
P_SRO:
    jsr     get_big
    clc
    tya
    adc     BASE
    sta     int_ptr
    txa
    adc     BASE+1
    sta     int_ptr+1
    clc
    lda     int_ptr
    adc     #10
    sta     int_ptr
    bcc     :+
    inc     int_ptr+1
:
    pla
    ldy     #0
    sta     (int_ptr), y
    pla
    iny
    sta     (int_ptr), y
    jmp     MAINLOOP

;===============================================================================
; LAO - Load Global Address
;===============================================================================
P_LAO:
    jsr     get_big
    clc
    tya
    adc     BASE
    sta     int_tmp
    txa
    adc     BASE+1
    sta     int_tmp+1
    clc
    lda     int_tmp
    adc     #10
    sta     int_tmp
    lda     int_tmp+1
    adc     #0
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; LDL - Load Local Word
;===============================================================================
P_LDL:
    jsr     get_big
    clc
    tya
    adc     MP
    sta     int_ptr
    txa
    adc     MP+1
    sta     int_ptr+1
    ldy     #11
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    jmp     MAINLOOP

;===============================================================================
; STL - Store Local Word
;===============================================================================
P_STL:
    jsr     get_big
    clc
    tya
    adc     MP
    sta     int_ptr
    txa
    adc     MP+1
    sta     int_ptr+1
    clc
    lda     int_ptr
    adc     #10
    sta     int_ptr
    bcc     :+
    inc     int_ptr+1
:
    pla
    ldy     #0
    sta     (int_ptr), y
    pla
    iny
    sta     (int_ptr), y
    jmp     MAINLOOP

;===============================================================================
; Procedure call helpers
;===============================================================================

; trvstat - traverse X static links starting at MP, leaving the result in
; trv_prev. This mirrors the Apple II p-machine TRVSTAT routine.
trvstat:
    lda     MP
    sta     trv_prev
    lda     MP+1
    sta     trv_prev+1
    cpx     #0
    beq     @done
@loop:
    ldy     #0
    lda     (trv_prev), y
    sta     call_tmp
    iny
    lda     (trv_prev), y
    sta     trv_prev+1
    lda     call_tmp
    sta     trv_prev
    dex
    bne     @loop
@done:
    rts

; get_seg_addr - resolve a segment number to its base address.  $FF means the
; caller is in the same segment; every other number indexes SEG_TABLE.
; (No external segment loader is implemented yet.)
get_seg_addr:
    cmp     #$FF
    beq     @current
    asl     a
    tay
    lda     SEG_TABLE, y
    sta     call_seg
    iny
    lda     SEG_TABLE, y
    sta     call_seg+1
    rts
@current:
    lda     SEG
    sta     call_seg
    lda     SEG+1
    sta     call_seg+1
    rts

; call_setup - build an activation record for call_proc/call_segno.
; Returns C=0 on success, C=1 on an error (XEQERR is set).
call_setup:
    lda     call_segno
    jsr     get_seg_addr

    ; procedure dictionary entry: segbase - 2*procnum
    sec
    lda     call_seg
    sbc     call_proc
    sta     call_dict
    lda     call_seg+1
    sbc     #0
    sta     call_dict+1
    sec
    lda     call_dict
    sbc     call_proc
    sta     call_dict
    lda     call_dict+1
    sbc     #0
    sta     call_dict+1

    ; attribute table: dictionary entry - [dictionary entry]
    ldy     #0
    lda     (call_dict), y
    sta     call_tmp
    iny
    lda     (call_dict), y
    sta     call_tmp+1
    sec
    lda     call_dict
    sbc     call_tmp
    sta     call_attr
    lda     call_dict+1
    sbc     call_tmp+1
    sta     call_attr+1

    ; A zero procedure number marks an assembly-language routine.  Those need
    ; the native routine table, which is not wired up yet.
    ldy     #0
    lda     (call_attr), y
    bne     @pcode
    lda     #ERR_NOPROC
    sta     XEQERR
    lda     #0
    sta     XEQERR+1
    sec
    rts

@pcode:
    ; call_attr now points at the data-size field:
    ;   +0 data size, +2 parameter size, +6 entry pointer, +8 proc number
    sec
    lda     call_attr
    sbc     #8
    sta     call_attr
    lda     call_attr+1
    sbc     #0
    sta     call_attr+1

    ; newkp = KP - data size - parameter size - 12 (markstack)
    ldy     #0
    lda     KP
    sec
    sbc     (call_attr), y
    sta     call_newkp
    iny
    lda     KP+1
    sbc     (call_attr), y
    sta     call_newkp+1
    iny
    lda     call_newkp
    sec
    sbc     (call_attr), y
    sta     call_newkp
    iny
    lda     call_newkp+1
    sbc     (call_attr), y
    sta     call_newkp+1
    sec
    lda     call_newkp
    sbc     #12
    sta     call_newkp
    lda     call_newkp+1
    sbc     #0
    sta     call_newkp+1

    sec
    lda     call_newkp
    sbc     NP
    lda     call_newkp+1
    sbc     NP+1
    bcs     @have_space
    jmp     @overflow
@have_space:

    ; parameters live immediately above the 12-byte markstack
    clc
    lda     call_newkp
    adc     #12
    sta     call_dest
    lda     call_newkp+1
    adc     #0
    sta     call_dest+1

    ; +0/+1 MSSTAT is patched by the individual call opcode
    ldy     #2                      ; MSDYN
    lda     MP
    sta     (call_newkp), y
    iny
    lda     MP+1
    sta     (call_newkp), y
    iny
    lda     JTAB                    ; MSJTAB
    sta     (call_newkp), y
    iny
    lda     JTAB+1
    sta     (call_newkp), y
    iny
    lda     SEG                     ; MSSEG
    sta     (call_newkp), y
    iny
    lda     SEG+1
    sta     (call_newkp), y
    iny
    lda     IPC                     ; MSIPC (return address)
    sta     (call_newkp), y
    iny
    lda     IPC+1
    sta     (call_newkp), y

    ; copy parameters from the evaluation stack into the new frame
    ldy     #0
    ldx     call_attr+2
    beq     @no_params
@param_loop:
    pla
    sta     (call_dest), y
    iny
    dex
    bne     @param_loop
@no_params:

    ; save the 6502 stack pointer now that the parameters have been popped
    tsx
    txa
    ldy     #10
    sta     (call_newkp), y

    ; save STRP/KP just below the markstack, then move KP down
    sec
    lda     call_newkp
    sbc     #4
    sta     call_tmp
    lda     call_newkp+1
    sbc     #0
    sta     call_tmp+1
    ldy     #0
    lda     STRP
    sta     (call_tmp), y
    iny
    lda     STRP+1
    sta     (call_tmp), y
    iny
    lda     KP
    sta     (call_tmp), y
    iny
    lda     KP+1
    sta     (call_tmp), y
    lda     call_tmp
    sta     KP
    lda     call_tmp+1
    sta     KP+1

    ; IPC = entry pointer - [entry pointer]
    lda     call_attr
    clc
    adc     #6
    sta     call_dict
    lda     call_attr+1
    adc     #0
    sta     call_dict+1
    ldy     #0
    lda     (call_dict), y
    sta     call_tmp
    iny
    lda     (call_dict), y
    sta     call_tmp+1
    sec
    lda     call_dict
    sbc     call_tmp
    sta     IPC
    lda     call_dict+1
    sbc     call_tmp+1
    sta     IPC+1

    lda     call_newkp
    sta     MP
    lda     call_newkp+1
    sta     MP+1
    lda     call_attr
    clc
    adc     #8
    sta     JTAB
    lda     call_attr+1
    adc     #0
    sta     JTAB+1
    lda     #0
    sta     STRP
    sta     STRP+1
    lda     call_seg
    sta     SEG
    lda     call_seg+1
    sta     SEG+1
    clc
    rts

@overflow:
    lda     #ERR_STKOVFL
    sta     XEQERR
    lda     #0
    sta     XEQERR+1
    sec
    rts

; Static-link patchers used after call_setup.
patch_local:
    ldy     #2                      ; inherit MSDYN as MSSTAT
    lda     (MP), y
    ldy     #0
    sta     (MP), y
    ldy     #3
    lda     (MP), y
    ldy     #1
    sta     (MP), y
    rts

patch_global:
    ldy     #0
    lda     BASE
    sta     (MP), y
    iny
    lda     BASE+1
    sta     (MP), y
    rts

patch_base:
    lda     BASE+1                  ; save BASE on the evaluation stack
    pha
    lda     BASE
    pha
    tsx                             ; saved SP now includes the saved BASE
    txa
    ldy     #10
    sta     (MP), y
    ldy     #0
    lda     (BASE), y               ; inherit the base frame's static link
    sta     (MP), y
    iny
    lda     (BASE), y
    sta     (MP), y
    lda     MP
    sta     BASE
    sta     STKBASE
    lda     MP+1
    sta     BASE+1
    sta     STKBASE+1
    rts

patch_intermediate:
    lda     call_attr+9             ; proc number high byte = lexical level
    sec
    sbc     #1
    sta     call_count              ; target lexical level
    lda     MP
    sta     trv_prev
    lda     MP+1
    sta     trv_prev+1
@check:
    ldy     #4                      ; MSJTAB saved in this frame
    lda     (trv_prev), y
    sta     call_tmp
    iny
    lda     (trv_prev), y
    sta     call_tmp+1
    ldy     #1                      ; high byte of its proc number (lex level)
    lda     (call_tmp), y
    cmp     call_count
    beq     @found

    ldy     #2                      ; follow MSDYN to the caller frame
    lda     (trv_prev), y
    sta     call_tmp
    iny
    lda     (trv_prev), y
    sta     trv_prev+1
    lda     call_tmp
    sta     trv_prev
    lda     trv_prev
    ora     trv_prev+1
    beq     @fallback
    jmp     @check
@found:
    ldy     #2                      ; use the found frame's dynamic link
    lda     (trv_prev), y
    sta     (MP), y
    iny
    lda     (trv_prev), y
    sta     (MP), y
    rts
@fallback:
    ldy     #2                      ; inherit MSDYN as MSSTAT
    lda     (MP), y
    ldy     #0
    sta     (MP), y
    ldy     #3
    lda     (MP), y
    ldy     #1
    sta     (MP), y
    rts

;===============================================================================
; Procedure call opcodes
;===============================================================================
P_CXP:
    ldy     #0
    lda     (IPC), y                ; UB1 = segment number
    sta     call_segno
    inc     IPC
    bne     :+
    inc     IPC+1
:
    ldy     #0
    lda     (IPC), y                ; UB2 = procedure number
    sta     call_proc
    inc     IPC
    bne     :+
    inc     IPC+1
:
    jsr     call_setup
    bcc     @ok
    jmp     MAINLOOP
@ok:
    lda     call_attr+9
    beq     @base
    bmi     @base
    jmp     patch_intermediate
@base:
    jmp     patch_base

P_CGP:
    ldy     #0
    lda     (IPC), y
    sta     call_proc
    inc     IPC
    bne     :+
    inc     IPC+1
:
    lda     #$FF
    sta     call_segno
    jsr     call_setup
    bcc     @ok
    jmp     MAINLOOP
@ok:
    jmp     patch_global

P_CLP:
    ldy     #0
    lda     (IPC), y
    sta     call_proc
    inc     IPC
    bne     :+
    inc     IPC+1
:
    lda     #$FF
    sta     call_segno
    jsr     call_setup
    bcc     @ok
    jmp     MAINLOOP
@ok:
    jmp     patch_local

P_CBP:
    ldy     #0
    lda     (IPC), y
    sta     call_proc
    inc     IPC
    bne     :+
    inc     IPC+1
:
    lda     #$FF
    sta     call_segno
    jsr     call_setup
    bcc     @ok
    jmp     MAINLOOP
@ok:
    jmp     patch_base

P_CIP:
    ldy     #0
    lda     (IPC), y
    sta     call_proc
    inc     IPC
    bne     :+
    inc     IPC+1
:
    lda     #$FF
    sta     call_segno
    jsr     call_setup
    bcc     @ok
    jmp     MAINLOOP
@ok:
    jmp     patch_intermediate

;===============================================================================
; Return common code.  A holds DB (number of words returned).
;===============================================================================
return_common:
    sta     call_count
    sec
    lda     MP
    sbc     #4
    sta     call_tmp
    lda     MP+1
    sbc     #0
    sta     call_tmp+1
    ldy     #0
    lda     (call_tmp), y
    sta     STRP
    iny
    lda     (call_tmp), y
    sta     STRP+1
    iny
    lda     (call_tmp), y
    sta     KP
    iny
    lda     (call_tmp), y
    sta     KP+1

    lda     call_count
    beq     @no_result
    asl     a
    clc
    adc     #11
    tay
@result_loop:
    lda     (MP), y
    pha
    dey
    cpy     #11
    bne     @result_loop
@no_result:
    ldy     #6
    lda     (MP), y
    sta     SEG
    iny
    lda     (MP), y
    sta     SEG+1
    ldy     #4
    lda     (MP), y
    sta     JTAB
    iny
    lda     (MP), y
    sta     JTAB+1
    ldy     #8
    lda     (MP), y
    sta     IPC
    iny
    lda     (MP), y
    sta     IPC+1
    ldy     #2
    lda     (MP), y
    sta     call_tmp
    iny
    lda     (MP), y
    sta     MP+1
    lda     call_tmp
    sta     MP
    jmp     MAINLOOP

P_RNP:
    ldy     #10
    lda     (MP), y
    tax
    txs
    ldy     #0
    lda     (IPC), y
    inc     IPC
    bne     :+
    inc     IPC+1
:
    jmp     return_common

P_RBP:
    ldy     #10
    lda     (MP), y
    tax
    txs
    pla                             ; restore BASE saved by CBP
    sta     BASE
    sta     STKBASE
    pla
    sta     BASE+1
    sta     STKBASE+1
    ldy     #0
    lda     (IPC), y
    inc     IPC
    bne     :+
    inc     IPC+1
:
    jmp     return_common

;===============================================================================
; Data movement opcodes
;===============================================================================

; LOD DB,B / STR DB,B / LDA DB,B share static-chain address calculation.
; int_ptr is left pointing at MP+B+10 (the addressed data word).
lod_str_addr:
    ldy     #0
    lda     (IPC), y                ; DB (levels to traverse)
    tax
    inc     IPC
    bne     :+
    inc     IPC+1
:
    jsr     trvstat
    jsr     get_big
    clc
    tya
    adc     trv_prev
    sta     int_ptr
    txa
    adc     trv_prev+1
    sta     int_ptr+1
    clc
    lda     int_ptr
    adc     #10
    sta     int_ptr
    bcc     :+
    inc     int_ptr+1
:
    rts

P_LOD:
    jsr     lod_str_addr
    ldy     #1
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    jmp     MAINLOOP

P_STR:
    jsr     lod_str_addr
    pla
    ldy     #0
    sta     (int_ptr), y
    pla
    iny
    sta     (int_ptr), y
    jmp     MAINLOOP

P_LDA:
    jsr     lod_str_addr
    lda     int_ptr+1
    pha
    lda     int_ptr
    pha
    jmp     MAINLOOP

; LDE UB,B / STE UB,B share the segment-table address calculation.
lde_ste_addr:
    ldy     #0
    lda     (IPC), y                ; UB (segment number)
    sta     call_segno
    inc     IPC
    bne     :+
    inc     IPC+1
:
    lda     call_segno
    jsr     get_seg_addr
    jsr     get_big
    clc
    tya
    adc     call_seg
    sta     int_ptr
    txa
    adc     call_seg+1
    sta     int_ptr+1
    rts

P_LDE:
    jsr     lde_ste_addr
    ldy     #1
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    jmp     MAINLOOP

P_STE:
    jsr     lde_ste_addr
    pla
    ldy     #0
    sta     (int_ptr), y
    pla
    iny
    sta     (int_ptr), y
    jmp     MAINLOOP

P_LDM:
    ldy     #0
    lda     (IPC), y                ; UB = number of words
    sta     call_tmp
    inc     IPC
    bne     :+
    inc     IPC+1
:
    asl     a
    tay
    pla                             ; source pointer
    sta     int_ptr
    pla
    sta     int_ptr+1
    ldx     call_tmp
    beq     @done
@loop:
    dey
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    dex
    bne     @loop
@done:
    jmp     MAINLOOP

P_STM:
    ldy     #0
    lda     (IPC), y                ; UB = number of words
    sta     call_tmp
    inc     IPC
    bne     :+
    inc     IPC+1
:
    asl     a
    tay
    tsx
    txa
    clc
    adc     call_tmp
    adc     call_tmp
    tax
    lda     $0101, x                ; destination pointer below the words
    sta     int_ptr
    lda     $0102, x
    sta     int_ptr+1
    ldx     call_tmp
    beq     @pop_ptr
    ldy     #0
@loop:
    pla
    sta     (int_ptr), y
    iny
    pla
    sta     (int_ptr), y
    iny
    dex
    bne     @loop
@pop_ptr:
    pla
    pla
    jmp     MAINLOOP

P_MOV:
    pla                             ; source pointer
    sta     int_ptr
    pla
    sta     int_ptr+1
    pla                             ; destination pointer
    sta     int_ptr2
    pla
    sta     int_ptr2+1
    jsr     get_big                 ; BIG = byte count (2 * word count)
    stx     call_count+1
    sty     call_count
@loop:
    lda     call_count
    ora     call_count+1
    beq     @done
    ldy     #0
    lda     (int_ptr), y
    sta     (int_ptr2), y
    inc     int_ptr
    bne     :+
    inc     int_ptr+1
:
    inc     int_ptr2
    bne     :+
    inc     int_ptr2+1
:
    lda     call_count
    bne     :+
    dec     call_count+1
:
    dec     call_count
    jmp     @loop
@done:
    jmp     MAINLOOP

;===============================================================================
; Integer comparisons
;===============================================================================
P_EQUI:
    jsr     cmp16
    beq     @true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@true:
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP

P_NEQI:
    jsr     cmp16
    bne     @true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@true:
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP

P_LESI:
    jsr     cmp16_signed
    bmi     @true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@true:
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP

P_LEQI:
    jsr     cmp16_signed
    bmi     @true
    beq     @true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@true:
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP

P_GTRI:
    jsr     cmp16_signed
    beq     @false
    bpl     @true
@false:
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@true:
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP

P_GEQI:
    jsr     cmp16_signed
    bmi     @false
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP
@false:
    lda     #0
    pha
    pha
    jmp     MAINLOOP

;===============================================================================
; NOP, BPT, XIT
;===============================================================================
P_NOP:
P_NOP2:
    jmp     MAINLOOP
P_BPT:
    jmp     MAINLOOP
P_XIT:
    jmp     COLD_START

;===============================================================================
; Additional p-code opcode implementations / stubs
;===============================================================================
P_ABI:
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    bpl     @abi_done
    lda     #0
    sec
    sbc     int_tmp
    sta     int_tmp
    lda     #0
    sbc     int_tmp+1
    sta     int_tmp+1
@abi_done:
    lda     int_tmp+1
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; Real number helpers
;
; A UCSD REAL occupies four stack bytes (pushed sign/exponent, mantissa high,
; mid, low).  fp_res/fp_saved store the unpacked byte order:
;   [0] sign + exponent high bits
;   [1] exponent low bit + mantissa high 7 bits
;   [2] mantissa middle
;   [3] mantissa low
;===============================================================================
float_int:
    pla                             ; save JSR return address
    sta     call_dest
    pla
    sta     call_dest+1
    pla                             ; integer low byte
    sta     int_tmp
    pla                             ; integer high byte
    sta     int_tmp+1
    lda     #0
    sta     fp_res
    sta     fp_res+1
    sta     fp_res+2
    sta     fp_res+3
    lda     int_tmp
    ora     int_tmp+1
    beq     @fi_return
    ldx     #142                    ; initial exponent (per Apple p-machine)
    lda     int_tmp+1
    bpl     @fi_shift
    lda     #$80                    ; negative
    sta     fp_res
    lda     #0                      ; two's complement
    sec
    sbc     int_tmp
    sta     int_tmp
    lda     #0
    sbc     int_tmp+1
    sta     int_tmp+1
@fi_shift:
    dex
    asl     int_tmp
    rol     int_tmp+1
    bpl     @fi_shift
    txa
    lsr     a                       ; exponent high 7 bits
    ora     fp_res                  ; sign bit
    sta     fp_res
    lda     int_tmp+1
    and     #$7F                    ; mantissa high 7 bits
    sta     fp_res+1
    txa
    and     #1
    beq     @fi_mid
    lda     fp_res+1
    ora     #$80                    ; exponent low bit
    sta     fp_res+1
@fi_mid:
    lda     int_tmp
    sta     fp_res+2                ; mantissa middle
@fi_return:
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

push_fp_res:
    pla                             ; preserve JSR return around pushed bytes
    sta     call_dest
    pla
    sta     call_dest+1
    lda     fp_res
    pha
    lda     fp_res+1
    pha
    lda     fp_res+2
    pha
    lda     fp_res+3
    pha
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

push_fp_saved:
    pla                             ; preserve JSR return around pushed bytes
    sta     call_dest
    pla
    sta     call_dest+1
    lda     fp_saved
    pha
    lda     fp_saved+1
    pha
    lda     fp_saved+2
    pha
    lda     fp_saved+3
    pha
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

;===============================================================================
; Internal FP work areas
;   [0] sign ($00/$80), [1] biased exponent, [2..5] mantissa (high->low)
; String-packing rules follow the Apple p-machine POPFL/PUSHFL routines.
;===============================================================================
real_pop_a:
    lda     #<fp_a
    sta     fp_ptr
    lda     #>fp_a
    sta     fp_ptr+1
    jmp     real_pop

real_pop_b:
    lda     #<fp_b
    sta     fp_ptr
    lda     #>fp_b
    sta     fp_ptr+1
    jmp     real_pop

real_pop:
    pla                             ; preserve JSR return address
    sta     call_dest
    pla
    sta     call_dest+1
    pla                             ; mantissa low
    sta     fp_raw+3
    pla                             ; mantissa middle
    sta     fp_raw+2
    pla                             ; exponent low bit + mantissa high
    sta     fp_raw+1
    pla                             ; sign + exponent high bits
    sta     fp_raw
    ldy     #0
    lda     fp_raw
    and     #$80
    sta     (fp_ptr),y
    iny
    lda     fp_raw
    and     #$7F
    asl     a
    ldx     fp_raw+1
    bpl     :+
    ora     #1
:   sta     (fp_ptr),y
    iny
    lda     fp_raw+1
    and     #$7F
    ora     #$80
    sta     (fp_ptr),y
    iny
    lda     fp_raw+2
    sta     (fp_ptr),y
    iny
    lda     fp_raw+3
    sta     (fp_ptr),y
    iny
    lda     #0                      ; guard byte
    sta     (fp_ptr),y
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

push_fp_c:
    lda     #<fp_c
    sta     fp_ptr
    lda     #>fp_c
    sta     fp_ptr+1
    jmp     real_push

real_push:
    pla                             ; preserve JSR return address
    sta     call_dest
    pla
    sta     call_dest+1
    ldy     #1
    lda     (fp_ptr),y
    lsr     a
    sta     fp_raw                  ; sign + exponent high bits
    ldy     #0
    lda     (fp_ptr),y
    ora     fp_raw
    sta     fp_raw
    ldy     #1
    lda     (fp_ptr),y
    and     #1
    beq     @rp_even
    lda     #$80
    sta     fp_raw+1
    jmp     @rp_mant
@rp_even:
    lda     #0
    sta     fp_raw+1
@rp_mant:
    ldy     #2
    lda     (fp_ptr),y
    and     #$7F
    ora     fp_raw+1
    sta     fp_raw+1
    ldy     #3
    lda     (fp_ptr),y
    sta     fp_raw+2
    ldy     #4
    lda     (fp_ptr),y
    sta     fp_raw+3
    lda     fp_raw
    pha
    lda     fp_raw+1
    pha
    lda     fp_raw+2
    pha
    lda     fp_raw+3
    pha
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

fp_zero_c:
    lda     #0
    sta     fp_c
    sta     fp_c+1
    sta     fp_c+2
    sta     fp_c+3
    sta     fp_c+4
    sta     fp_c+5
    rts

fp_copy_a_c:
    ldx     #5
@copy_a:
    lda     fp_a,x
    sta     fp_c,x
    dex
    bpl     @copy_a
    rts

fp_copy_b_c:
    ldx     #5
@copy_b:
    lda     fp_b,x
    sta     fp_c,x
    dex
    bpl     @copy_b
    rts

fp_swap_ab:
    ldx     #5
@swap:
    lda     fp_a,x
    pha
    lda     fp_b,x
    sta     fp_a,x
    pla
    sta     fp_b,x
    dex
    bpl     @swap
    rts

fp_shift_right_a:
    lda     fp_a+2
    lsr     a
    sta     fp_a+2
    lda     fp_a+3
    ror     a
    sta     fp_a+3
    lda     fp_a+4
    ror     a
    sta     fp_a+4
    lda     fp_a+5
    ror     a
    sta     fp_a+5
    bcc     @sra_done
    lda     fp_a+5
    ora     #1
    sta     fp_a+5
@sra_done:
    rts

fp_shift_right_b:
    lda     fp_b+2
    lsr     a
    sta     fp_b+2
    lda     fp_b+3
    ror     a
    sta     fp_b+3
    lda     fp_b+4
    ror     a
    sta     fp_b+4
    lda     fp_b+5
    ror     a
    sta     fp_b+5
    bcc     @srb_done
    lda     fp_b+5
    ora     #1
    sta     fp_b+5
@srb_done:
    rts

fp_shift_right_c:
    lda     fp_c+2
    lsr     a
    sta     fp_c+2
    lda     fp_c+3
    ror     a
    sta     fp_c+3
    lda     fp_c+4
    ror     a
    sta     fp_c+4
    lda     fp_c+5
    ror     a
    sta     fp_c+5
    bcc     @src_done
    lda     fp_c+5
    ora     #1
    sta     fp_c+5
@src_done:
    rts

fp_shift_left_c:
    lda     fp_c+5
    asl     a
    sta     fp_c+5
    lda     fp_c+4
    rol     a
    sta     fp_c+4
    lda     fp_c+3
    rol     a
    sta     fp_c+3
    lda     fp_c+2
    rol     a
    sta     fp_c+2
    rts

fp_bump_c:
    bcc     @bump_done
    lda     fp_c+2
    ror     a                       ; carry from add/round becomes the new MSB
    sta     fp_c+2
    lda     fp_c+3
    ror     a
    sta     fp_c+3
    lda     fp_c+4
    ror     a
    sta     fp_c+4
    lda     fp_c+5
    ror     a
    sta     fp_c+5
    bcc     @bump_sticky_done
    lda     fp_c+5
    ora     #1                      ; preserve a shifted-out guard bit
    sta     fp_c+5
@bump_sticky_done:
    inc     fp_c+1
@bump_done:
    rts

fp_round_c:
    clc
    lda     fp_c+5
    rol     a                       ; guard MSB is the round bit
    sta     fp_c+5
    bcc     @round_done
    inc     fp_c+4
    bne     @round_mant_done
    inc     fp_c+3
    bne     @round_mant_done
    inc     fp_c+2
@round_mant_done:
    lda     fp_c+5
    bne     @round_check_carry
    lsr     fp_c+4
    asl     fp_c+4                  ; tie-to-even: clear the low mantissa bit
@round_check_carry:
    lda     fp_c+2
    clc
    bne     @round_done
    sec                             ; mantissa overflow needs a final BUMP EX
@round_done:
    rts

; FPMUL/DVR finish: BUMPEX, ROUND, BUMPEX (no left normalization).
fp_finish_c:
    jsr     fp_bump_c
    jsr     fp_round_c
    jmp     fp_bump_c

fp_normalize_c:
    lda     fp_c+2
    bmi     @round
@norm_loop:
    jsr     fp_shift_left_c
    dec     fp_c+1
    lda     fp_c+2
    bpl     @norm_loop
@round:
    jsr     fp_round_c
    jsr     fp_bump_c
    rts

fp_align_ab:
    lda     fp_a+1
    cmp     fp_b+1
    beq     @aligned
    bcc     @a_smaller
@b_smaller:
    jsr     fp_shift_right_b
    inc     fp_b+1
    lda     fp_b+1
    cmp     fp_a+1
    bne     @b_smaller
    rts
@a_smaller:
    jsr     fp_shift_right_a
    inc     fp_a+1
    lda     fp_a+1
    cmp     fp_b+1
    bne     @a_smaller
@aligned:
    rts

fp_add_mant:
    jsr     fp_align_ab
    lda     fp_a+1
    sta     fp_c+1
    clc
    lda     fp_a+5
    adc     fp_b+5
    sta     fp_c+5
    lda     fp_a+4
    adc     fp_b+4
    sta     fp_c+4
    lda     fp_a+3
    adc     fp_b+3
    sta     fp_c+3
    lda     fp_a+2
    adc     fp_b+2
    sta     fp_c+2
    jsr     fp_bump_c
@add_norm:
    jmp     fp_finish_c

fp_sub_mant:
    jsr     fp_align_ab
    lda     fp_a+1
    sta     fp_c+1
    ; Apple SUBFL computes work2 - work1; A is work1 and B is work2.
    sec
    lda     fp_b+5
    sbc     fp_a+5
    sta     fp_c+5
    lda     fp_b+4
    sbc     fp_a+4
    sta     fp_c+4
    lda     fp_b+3
    sbc     fp_a+3
    sta     fp_c+3
    lda     fp_b+2
    sbc     fp_a+2
    sta     fp_c+2
    lda     fp_c+2
    ora     fp_c+3
    ora     fp_c+4
    ora     fp_c+5
    bne     @sub_norm
    jsr     fp_zero_c
    lda     #0
    sta     fp_c                    ; zero has no sign
    rts
@sub_norm:
    jmp     fp_normalize_c

; Compare absolute magnitudes.  call_tmp = 1 when |A| > |B| (the Apple
; C_S_FL swap condition), otherwise 0; call_tmp = 0 also covers equality.
fp_cmp_abs:
    lda     fp_a+1
    cmp     fp_b+1
    bcc     @mag_not_greater
    bne     @mag_greater
    lda     fp_a+2
    cmp     fp_b+2
    bcc     @mag_not_greater
    bne     @mag_greater
    lda     fp_a+3
    cmp     fp_b+3
    bcc     @mag_not_greater
    bne     @mag_greater
    lda     fp_a+4
    cmp     fp_b+4
    bcc     @mag_not_greater
    bne     @mag_greater
    lda     fp_a+5
    cmp     fp_b+5
    bcc     @mag_not_greater
    bne     @mag_greater
@mag_not_greater:
    lda     #0
    sta     call_tmp
    rts
@mag_greater:
    lda     #1
    sta     call_tmp
    rts

fp_mul:
    lda     fp_a+1
    bne     @mul_a_ok
    jmp     @mul_zero
@mul_a_ok:
    lda     fp_b+1
    bne     @mul_nonzero
    jmp     @mul_zero
@mul_nonzero:
    lda     fp_a
    eor     fp_b
    sta     fp_tmp                  ; result sign
    lda     fp_a+1
    clc
    adc     fp_b+1
    sec
    sbc     #127                    ; bias adjustment
    sta     fp_tmp+1                ; result exponent
    lda     #0
    sta     fp_c+2
    sta     fp_c+3
    sta     fp_c+4
    sta     fp_c+5
    ldx     #24
@mul_loop:
    lda     fp_a+2                  ; shift multiplicand right 24 bits
    lsr     a
    sta     fp_a+2
    lda     fp_a+3
    ror     a
    sta     fp_a+3
    lda     fp_a+4
    ror     a
    sta     fp_a+4
    bcc     @mul_next
    clc                             ; add multiplicand to the result
    lda     fp_c+4
    adc     fp_b+4
    sta     fp_c+4
    lda     fp_c+3
    adc     fp_b+3
    sta     fp_c+3
    lda     fp_c+2
    adc     fp_b+2
    sta     fp_c+2
@mul_next:
    dex
    beq     @mul_done
    lda     fp_c+2                  ; shift accumulated result right, carrying in the add bit
    ror     a
    sta     fp_c+2
    lda     fp_c+3
    ror     a
    sta     fp_c+3
    lda     fp_c+4
    ror     a
    sta     fp_c+4
    lda     fp_c+5
    ror     a
    sta     fp_c+5
    bcc     @mul_loop
    lda     fp_c+5
    ora     #1
    sta     fp_c+5
    jmp     @mul_loop
@mul_done:
    lda     fp_tmp
    sta     fp_c
    lda     fp_tmp+1
    sta     fp_c+1
    jmp     fp_finish_c
@mul_zero:
    jmp     fp_zero_c

;-------------------------------------------------------------------------------
; ABR - clear the sign bit of the real on TOS
;-------------------------------------------------------------------------------
P_ABR:
    tsx
    lda     $0104,x
    asl     a
    lsr     a
    sta     $0104,x
    jmp     MAINLOOP

;-------------------------------------------------------------------------------
; NGR - negate the real on TOS (no change for zero)
;-------------------------------------------------------------------------------
P_NGR:
    tsx
    lda     $0101,x                 ; test mantissa low/middle/high bits
    ora     $0102,x
    sta     call_tmp
    lda     $0103,x                 ; includes exponent low bit
    ora     call_tmp
    beq     @ngr_zero
    lda     $0104,x
    eor     #$80
    sta     $0104,x
@ngr_zero:
    jmp     MAINLOOP

;-------------------------------------------------------------------------------
; FLT - float the integer on TOS
; FLO - float the integer below the real on TOS, leaving both as reals
;-------------------------------------------------------------------------------
P_FLT:
    jsr     float_int
    jsr     push_fp_res
    jmp     MAINLOOP

P_FLO:
    pla                             ; pop the real on TOS into fp_saved
    sta     fp_saved+3
    pla
    sta     fp_saved+2
    pla
    sta     fp_saved+1
    pla
    sta     fp_saved
    jsr     float_int               ; float the integer now on TOS
    jsr     push_fp_res
    jsr     push_fp_saved
    jmp     MAINLOOP

;-------------------------------------------------------------------------------
; ADR - add reals (tos-1 + tos)
; SBR - subtract reals (tos-1 - tos)
;-------------------------------------------------------------------------------
P_ADR:
    jsr     real_pop_a              ; TOS
    jsr     real_pop_b              ; TOS-1
    lda     fp_a+1
    bne     @adr_a_ok
    jsr     fp_copy_b_c
    jmp     @adr_push
@adr_a_ok:
    lda     fp_b+1
    bne     @adr_b_ok
    jsr     fp_copy_a_c
    jmp     @adr_push
@adr_b_ok:
    lda     fp_a
    eor     fp_b
    bmi     @adr_diff_signs
    lda     fp_b                    ; result sign matches the operands
    sta     fp_c
    jsr     fp_add_mant
    jmp     @adr_push
@adr_diff_signs:
    jsr     fp_cmp_abs
    lda     call_tmp
    bne     @adr_swap
    lda     fp_b                    ; |A| <= |B|: sign of B wins
    sta     fp_c
    jsr     fp_sub_mant
    jmp     @adr_push
@adr_swap:
    jsr     fp_swap_ab              ; make B the larger magnitude
    lda     fp_b                    ; result sign comes from the larger operand
    sta     fp_c
    jsr     fp_sub_mant
@adr_push:
    jsr     push_fp_c
    jmp     MAINLOOP

P_SBR:
    jsr     real_pop_a              ; subtrahend
    jsr     real_pop_b              ; minuend
    lda     fp_a+1
    bne     @sbr_a_ok
    jsr     fp_copy_b_c
    jmp     @sbr_push
@sbr_a_ok:
    lda     fp_b+1
    bne     @sbr_b_ok
    jsr     fp_copy_a_c
    lda     fp_c
    eor     #$80                    ; 0 - x = -x
    sta     fp_c
    jmp     @sbr_push
@sbr_b_ok:
    lda     fp_a
    eor     fp_b
    bmi     @sbr_diff_signs
    ; Same signs: |B| - |A|, with the sign of the larger operand (negated
    ; when the subtrahend is larger).
    jsr     fp_cmp_abs
    lda     call_tmp
    bne     @sbr_same_swap
    lda     fp_b
    sta     fp_c
    jsr     fp_sub_mant
    jmp     @sbr_push
@sbr_same_swap:
    jsr     fp_swap_ab
    lda     fp_b
    eor     #$80
    sta     fp_c
    jsr     fp_sub_mant
    jmp     @sbr_push
@sbr_diff_signs:
    ; B - (-A) adds the magnitudes; the result keeps B's sign.
    lda     fp_b
    sta     fp_c
    jsr     fp_add_mant
@sbr_push:
    jsr     push_fp_c
    jmp     MAINLOOP

;-------------------------------------------------------------------------------
; MPR - multiply reals
; SQR - square the real on TOS
;-------------------------------------------------------------------------------
P_MPR:
    jsr     real_pop_a
    jsr     real_pop_b
    jsr     fp_mul
    jsr     push_fp_c
    jmp     MAINLOOP

P_SQR:
    jsr     real_pop_a
    ldx     #5
@copy_sqr:
    lda     fp_a,x
    sta     fp_b,x
    dex
    bpl     @copy_sqr
    jsr     fp_mul
    jsr     push_fp_c
    jmp     MAINLOOP

;-------------------------------------------------------------------------------
; DVR - divide reals (tos-1 / tos)
;-------------------------------------------------------------------------------
fp_div:
    lda     fp_a
    eor     fp_b
    sta     fp_c                    ; result sign

    ; result exponent = exp(dividend) - exp(divisor) + 127
    lda     #0
    sta     fp_tmp
    lda     fp_b+1
    sec
    sbc     fp_a+1
    sta     fp_c+1
    lda     #0
    sbc     #0
    sta     fp_tmp+1                ; sign extension of the exponent difference
    clc
    lda     fp_c+1
    adc     #127
    sta     fp_c+1
    lda     fp_tmp+1
    adc     #0
    sta     fp_tmp+1
    bne     @div_error
    lda     fp_c+1
    beq     @div_error
    cmp     #255
    beq     @div_error

    lda     #0
    sta     fp_c+2
    sta     fp_c+3
    sta     fp_c+4
    sta     fp_c+5
    ldx     #32
@div_loop:
    sec
    lda     fp_b+5
    sbc     fp_a+5
    sta     fp_tmp+1
    lda     fp_b+4
    sbc     fp_a+4
    sta     fp_tmp
    lda     fp_b+3
    sbc     fp_a+3
    tay
    lda     fp_b+2
    sbc     fp_a+2
    bcc     @div_shift              ; borrow: quotient bit is 0
    sta     fp_b+2                  ; no borrow: keep the reduced dividend
    sty     fp_b+3
    lda     fp_tmp
    sta     fp_b+4
    lda     fp_tmp+1
    sta     fp_b+5
@div_shift:
    rol     fp_c+5
    rol     fp_c+4
    rol     fp_c+3
    rol     fp_c+2
    dex
    bne     @div_loop
    jsr     fp_finish_c
    clc
    rts
@div_error:
    sec
    rts

P_DVR:
    jsr     real_pop_a              ; divisor
    jsr     real_pop_b              ; dividend
    lda     fp_a+1
    bne     @dvr_a_ok
    lda     #ERR_DIV0
    jsr     set_exec_error
    jmp     MAINLOOP
@dvr_a_ok:
    lda     fp_b+1
    bne     @dvr_b_ok
    jsr     fp_zero_c
    jsr     push_fp_c
    jmp     MAINLOOP
@dvr_b_ok:
    jsr     fp_div
    bcs     @dvr_float_error
    jsr     push_fp_c
    jmp     MAINLOOP
@dvr_float_error:
    lda     #ERR_FLOAT
    jsr     set_exec_error
    jmp     MAINLOOP

; Packed-array constants share the string-constant loader near P_LSA.
P_LPA:
    lda     #0
    sta     str_mode
    jsr     load_str_const
    jmp     MAINLOOP

;===============================================================================
; Set-operation helpers
;
; A p-System set is a length word (number of 16-bit words) followed by that
; many data words on the evaluation stack.  Bit 0 of word 0 is set element 0,
; bit 15 of word 31 is set element 511.  Operands are copied to scratch
; buffers, combined, then pushed back in the order word 0 is on top.
;===============================================================================
set_zero_a:
    ldy     #SET_MAX_WORDS*2-1
    lda     #0
@za_loop:
    sta     SET_A,y
    dey
    bpl     @za_loop
    rts

set_zero_b:
    ldy     #SET_MAX_WORDS*2-1
    lda     #0
@zb_loop:
    sta     SET_B,y
    dey
    bpl     @zb_loop
    rts

; int_ptr -> destination buffer.  Pop a length word followed by its data.
; Called via JSR; pops our return address first, then reads set operands.
set_pop_set:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    pla
    sta     set_size
    pla                             ; length high byte
    bne     @sps_bad
    lda     set_size
    cmp     #SET_MAX_WORDS+1
    bcs     @sps_bad
    ldx     set_size
    beq     @sps_done
    ldy     #0
@sps_loop:
    pla
    sta     (int_ptr),y
    iny
    pla
    sta     (int_ptr),y
    iny
    dex
    bne     @sps_loop
@sps_done:
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts
@sps_bad:
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    lda     #ERR_RANGE
    jmp     exec_error

; int_ptr -> result buffer.  Push data words (word 0 last) then length word.
; Called via JSR; pops our return address first because we push onto the
; 6502/p-machine stack.
set_push_result:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    ldx     set_size
@spr_next:
    cpx     #0
    beq     @spr_length
    dex
    txa
    asl     a
    tay
    iny
    lda     (int_ptr),y             ; high byte
    pha
    dey
    lda     (int_ptr),y             ; low byte
    pha
    jmp     @spr_next
@spr_length:
    lda     #0
    pha
    lda     set_size
    pha
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

; Pop a word into set_low/set_high (low byte first on the stack).
; Called via JSR; pops our return address first.
set_pop_word:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    pla
    sta     set_low
    pla
    sta     set_low+1
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

; P_INT - set intersection.  Result has max(sizeA,sizeB) words; words above
; the common prefix are zero.
P_INT:
    jsr     set_zero_a
    jsr     set_zero_b
    lda     #<SET_B
    sta     int_ptr
    lda     #>SET_B
    sta     int_ptr+1
    jsr     set_pop_set
    lda     set_size
    sta     set_size_b
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_pop_set
    lda     set_size
    sta     set_size_a
    lda     set_size_a
    cmp     set_size_b
    bcs     @int_a_ge
    lda     set_size_b
    sta     set_size
    lda     set_size_a
    jmp     @int_min
@int_a_ge:
    lda     set_size_a
    sta     set_size
    lda     set_size_b
@int_min:
    sta     set_n
    ldx     #0
@int_loop:
    cpx     set_n
    bcs     @int_push
    txa
    asl     a
    tay
    lda     SET_A,y
    and     SET_B,y
    sta     SET_A,y
    iny
    lda     SET_A,y
    and     SET_B,y
    sta     SET_A,y
    inx
    jmp     @int_loop
@int_push:
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_push_result
    jmp     MAINLOOP

; P_DIF - set difference: A AND NOT B.  High words of A are left untouched.
P_DIF:
    jsr     set_zero_a
    jsr     set_zero_b
    lda     #<SET_B
    sta     int_ptr
    lda     #>SET_B
    sta     int_ptr+1
    jsr     set_pop_set
    lda     set_size
    sta     set_size_b
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_pop_set
    lda     set_size
    sta     set_size_a
    lda     set_size_a
    sta     set_size
    cmp     set_size_b
    bcs     @dif_min
    lda     set_size_a
@dif_min:
    sta     set_n
    ldx     #0
@dif_loop:
    cpx     set_n
    bcs     @dif_push
    txa
    asl     a
    tay
    lda     SET_B,y
    eor     #$FF
    and     SET_A,y
    sta     SET_A,y
    iny
    lda     SET_B,y
    eor     #$FF
    and     SET_A,y
    sta     SET_A,y
    inx
    jmp     @dif_loop
@dif_push:
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_push_result
    jmp     MAINLOOP

; P_UNI - set union.  Result has max(sizeA,sizeB) words.
P_UNI:
    jsr     set_zero_a
    jsr     set_zero_b
    lda     #<SET_B
    sta     int_ptr
    lda     #>SET_B
    sta     int_ptr+1
    jsr     set_pop_set
    lda     set_size
    sta     set_size_b
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_pop_set
    lda     set_size
    sta     set_size_a
    lda     set_size_a
    cmp     set_size_b
    bcs     @uni_a_ge
    lda     set_size_b
    sta     set_size
    lda     set_size_a
    sta     set_n
    jmp     @uni_or
@uni_a_ge:
    lda     set_size_a
    sta     set_size
    lda     set_size_b
    sta     set_n
@uni_or:
    ldx     #0
@uni_loop:
    cpx     set_n
    bcs     @uni_tail
    txa
    asl     a
    tay
    lda     SET_A,y
    ora     SET_B,y
    sta     SET_A,y
    iny
    lda     SET_A,y
    ora     SET_B,y
    sta     SET_A,y
    inx
    jmp     @uni_loop
@uni_tail:
    lda     set_size
    cmp     set_size_a
    beq     @uni_push
    ldx     set_size_a
@uni_copy:
    cpx     set_size
    bcs     @uni_push
    txa
    asl     a
    tay
    lda     SET_B,y
    sta     SET_A,y
    iny
    lda     SET_B,y
    sta     SET_A,y
    inx
    jmp     @uni_copy
@uni_push:
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_push_result
    jmp     MAINLOOP

; P_INN - set membership.  The set is below the integer operand.
P_INN:
    jsr     set_zero_a
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_pop_set
    jsr     set_pop_word
    lda     set_low+1
    cmp     #2
    bcs     @inn_false              ; >= 512
    ; word index = value / 16 = high*16 + low/16
    lda     set_low
    lsr     a
    lsr     a
    lsr     a
    lsr     a
    sta     set_w
    lda     set_low+1
    asl     a
    asl     a
    asl     a
    asl     a
    ora     set_w
    cmp     set_size
    bcs     @inn_false
    asl     a
    sta     set_w                   ; byte offset of the word
    lda     set_low
    and     #$0F
    cmp     #8
    bcc     @inn_low_byte
    sbc     #8                      ; carry is set (value >= 8)
    tay
    ldx     set_w
    inx
    lda     SET_A,x
    and     set_bitval,y
    bne     @inn_true
    jmp     @inn_false
@inn_low_byte:
    tay
    ldx     set_w
    lda     SET_A,x
    and     set_bitval,y
    beq     @inn_false
@inn_true:
    lda     #0
    pha
    lda     #1
    pha
    jmp     MAINLOOP
@inn_false:
    lda     #0
    pha
    pha
    jmp     MAINLOOP

; P_SGS - singleton set: build [value..value].
P_SGS:
    jsr     set_pop_word
    lda     set_low
    sta     set_high
    lda     set_low+1
    sta     set_high+1
    jmp     set_build_subrange

; P_SRS - subrange set [low..high].  Stack: [low] [high] -> [set].
P_SRS:
    jsr     set_pop_word             ; high bound
    lda     set_low
    sta     set_high
    lda     set_low+1
    sta     set_high+1
    jsr     set_pop_word             ; low bound
    ; fall through

; Build the set [set_low..set_high] into SET_A and push it.
set_build_subrange:
    lda     set_low+1
    bpl     @sbr_low_ok
    jmp     @sbr_range_error
@sbr_low_ok:
    and     #$FE
    beq     @sbr_low_in_range
    jmp     @sbr_range_error
@sbr_low_in_range:
    lda     set_high+1
    bpl     @sbr_high_ok
    jmp     @sbr_range_error
@sbr_high_ok:
    and     #$FE
    beq     @sbr_high_in_range
    jmp     @sbr_range_error
@sbr_high_in_range:
    ; if high < low, return empty set
    lda     set_high+1
    cmp     set_low+1
    bcc     @sbr_empty
    bne     @sbr_not_empty
    lda     set_high
    cmp     set_low
    bcs     @sbr_not_empty
@sbr_empty:
    lda     #0
    sta     set_size
    jmp     @sbr_push
@sbr_not_empty:
    jsr     set_zero_a
    lda     set_low
    lsr     a
    lsr     a
    lsr     a
    lsr     a
    sta     set_wi                  ; first word index
    lda     set_high
    lsr     a
    lsr     a
    lsr     a
    lsr     a
    sta     set_w                   ; last word index
    clc
    adc     #1
    sta     set_size
    lda     set_low
    and     #$0F
    asl     a
    tay
    lda     set_mask_from,y
    sta     set_mask2
    lda     set_mask_from+1,y
    sta     set_mask2+1
    lda     set_high
    and     #$0F
    asl     a
    tay                             ; Y = table index for high mask
    lda     set_w
    cmp     set_wi
    bne     @sbr_multi
    ; Single word: keep bits from low through high.
    lda     set_mask2
    and     set_mask_to,y
    sta     set_mask2
    lda     set_mask2+1
    and     set_mask_to+1,y
    sta     set_mask2+1
    lda     set_wi
    asl     a
    tay
    lda     set_mask2
    sta     SET_A,y
    iny
    lda     set_mask2+1
    sta     SET_A,y
    jmp     @sbr_push
@sbr_multi:
    ; First word keeps bits from low upward.
    lda     set_wi
    asl     a
    tay
    lda     set_mask2
    sta     SET_A,y
    iny
    lda     set_mask2+1
    sta     SET_A,y
    ; Any intervening words are all ones.
    ldx     set_wi
    inx
@sbr_mid_loop:
    cpx     set_w
    bcs     @sbr_last
    txa
    asl     a
    tay
    lda     #$FF
    sta     SET_A,y
    iny
    sta     SET_A,y
    inx
    jmp     @sbr_mid_loop
@sbr_last:
    ; Last word keeps bits up through high.
    ldx     set_w
    txa
    asl     a
    tay
    lda     set_mask_to,y
    sta     SET_A,y
    iny
    lda     set_mask_to+1,y
    sta     SET_A,y
@sbr_push:
    lda     #<SET_A
    sta     int_ptr
    lda     #>SET_A
    sta     int_ptr+1
    jsr     set_push_result
    jmp     MAINLOOP
@sbr_range_error:
    lda     #ERR_RANGE
    jmp     exec_error

; SQI - square integer: duplicate TOS and multiply.
P_SQI:
    tsx
    lda     $0102,x
    pha
    lda     $0101,x
    pha
    jmp     P_MPI

; CHK - ensure lower <= value <= upper, leaving value on the stack.
P_CHK:
    jsr     set_pop_word             ; upper bound
    lda     set_low
    sta     set_high
    lda     set_low+1
    sta     set_high+1
    jsr     set_pop_word             ; lower bound
    tsx
    lda     $0101,x
    sta     set_w                    ; value low
    lda     $0102,x
    sta     set_w+1                  ; value high
    ; cmp16_signed sets N when A < B and Z when equal; compare value - lower
    lda     set_w+1
    pha
    lda     set_w
    pha
    lda     set_low+1
    pha
    lda     set_low
    pha
    jsr     cmp16_signed
    bpl     @chk_upper
    jmp     @chk_error
@chk_upper:
    ; and value - upper
    lda     set_w+1
    pha
    lda     set_w
    pha
    lda     set_high+1
    pha
    lda     set_high
    pha
    jsr     cmp16_signed
    bmi     @chk_done               ; value < upper
    beq     @chk_done               ; value = upper
    jmp     @chk_error
@chk_done:
    jmp     MAINLOOP
@chk_error:
    lda     #ERR_RANGE
    jmp     exec_error

; Bit masks for set membership and subrange construction.
set_bitval:
    .byte   1,2,4,8,16,32,64,128

; Mask for bits 0..n (low byte, high byte pairs).
set_mask_to:
    .byte   $01,$00, $03,$00, $07,$00, $0F,$00
    .byte   $1F,$00, $3F,$00, $7F,$00, $FF,$00
    .byte   $FF,$01, $FF,$03, $FF,$07, $FF,$0F
    .byte   $FF,$1F, $FF,$3F, $FF,$7F, $FF,$FF

; Mask for bits n..15 (low byte, high byte pairs).
set_mask_from:
    .byte   $FF,$FF, $FE,$FF, $FC,$FF, $F8,$FF
    .byte   $F0,$FF, $E0,$FF, $C0,$FF, $80,$FF
    .byte   $00,$FF, $00,$FE, $00,$FC, $00,$F8
    .byte   $00,$F0, $00,$E0, $00,$C0, $00,$80

;===============================================================================
; set_exec_error - record an execution error code in XEQERR
; exec_error     - record the error and resume the main loop
;===============================================================================
set_exec_error:
    sta     XEQERR
    lda     #0
    sta     XEQERR+1
    rts

exec_error:
    jsr     set_exec_error
    jmp     MAINLOOP

;===============================================================================
; IXS - Index String Array
; TOS is a 1-based index word, TOS-1 a byte pointer to a string whose first
; byte holds its current length.  The reference checks 1 <= index <= length
; and leaves both operands on the stack.
;===============================================================================
P_IXS:
    tsx
    lda     $0102, x                ; index high byte
    bne     @ixs_error
    lda     $0101, x                ; index low byte
    beq     @ixs_error
    sta     call_tmp
    ldy     $0103, x                ; string pointer low
    lda     $0104, x                ; string pointer high
    sta     int_ptr+1
    sty     int_ptr
    ldy     #0
    lda     call_tmp                ; A=index, compare with string length
    cmp     (int_ptr), y
    bcc     @ixs_ok
    beq     @ixs_ok
@ixs_error:
    lda     #ERR_RANGE
    jmp     exec_error
@ixs_ok:
    jmp     MAINLOOP

;===============================================================================
; SAS - String Assign
; TOS is either a character (high byte zero) or a string pointer; TOS-1 is
; the destination byte pointer.  The UB operand is the declared destination
; size.
;===============================================================================
P_SAS:
    ldy     #0
    lda     (IPC), y                ; declared destination size
    sta     call_count
    inc     IPC
    bne     :+
    inc     IPC+1
:
    pla                             ; source low
    sta     int_ptr
    pla                             ; source high
    sta     int_ptr+1
    pla                             ; destination low
    sta     int_ptr2
    pla                             ; destination high
    sta     int_ptr2+1
    lda     int_ptr+1
    bne     @sas_string
    lda     int_ptr
    beq     @sas_overflow
    ; Single character: store length 1 followed by the character.
    lda     #1
    ldy     #0
    sta     (int_ptr2), y
    iny
    lda     int_ptr
    sta     (int_ptr2), y
    jmp     MAINLOOP
@sas_string:
    ldy     #0
    lda     (int_ptr), y            ; source length
    cmp     call_count
    bcc     @sas_copy
    beq     @sas_copy
@sas_overflow:
    lda     #ERR_STRGOVF
    jmp     exec_error
@sas_copy:
    tay                             ; copy length byte and characters
@sas_copy_loop:
    lda     (int_ptr), y
    sta     (int_ptr2), y
    dey
    cpy     #$FF                    ; wrapped from 0 after the last byte
    bne     @sas_copy_loop
    jmp     MAINLOOP

;===============================================================================
; divmod16 - unsigned 16-bit divide
;   in:  int_tmp/int_tmp+1 = dividend, int_ptr/int_ptr+1 = divisor
;   out: call_tmp/call_tmp+1 = quotient, int_tmp/int_tmp+1 = remainder
; Used by IXP (UB1 is an unsigned byte) and by nothing else yet.
;===============================================================================
divmod16:
    lda     int_ptr
    ora     int_ptr+1
    bne     @dm_ok
    lda     #ERR_DIV0
    jsr     set_exec_error
    lda     #0
    sta     int_tmp
    sta     int_tmp+1
    sta     call_tmp
    sta     call_tmp+1
    rts
@dm_ok:
    lda     #0
    sta     int_tmp2
    sta     int_tmp2+1
    sta     call_tmp
    sta     call_tmp+1
    lda     #16
    sta     call_proc
@dm_loop:
    asl     call_tmp               ; quotient <<= 1
    rol     call_tmp+1
    asl     int_tmp2               ; remainder <<= 1
    rol     int_tmp2+1
    asl     int_tmp                ; shift next dividend bit into carry
    rol     int_tmp+1
    bcc     @dm_no_bit
    inc     int_tmp2
    bne     @dm_no_bit
    inc     int_tmp2+1
@dm_no_bit:
    lda     int_tmp2+1
    cmp     int_ptr+1
    bcc     @dm_next
    bne     @dm_sub
    lda     int_tmp2
    cmp     int_ptr
    bcc     @dm_next
@dm_sub:
    sec
    lda     int_tmp2
    sbc     int_ptr
    sta     int_tmp2
    lda     int_tmp2+1
    sbc     int_ptr+1
    sta     int_tmp2+1
    inc     call_tmp
    bne     @dm_next
    inc     call_tmp+1
@dm_next:
    dec     call_proc
    bne     @dm_loop
    lda     int_tmp2               ; return the remainder in int_tmp
    sta     int_tmp
    lda     int_tmp2+1
    sta     int_tmp+1
    rts

;===============================================================================
; IXP - Index Packed Array
; Operands: UB1 = elements per word, UB2 = field width in bits.
; Stack (on entry): index word, base word pointer.
; Stack (on exit):  byte pointer, field width, right bit number.
;===============================================================================
P_IXP:
    ldy     #1
    lda     (IPC), y                ; UB2: field width
    sta     call_count
    dey
    lda     (IPC), y                ; UB1: elements per word
    sta     call_tmp
    inc     IPC                     ; skip both UB operands
    bne     :+
    inc     IPC+1
:
    inc     IPC
    bne     :+
    inc     IPC+1
:
    pla                             ; index low
    sta     int_tmp
    pla                             ; index high
    sta     int_tmp+1
    lda     call_tmp
    sta     int_ptr
    lda     #0
    sta     int_ptr+1
    jsr     divmod16                ; Q=word offset, R=field number
    asl     call_tmp               ; word offset -> byte offset
    rol     call_tmp+1
    pla                             ; base pointer low
    sta     int_ptr2
    pla                             ; base pointer high
    sta     int_ptr2+1
    clc
    lda     int_ptr2
    adc     call_tmp
    sta     call_dest
    lda     int_ptr2+1
    adc     call_tmp+1
    sta     call_dest+1

    ; Push the three-word packed field pointer: pointer, width, right bit #.
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    lda     #0
    pha
    lda     call_count
    pha
    lda     call_count
    sta     int_ptr
    lda     #0
    sta     int_ptr+1
    jsr     mul16_regs              ; right bit number = R * width
    lda     int_tmp2+1
    pha
    lda     int_tmp2
    pha
    jmp     MAINLOOP

;===============================================================================
; packed field masks, indexed by 2*width (matching the Apple II LDF19 table)
;===============================================================================
packed_mask_lo:
    .byte $00, $01, $03, $07, $0F, $1F, $3F, $7F
    .byte $FF, $FF, $FF, $FF, $FF, $FF, $FF, $FF, $FF
packed_mask_hi:
    .byte $00, $00, $00, $00, $00, $00, $00, $00
    .byte $00, $01, $03, $07, $0F, $1F, $3F, $7F, $FF

;===============================================================================
; get_field_mask - A = field width, returns low/high mask in int_ptr2
;===============================================================================
get_field_mask:
    cmp     #16
    bcc     @fm_ok
    lda     #16
@fm_ok:
    asl     a
    tay
    lda     packed_mask_lo, y
    sta     int_ptr2
    lda     packed_mask_hi, y
    sta     int_ptr2+1
    rts

;===============================================================================
; LDP - Load Packed Field
; Stack: right bit number (word), field width (word), byte pointer (word).
;===============================================================================
P_LDP:
    pla                             ; right bit number low
    sta     call_tmp
    pla                             ; right bit number high (ignored)
    pla                             ; field width low
    sta     call_count
    pla                             ; field width high (ignored)
    pla                             ; pointer low
    sta     int_ptr
    pla                             ; pointer high
    sta     int_ptr+1
    ldy     #1
    lda     (int_ptr), y
    sta     int_tmp+1
    dey
    lda     (int_ptr), y
    sta     int_tmp

    lda     call_tmp
    sec
    sbc     #8
    bmi     @ldp_small
    tax
    ; Crossing a byte boundary: swap the two bytes before shifting.
    lda     int_tmp+1
    sta     call_dest
    lda     int_tmp
    sta     int_tmp+1
    lda     call_dest
    sta     int_tmp
    cpx     #0
    beq     @ldp_mask
@ldp_shift:
    lsr     int_tmp+1               ; 16-bit logical shift right
    ror     int_tmp
    dex
    bne     @ldp_shift
    jmp     @ldp_mask
@ldp_small:
    adc     #8                      ; carry is clear after the negative SBC
    tax
    beq     @ldp_mask
    jmp     @ldp_shift
@ldp_mask:
    lda     call_count
    jsr     get_field_mask
    lda     int_tmp
    and     int_ptr2
    sta     int_tmp
    lda     int_tmp+1
    and     int_ptr2+1
    sta     int_tmp+1
    lda     int_tmp+1
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

;===============================================================================
; STP - Store Into Packed Field
; Stack: data word, right bit number, field width, byte pointer.
;===============================================================================
P_STP:
    pla                             ; data low
    sta     call_dest
    pla                             ; data high
    sta     call_dest+1
    pla                             ; right bit number low
    sta     call_tmp
    pla                             ; right bit number high (ignored)
    pla                             ; field width low
    sta     call_count
    pla                             ; field width high (ignored)
    pla                             ; pointer low
    sta     int_ptr
    pla                             ; pointer high
    sta     int_ptr+1

    lda     call_count
    jsr     get_field_mask
    lda     call_dest
    and     int_ptr2
    sta     call_dest
    lda     call_dest+1
    and     int_ptr2+1
    sta     call_dest+1

    lda     call_tmp
    sec
    sbc     #8
    bmi     @stp_small
    tax
    ; Crossing a byte boundary: swap data and mask bytes before shifting.
    lda     call_dest+1
    sta     int_tmp
    lda     call_dest
    sta     call_dest+1
    lda     int_tmp
    sta     call_dest
    lda     int_ptr2+1
    sta     int_tmp
    lda     int_ptr2
    sta     int_ptr2+1
    lda     int_tmp
    sta     int_ptr2
    cpx     #0
    beq     @stp_merge
@stp_shift:
    asl     call_dest
    rol     call_dest+1
    asl     int_ptr2
    rol     int_ptr2+1
    dex
    bne     @stp_shift
    jmp     @stp_merge
@stp_small:
    adc     #8
    tax
    beq     @stp_merge
    jmp     @stp_shift
@stp_merge:
    ldy     #1
    lda     (int_ptr), y
    sta     int_tmp+1
    dey
    lda     (int_ptr), y
    sta     int_tmp
    lda     int_ptr2
    eor     #$FF
    and     int_tmp
    ora     call_dest
    sta     int_tmp
    lda     int_ptr2+1
    eor     #$FF
    and     int_tmp+1
    ora     call_dest+1
    sta     int_tmp+1
    ldy     #0
    lda     int_tmp
    sta     (int_ptr), y
    iny
    lda     int_tmp+1
    sta     (int_ptr), y
    jmp     MAINLOOP

;===============================================================================
; EFJ / NFJ - Equal / Not-Equal False Jump (structured byte array compare)
; Stack: ptr1, ptr2. Operand: byte count (BIG). Jump if equal / not-equal.
;===============================================================================
P_EFJ:
    jsr     get_big
    jsr     cmp_bytes       ; sets Z on equal
    bne     @efj_no
    jmp     do_UJP
@efj_no:
    inc     IPC
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP

P_NFJ:
    jsr     get_big
    jsr     cmp_bytes
    beq     @nfj_no
    jmp     do_UJP
@nfj_no:
    inc     IPC
    bne     :+
    inc     IPC+1
:   jmp     MAINLOOP

;===============================================================================
; XJP - Case Jump
; Operand layout (after XJP opcode; IPC points here):
;   (align IPC to word boundary)
;   word W1 (min)
;   word W2 (max)
;   word W3 (else offset / self-relative table base for else?)
;   W2-W1+1 words: self-relative case table entries
; Index is on stack (word). Apple II reference behavior.
;===============================================================================
P_XJP:
    ; pop index into int_tmp2
    pla
    sta     int_tmp2
    pla
    sta     int_tmp2+1
    ; word-align IPC
    lda     IPC
    and     #$01
    beq     :+
    inc     IPC
    bne     :+
    inc     IPC+1
:
    ; read W1
    ldy     #0
    lda     (IPC), y
    sta     call_tmp
    iny
    lda     (IPC), y
    sta     call_tmp+1
    ; check index < W1?
    lda     int_tmp2+1
    cmp     call_tmp+1
    bcc     @xjp_else
    bne     @xjp_chk2
    lda     int_tmp2
    cmp     call_tmp
    bcc     @xjp_else
@xjp_chk2:
    ; read W2
    ldy     #2
    lda     (IPC), y
    sta     call_dest
    iny
    lda     (IPC), y
    sta     call_dest+1
    ; check index > W2?
    lda     call_dest+1
    cmp     int_tmp2+1
    bcc     @xjp_else
    bne     @xjp_in
    lda     call_dest
    cmp     int_tmp2
    bcc     @xjp_else
@xjp_in:
    ; offset = (index - W1) * 2
    sec
    lda     int_tmp2
    sbc     call_tmp
    sta     int_ptr
    lda     int_tmp2+1
    sbc     call_tmp+1
    sta     int_ptr+1
    asl     int_ptr
    rol     int_ptr+1
    ; table base = IPC + 6 (after W1,W2,W3)
    clc
    lda     IPC
    adc     #6
    sta     call_attr
    lda     IPC+1
    adc     #0
    sta     call_attr+1
    ; entry addr = table base + offset
    clc
    lda     call_attr
    adc     int_ptr
    sta     int_ptr
    lda     call_attr+1
    adc     int_ptr+1
    sta     int_ptr+1
    ; read self-relative entry
    ldy     #0
    lda     (int_ptr), y
    sta     call_tmp
    iny
    lda     (int_ptr), y
    sta     call_tmp+1
    ; IPC = entry_addr - entry_value
    sec
    lda     int_ptr
    sbc     call_tmp
    sta     IPC
    lda     int_ptr+1
    sbc     call_tmp+1
    sta     IPC+1
    jmp     MAINLOOP
@xjp_else:
    ; read W3 (self-relative else target) at IPC+4
    clc
    lda     IPC
    adc     #4
    sta     int_ptr
    lda     IPC+1
    adc     #0
    sta     int_ptr+1
    ldy     #0
    lda     (int_ptr), y
    sta     call_tmp
    iny
    lda     (int_ptr), y
    sta     call_tmp+1
    sec
    lda     int_ptr
    sbc     call_tmp
    sta     IPC
    lda     int_ptr+1
    sbc     call_tmp+1
    sta     IPC+1
    jmp     MAINLOOP

;===============================================================================
; ADJ - Adjust Set
; Operand: UB = desired set size in words (BIG-encoded in Apple? ref says UB).
; Stack: [set words ...] [size word]  (size = current word count)
; Result: set adjusted to UB words, size word removed.
;===============================================================================
P_ADJ:
    jsr     get_big                 ; desired size in words -> Y (low)
    sty     call_count              ; desired words
    ; pop current size
    pla
    sta     call_count+1            ; current words low
    pla                             ; current words high (ignore)
    lda     call_count+1
    cmp     call_count
    beq     @adj_done
    bcc     @adj_grow
    ; shrink: drop (current - desired) words from top (highest addresses)
@adj_shrink:
    sec
    lda     call_count+1
    sbc     call_count
    tax
@adj_shrink_loop:
    beq     @adj_done
    pla
    pla
    dex
    bne     @adj_shrink_loop
    jmp     @adj_done
@adj_grow:
    ; grow: push (desired - current) zero words on top
    sec
    lda     call_count
    sbc     call_count+1
    tax
@adj_grow_loop:
    beq     @adj_done
    lda     #0
    pha
    pha
    dex
    bne     @adj_grow_loop
@adj_done:
    jmp     MAINLOOP

;===============================================================================
; cmp_bytes - compare Y:X (BIG) bytes at [TOS ptr2] vs [TOS-1 ptr1].
; Pops both pointers. Sets Z flag on equality.
;===============================================================================
cmp_bytes:
    sty     call_count
    stx     call_count+1
    ; pop ptr2
    pla
    sta     int_ptr2
    pla
    sta     int_ptr2+1
    ; pop ptr1
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    ldy     #0
@cmpb_loop:
    lda     call_count
    ora     call_count+1
    beq     @cmpb_eq
    lda     (int_ptr), y
    cmp     (int_ptr2), y
    bne     @cmpb_ne
    iny
    bne     @cmpb_dec
    inc     int_ptr+1
    inc     int_ptr2+1
@cmpb_dec:
    lda     call_count
    bne     :+
    dec     call_count+1
:   dec     call_count
    jmp     @cmpb_loop
@cmpb_eq:
    lda     #0                  ; Z set
    rts
@cmpb_ne:
    lda     #1                  ; Z clear
    rts

P_LAND:
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    and     int_tmp
    tay
    pla
    and     int_tmp+1
    pha
    tya
    pha
    jmp     MAINLOOP

P_LOR:
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    ora     int_tmp
    tay
    pla
    ora     int_tmp+1
    pha
    tya
    pha
    jmp     MAINLOOP

P_LNOT:
    pla
    sta     int_tmp
    pla
    ora     int_tmp
    beq     @lnot_true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@lnot_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_LSA:
    lda     #1
    sta     str_mode
    jsr     load_str_const
    jmp     MAINLOOP

;-------------------------------------------------------------------------------
; find_str_const - locate an inline string/array already copied for this
; procedure.  On return str_found is either the 4-byte program-stack header
; or 0.  The header layout is: code pointer (2), link pointer (2).
;-------------------------------------------------------------------------------
find_str_const:
    lda     STRP
    sta     str_found
    lda     STRP+1
    sta     str_found+1
@find_loop:
    lda     str_found+1
    bne     @find_check
    lda     str_found
    bne     @find_check
    rts                             ; end of list, str_found = 0
@find_check:
    ldy     #0
    lda     (str_found),y
    cmp     IPC
    bne     @find_next
    iny
    lda     (str_found),y
    cmp     IPC+1
    bne     @find_next
    rts                             ; found: str_found points to the header
@find_next:
    ldy     #2
    lda     (str_found),y
    sta     str_link
    iny
    lda     (str_found),y
    sta     str_link+1
    lda     str_link
    sta     str_found
    lda     str_link+1
    sta     str_found+1
    jmp     @find_loop

;-------------------------------------------------------------------------------
; load_str_const - implement LPA (packed array) and LSA (constant string).
; IPC points at the inline length byte on entry.  A copy is pushed onto the
; program stack on first use and str_found is chained via STRP; on later use
; only the saved evaluation-stack pointer is pushed.
;-------------------------------------------------------------------------------
load_str_const:
    pla                             ; preserve the JSR return around eval pushes
    sta     call_dest
    pla
    sta     call_dest+1
    jsr     find_str_const
    lda     IPC                     ; our dispatch leaves IPC on the length byte
    sta     str_code
    lda     IPC+1
    sta     str_code+1
    ldy     #0
    lda     (IPC),y
    sta     str_len
    inc     IPC                     ; point at the first data byte
    bne     :+
    inc     IPC+1
:
    lda     str_mode
    beq     @len_ready
    inc     str_len                 ; strings copy the length byte as well
@len_ready:
    lda     str_found
    ora     str_found+1
    bne     @str_found

    sec
    lda     KP
    sbc     str_len
    sta     KP
    lda     KP+1
    sbc     #0
    sta     KP+1
    lda     KP
    and     #$FE                    ; keep the packed data word-aligned
    sta     KP

    lda     KP+1                    ; evaluation stack gets &data
    pha
    lda     KP
    pha

    ldy     str_len
    dey
    bmi     @str_copied
@str_copy_loop:
    lda     (IPC),y
    sta     (KP),y
    dey
    bpl     @str_copy_loop
@str_copied:
    sec
    lda     KP
    sbc     #4
    sta     KP
    lda     KP+1
    sbc     #0
    sta     KP+1

    ldy     #0
    lda     str_code                 ; code address of the inline constant
    sta     (KP),y
    iny
    lda     str_code+1
    sta     (KP),y
    iny
    lda     STRP                     ; previous constant header
    sta     (KP),y
    iny
    lda     STRP+1
    sta     (KP),y

    lda     KP
    sta     STRP
    lda     KP+1
    sta     STRP+1

    sec
    lda     KP
    sbc     NP
    lda     KP+1
    sbc     NP+1
    bcc     @str_overflow
    jmp     @str_advance_ipc

@str_found:
    clc
    lda     str_found
    adc     #4                      ; skip the header to the saved pointer
    sta     str_found
    lda     str_found+1
    adc     #0
    sta     str_found+1
    lda     str_found+1
    pha
    lda     str_found
    pha

@str_advance_ipc:
    clc
    lda     IPC
    adc     str_len
    sta     IPC
    lda     IPC+1
    adc     #0
    sta     IPC+1
    jmp     @str_return

@str_overflow:
    lda     #ERR_STRGOVF
    jsr     set_exec_error
@str_return:
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

P_LAE:
    ; Load address extended (segment number, offset)
    jsr     lde_ste_addr
    lda     int_ptr+1
    pha
    lda     int_ptr
    pha
    jmp     MAINLOOP

P_LDB:
    ; Load byte indirect
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    ldy     #0
    lda     (int_ptr), y
    pha
    tya
    pha
    jmp     MAINLOOP

P_STB:
    ; Store byte indirect (value on top, address below)
    pla
    sta     int_tmp         ; value low
    pla                     ; value high (ignored)
    pla
    sta     int_ptr         ; addr low
    pla
    sta     int_ptr+1       ; addr high
    ldy     #0
    lda     int_tmp
    sta     (int_ptr), y
    jmp     MAINLOOP

P_LDC:
    ; Load constant block: BIG byte count, then bytes follow
    jsr     get_big         ; count in Y:X (byte offset units)
    sty     int_tmp         ; byte count low
    stx     int_tmp+1       ; byte count high
    ldy     #0
@ldc_loop:
    lda     int_tmp
    ora     int_tmp+1
    beq     @ldc_done
    lda     (IPC), y
    pha                     ; push bytes (caller interprets as words)
    iny
    bne     @ldc_dec
    inc     IPC+1
@ldc_dec:
    lda     int_tmp
    bne     :+
    dec     int_tmp+1
:   dec     int_tmp
    jmp     @ldc_loop
@ldc_done:
    tya
    clc
    adc     IPC
    sta     IPC
    bcc     :+
    inc     IPC+1
:   jmp     MAINLOOP

P_EQU:
    jsr     cmp16
    beq     @eq_true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@eq_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_NEQ:
    jsr     cmp16
    bne     @neq_true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@neq_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_GEQ:
    jsr     cmp16_signed
    bpl     @ge_true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@ge_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_GRT:
    jsr     cmp16_signed
    beq     @gt_false
    bpl     @gt_true
@gt_false:
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@gt_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_LEQ:
    jsr     cmp16_signed
    bmi     @le_true
    beq     @le_true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@le_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_LES:
    jsr     cmp16_signed
    bmi     @lt_true
    lda     #0
    pha
    pha
    jmp     MAINLOOP
@lt_true:
    lda     #1
    pha
    lda     #0
    pha
    jmp     MAINLOOP

P_LLA:
    jsr     get_big
    clc
    tya
    adc     MP
    sta     int_tmp
    txa
    adc     MP+1
    sta     int_tmp+1
    clc
    lda     int_tmp
    adc     #10
    sta     int_tmp
    lda     int_tmp+1
    adc     #0
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

P_INC:
    jsr     get_big
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    clc
    tya
    adc     int_tmp
    sta     int_tmp
    txa
    adc     int_tmp+1
    pha
    lda     int_tmp
    pha
    jmp     MAINLOOP

P_IND:
    jsr     get_big
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    clc
    tya
    adc     int_ptr
    sta     int_ptr
    txa
    adc     int_ptr+1
    sta     int_ptr+1
    ldy     #1
    lda     (int_ptr), y
    pha
    dey
    lda     (int_ptr), y
    pha
    jmp     MAINLOOP

P_IXA:
    jsr     get_big         ; element size (bytes)
    sty     int_tmp         ; multiplier low
    stx     int_tmp+1       ; multiplier high
    ; index on top
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    ; compute index * size (16-bit)
    lda     #0
    sta     int_tmp2
    sta     int_tmp2+1
    ldx     #16
@ixa_mul:
    lsr     int_tmp+1
    ror     int_tmp
    bcc     @ixa_next
    clc
    lda     int_tmp2
    adc     int_ptr
    sta     int_tmp2
    lda     int_tmp2+1
    adc     int_ptr+1
    sta     int_tmp2+1
@ixa_next:
    asl     int_ptr
    rol     int_ptr+1
    dex
    bne     @ixa_mul
    ; base below
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    clc
    lda     int_ptr
    adc     int_tmp2
    sta     int_ptr
    lda     int_ptr+1
    adc     int_tmp2+1
    pha
    lda     int_ptr
    pha
    jmp     MAINLOOP

; P_SIND0-7 handled specially in MAINLOOP dispatch

;===============================================================================
; cmp16 - 16-bit unsigned comparison
;
; These helpers are called with JSR but pop their p-machine operands with
; PLA, so save/restore the return address around the operand pops.
;===============================================================================
cmp16:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    pla
    sta     int_tmp                 ; B low
    pla
    sta     int_tmp+1               ; B high
    pla
    sta     int_ptr                 ; A low
    pla
    sta     int_ptr+1               ; A high
    lda     int_ptr+1
    cmp     int_tmp+1
    bne     @cmp_done
    lda     int_ptr
    cmp     int_tmp
@cmp_done:
    php                             ; preserve the comparison flags
    pla
    sta     call_tmp
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    lda     call_tmp
    pha
    plp
    rts

;===============================================================================
; cmp16_signed - 16-bit signed comparison.  Leaves Z set on equality and N set
; when A < tos-1 is less than B (the top word), matching the integer compares.
;===============================================================================
cmp16_signed:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    pla
    sta     int_tmp                 ; B low
    pla
    sta     int_tmp+1               ; B high
    pla
    sta     int_ptr                 ; A low
    pla
    sta     int_ptr+1               ; A high
    lda     int_ptr+1
    eor     int_tmp+1
    bmi     @cmp_sign_diff
    lda     int_ptr+1
    cmp     int_tmp+1
    bne     @cmp_done_sign
    lda     int_ptr
    cmp     int_tmp
    jmp     @cmp_done_sign
@cmp_sign_diff:
    lda     int_ptr+1
    bmi     @cmp_a_negative         ; A negative, B positive -> A < B
    lda     #$01                    ; A positive, B negative -> A > B
    jmp     @cmp_done_sign
@cmp_a_negative:
    lda     #$80                    ; N=1, Z=0
@cmp_done_sign:
    php
    pla
    sta     call_tmp
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    lda     call_tmp
    pha
    plp
    rts

;===============================================================================
; mul16 - 16x16 multiply
;===============================================================================
mul16:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    jsr     mul16_regs
    lda     int_tmp2+1
    pha
    lda     int_tmp2
    pha
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

; mul16_regs - same 16x16 multiply with register inputs/outputs:
;   in:  int_tmp/int_tmp+1, int_ptr/int_ptr+1
;   out: int_tmp2/int_tmp2+1
mul16_regs:
    lda     #0
    sta     int_tmp2
    sta     int_tmp2+1
    ldx     #16
@mul_loop:
    asl     int_tmp2
    rol     int_tmp2+1
    asl     int_tmp
    rol     int_tmp+1
    bcc     @mul_next
    clc
    lda     int_tmp2
    adc     int_ptr
    sta     int_tmp2
    lda     int_tmp2+1
    adc     int_ptr+1
    sta     int_tmp2+1
@mul_next:
    dex
    bne     @mul_loop
    rts

;===============================================================================
; div16 - 16x16 divide.  Leaves quotient, then remainder, on the p-stack
; (low byte of each word on top).
;===============================================================================
div16:
    pla
    sta     call_dest
    pla
    sta     call_dest+1
    pla
    sta     int_tmp
    pla
    sta     int_tmp+1
    pla
    sta     int_ptr
    pla
    sta     int_ptr+1
    lda     int_tmp
    ora     int_tmp+1
    bne     @div_nonzero
    lda     #0
    sta     int_ptr
    sta     int_ptr+1
    sta     int_tmp2
    sta     int_tmp2+1
    jmp     @div_push
@div_nonzero:
    lda     #0
    sta     int_tmp2
    sta     int_tmp2+1
    ldx     #16
@div_loop:
    asl     int_ptr
    rol     int_ptr+1
    rol     int_tmp2
    rol     int_tmp2+1
    lda     int_tmp2
    sec
    sbc     int_tmp
    tay
    lda     int_tmp2+1
    sbc     int_tmp+1
    bcc     @div_next
    sty     int_tmp2
    sta     int_tmp2+1
    inc     int_ptr
@div_next:
    dex
    bne     @div_loop
@div_push:
    lda     int_ptr+1
    pha
    lda     int_ptr
    pha
    lda     int_tmp2+1
    pha
    lda     int_tmp2
    pha
    lda     call_dest+1
    pha
    lda     call_dest
    pha
    rts

;===============================================================================
; get_big - Fetch BIG parameter
;===============================================================================
get_big:
    ldy     #0
    lda     (IPC), y
    bpl     @small
    tax
    inc     IPC
    bne     :+
    inc     IPC+1
:   ldy     #0
    lda     (IPC), y
    asl     a
    tay
    txa
    rol     a
    tax
    inc     IPC
    bne     :+
    inc     IPC+1
:   rts
@small:
    asl     a
    tay
    ldx     #0
    inc     IPC
    bne     :+
    inc     IPC+1
:   rts

;===============================================================================
; CSP handler implementations
;===============================================================================

; CSP 0: IOC - I/O Control
csp_ioc:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 1: NEW - Allocate (push NIL)
csp_new:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 4: EXIT - Exit procedure (warm restart)
csp_exit:
    ldx     #$FF
    txs
    jmp     COLD_START

; CSP 5: UREAD - Unit Read
; Stack layout: [csp_ret, unit_lo, unit_hi, buf_lo, buf_hi,
;                 block_lo, block_hi, count_lo, count_hi, mode_lo, mode_hi]
csp_uread:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    pla
    sta     int_ptr2    ; unit lo
    pla                 ; unit hi
    pla
    sta     dsk_buf     ; buf lo
    pla
    sta     dsk_buf+1   ; buf hi
    pla
    sta     int_ptr     ; block lo
    pla
    sta     int_ptr+1   ; block hi
    pla
    sta     int_tmp2    ; count lo
    pla
    sta     int_tmp2+1  ; count hi
    pla                 ; mode lo
    pla                 ; mode hi
    lda     #0
    sta     IORSLT
    lda     int_ptr2
    cmp     #UNIT_CONSOLE
    beq     @con
    cmp     #UNIT_SYSTERM
    beq     @con
    cmp     #UNIT_DISK1
    beq     @dsk
    jmp     @done_ok
@con:
    ldy     #0
@con_loop:
    cpy     int_tmp2
    bcs     @done_ok
    jsr     con_read
    sta     (dsk_buf), y
    iny
    bne     @con_loop
    jmp     @done_ok
@dsk:
    ; Convert 512-byte block number to starting 256-byte sector
    asl     int_ptr
    rol     int_ptr+1
@dsk_loop:
    lda     int_tmp2
    ora     int_tmp2+1
    beq     @done_ok
    ; linear sector (int_ptr) -> track/sector
    lda     int_ptr
    sta     int_tmp
    lda     int_ptr+1
    sta     int_tmp+1
    ldx     #0
@dsk_div:
    lda     int_tmp+1
    bne     @dsk_sub
    lda     int_tmp
    cmp     #17
    bcc     @dsk_got
@dsk_sub:
    sec
    lda     int_tmp
    sbc     #17
    sta     int_tmp
    lda     int_tmp+1
    sbc     #0
    sta     int_tmp+1
    inx
    bne     @dsk_div
@dsk_got:
    ldy     int_tmp
    iny                 ; 1-based sector on track
    txa                 ; track
    tax
    jsr     fdc_read_sector
    bcs     @dsk_err
    ; advance buffer by 256
    inc     dsk_buf+1
    ; next linear sector
    inc     int_ptr
    bne     :+
    inc     int_ptr+1
:
    ; decrement count by 256
    sec
    lda     int_tmp2
    sbc     #0           ; low byte of 256
    sta     int_tmp2
    lda     int_tmp2+1
    sbc     #1
    sta     int_tmp2+1
    bcs     @dsk_loop
    ; underflow => done
@done_ok:
    lda     #0
    sta     IORSLT
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts
@dsk_err:
    lda     #1
    sta     IORSLT
    pha
    lda     #0
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 6: UWRITE - Unit Write
csp_uwrite:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    pla
    sta     int_ptr2    ; unit lo
    pla                 ; unit hi
    pla
    sta     dsk_buf     ; buf lo
    pla
    sta     dsk_buf+1   ; buf hi
    pla
    sta     int_ptr     ; block lo
    pla
    sta     int_ptr+1   ; block hi
    pla
    sta     int_tmp2    ; count lo
    pla
    sta     int_tmp2+1  ; count hi
    pla                 ; mode lo
    pla                 ; mode hi
    lda     #0
    sta     IORSLT
    lda     int_ptr2
    cmp     #UNIT_CONSOLE
    beq     @con
    cmp     #UNIT_SYSTERM
    beq     @con
    cmp     #UNIT_DISK1
    beq     @dsk
    jmp     @done_ok
@con:
    ldy     #0
@con_loop:
    cpy     int_tmp2
    bcs     @done_ok
    lda     (dsk_buf), y
    jsr     con_write
    iny
    bne     @con_loop
    jmp     @done_ok
@dsk:
    ; Convert 512-byte block number to starting 256-byte sector
    asl     int_ptr
    rol     int_ptr+1
@dsk_loop:
    lda     int_tmp2
    ora     int_tmp2+1
    beq     @done_ok
    lda     int_ptr
    sta     int_tmp
    lda     int_ptr+1
    sta     int_tmp+1
    ldx     #0
@dsk_div:
    lda     int_tmp+1
    bne     @dsk_sub
    lda     int_tmp
    cmp     #17
    bcc     @dsk_got
@dsk_sub:
    sec
    lda     int_tmp
    sbc     #17
    sta     int_tmp
    lda     int_tmp+1
    sbc     #0
    sta     int_tmp+1
    inx
    bne     @dsk_div
@dsk_got:
    ldy     int_tmp
    iny
    txa
    tax
    jsr     fdc_write_sector
    bcs     @dsk_err
    inc     dsk_buf+1
    inc     int_ptr
    bne     :+
    inc     int_ptr+1
:
    sec
    lda     int_tmp2
    sbc     #0
    sta     int_tmp2
    lda     int_tmp2+1
    sbc     #1
    sta     int_tmp2+1
    bcs     @dsk_loop
@done_ok:
    lda     #0
    sta     IORSLT
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts
@dsk_err:
    lda     #1
    sta     IORSLT
    pha
    lda     #0
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 2: MVL - Move Left (best-effort)
; Pops: ret, src, dst, count
csp_mvl:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    pla
    sta     int_ptr         ; src lo
    pla
    sta     int_ptr+1       ; src hi
    pla
    sta     int_ptr2        ; dst lo
    pla
    sta     int_ptr2+1      ; dst hi
    pla
    sta     int_tmp         ; count lo
    pla
    sta     int_tmp+1       ; count hi
    ldy     #0
@mvl_loop:
    lda     int_tmp
    ora     int_tmp+1
    beq     @mvl_done
    lda     (int_ptr), y
    sta     (int_ptr2), y
    inc     int_ptr
    bne     :+
    inc     int_ptr+1
:   inc     int_ptr2
    bne     :+
    inc     int_ptr2+1
:   lda     int_tmp
    bne     :+
    dec     int_tmp+1
:   dec     int_tmp
    jmp     @mvl_loop
@mvl_done:
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 3: MVR - Move Right (best-effort)
; Pops: ret, src, dst, count
csp_mvr:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    pla
    sta     int_ptr         ; src lo
    pla
    sta     int_ptr+1       ; src hi
    pla
    sta     int_ptr2        ; dst lo
    pla
    sta     int_ptr2+1      ; dst hi
    pla
    sta     int_tmp         ; count lo
    pla
    sta     int_tmp+1       ; count hi
    ; start at src+count-1, dst+count-1
    clc
    lda     int_ptr
    adc     int_tmp
    sta     int_ptr
    lda     int_ptr+1
    adc     int_tmp+1
    sta     int_ptr+1
    clc
    lda     int_ptr2
    adc     int_tmp
    sta     int_ptr2
    lda     int_ptr2+1
    adc     int_tmp+1
    sta     int_ptr2+1
@mvr_loop:
    lda     int_tmp
    ora     int_tmp+1
    beq     @mvr_done
    lda     int_ptr
    bne     :+
    dec     int_ptr+1
:   dec     int_ptr
    lda     int_ptr2
    bne     :+
    dec     int_ptr2+1
:   dec     int_ptr2
    ldy     #0
    lda     (int_ptr), y
    sta     (int_ptr2), y
    lda     int_tmp
    bne     :+
    dec     int_tmp+1
:   dec     int_tmp
    jmp     @mvr_loop
@mvr_done:
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 7: IDS - Insert/Delete Segment (no-op)
csp_ids:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    ; best-effort: ignore args if any left on stack by caller conventions
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 8: TRS - Tree Search (stub/no-op, push 0)
csp_trs:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 9: TIM - Time (push 0)
csp_tim:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 10: FLC - FillChar (best-effort)
; Pops: ret, dst, count, char
csp_flc:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    pla
    sta     int_ptr         ; dst lo
    pla
    sta     int_ptr+1       ; dst hi
    pla
    sta     int_tmp         ; count lo
    pla
    sta     int_tmp+1       ; count hi
    pla
    sta     int_tmp2        ; char
    pla                     ; char hi (ignored)
    ldy     #0
@flc_loop:
    lda     int_tmp
    ora     int_tmp+1
    beq     @flc_done
    lda     int_tmp2
    sta     (int_ptr), y
    inc     int_ptr
    bne     :+
    inc     int_ptr+1
:   lda     int_tmp
    bne     :+
    dec     int_tmp+1
:   dec     int_tmp
    jmp     @flc_loop
@flc_done:
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 12: USTAT - Unit Status (push 0 = ready)
csp_ustat:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 15: LDS - LoadSegment (stub, push -1)
csp_lds:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #$FF
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 17: TNC - Truncate (stub, push 0)
csp_tnc:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 18: RND - Round (stub, push 0)
csp_rnd:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 26: MRK - Mark heap (push NP)
csp_mrk:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     NP
    pha
    lda     NP+1
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 27: RLS - Release heap (pop param to NP)
csp_rls:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    pla
    sta     NP+1
    pla
    sta     NP
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 28: IOR - I/O Result
csp_ior:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     IORSLT
    pha
    lda     #0
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 29: UBUSY - Unit Busy (push 0 = not busy)
csp_ubusy:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 31: UWAIT - Unit Wait
csp_uwait:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 32: UCLR - Unit Clear
csp_uclr:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    lda     #0
    pha
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

; CSP 33: HLT - Halt
csp_hlt:
    jmp     csp_hlt

; CSP 34: MEMAV - Memory Available
csp_memav:
    pla
    sta     csp_ret
    pla
    sta     csp_ret+1
    sec
    lda     KP
    sbc     NP
    sta     int_tmp
    lda     KP+1
    sbc     NP+1
    pha
    lda     int_tmp
    pha
    lda     csp_ret+1
    pha
    lda     csp_ret
    pha
    rts

;===============================================================================
; Boot p-code program - echo loop (bring-up stub)
; Writes '!' to console, then reads/writes keys in a loop
;===============================================================================
boot_pcode:
    ; STO: (ptr, val) -> [] ; store '!' at $0070
    .byte   $70, $21, $9A
    ; UNITWRITE(1, $70, 0, 1, 0) - write the '!'
    .byte   $00, $01, $00, $70, $01
    .byte   $9E, $06
    ; Loop: UNITREAD(1, $70, 0, 1, 0) - read a key
@loop:
    .byte   $00, $01, $00, $70, $01
    .byte   $9E, $05
    ; UNITWRITE(1, $70, 0, 1, 0) - echo the key
    .byte   $00, $01, $00, $70, $01
    .byte   $9E, $06
    ; UJP back to @loop
    ; UJP offset is relative to the byte after the operand.
    ; @loop to the operand is 15 bytes, plus one = 16.
    .byte   $B9, $F0

;===============================================================================
; scan_kbd_full - Full keyboard matrix scan
; Scans 8 columns x 8 rows via VIA PB0-2 (col) + PSG reg 14 (row)
; Returns: A = ASCII code, C=1 if key found, C=0 if no key
;===============================================================================
scan_kbd_full:
    ; Select PSG register 14 (I/O port A) for row drive writes
    jsr     ay_sel_reg14

    ;--- Check LSHIFT (col 4, row 4) ---
    lda     VIA_ORB
    and     #$F8
    ora     #4
    sta     VIA_ORB
    lda     #$EF
    jsr     ay_write_data
    nop
    nop
    lda     VIA_ORB
    and     #$08
    beq     @chk_rshift
    lda     #1
    sta     kbd_shift

@chk_rshift:
    ;--- Check RSHIFT (col 7, row 4) ---
    lda     VIA_ORB
    and     #$F8
    ora     #7
    sta     VIA_ORB
    lda     #$EF
    jsr     ay_write_data
    nop
    nop
    lda     VIA_ORB
    and     #$08
    beq     @scan_start
    lda     kbd_shift
    ora     #2
    sta     kbd_shift

@scan_start:
    lda     #0
    sta     kbd_col

@col_loop:
    ; Set column via PB0-2
    ldx     kbd_col
    lda     VIA_ORB
    and     #$F8
    stx     con_tmp
    ora     con_tmp
    sta     VIA_ORB

    lda     #0
    sta     kbd_row

@row_loop:
    ; Compute row mask = ~(1 << row), active low
    lda     #$01
    ldx     kbd_row
    beq     @got_mask
:   asl     a
    dex
    bne     :-
@got_mask:
    eor     #$FF
    jsr     ay_write_data
    nop
    nop

    ; Read PB3 (key sense)
    lda     VIA_ORB
    and     #$08
    bne     @key_found

@next_row:
    inc     kbd_row
    lda     kbd_row
    cmp     #8
    bne     @row_loop

    inc     kbd_col
    lda     kbd_col
    cmp     #8
    bne     @col_loop

    ; No key found
    lda     #0
    clc
    rts

@key_found:
    ; Calculate table index = col * 8 + row
    lda     kbd_col
    asl     a
    asl     a
    asl     a
    clc
    adc     kbd_row
    tax

    lda     kbd_shift
    beq     @unshifted
    lda     keytable_shifted, x
    bne     @return
@unshifted:
    lda     keytable, x
    beq     @next_row       ; Modifier key (value $00), skip
@return:
    sec
    rts

;===============================================================================
; ay_sel_reg14 - Select PSG I/O port A (reg 14) for writes
;===============================================================================
ay_sel_reg14:
    lda     #AY_PORT_A
    sta     VIA_ORA
    lda     #AY_PCR_SET_REG
    sta     VIA_PCR
    lda     #AY_PCR_INACTIVE
    sta     VIA_PCR
    rts

;===============================================================================
; ay_write_data - Write byte to the previously-selected PSG register
; Input: A = byte to write
;===============================================================================
ay_write_data:
    sta     VIA_ORA
    lda     #AY_PCR_WRITE_DATA
    sta     VIA_PCR
    lda     #AY_PCR_INACTIVE
    sta     VIA_PCR
    rts

;===============================================================================
; Keyboard lookup tables
; Organized column-major: keytable[col*8 + row]
; From Oric QWERTY keyboard matrix (oricutron qwktab)
; $00 = modifier key (Ctrl, Shift, Alt, cursor) - skip during scan
;===============================================================================
keytable:
    .byte   '7', 'n', '5', 'v', $00, '1', 'x', '3'      ; Col 0
    .byte   'j', 't', 'r', 'f', $00, $1B, 'q', 'd'      ; Col 1 (ESC = $1B)
    .byte   'm', '6', 'b', '4', $00, 'z', '2', 'c'      ; Col 2
    .byte   'k', '9', ';', '-', '#', $00, $5C, $27      ; Col 3 (\,')
    .byte   ' ', ',', '.', $00, $00, $00, $00, $00       ; Col 4 (SPACE, cursors, shift)
    .byte   'u', 'i', 'o', 'p', $00, $08, ']', '['      ; Col 5 (BS=$08)
    .byte   'y', 'h', 'g', 'e', $00, 'a', 's', 'w'      ; Col 6
    .byte   '8', 'l', '0', '/', $00, $0D, '`', '='      ; Col 7 (CR=$0D)

keytable_shifted:
    .byte   '&', 'N', '%', 'V', $00, '!', 'X', '#'      ; Col 0
    .byte   'J', 'T', 'R', 'F', $00, $1B, 'Q', 'D'      ; Col 1
    .byte   'M', '^', 'B', '$', $00, 'Z', '"', 'C'      ; Col 2 (" = $22)
    .byte   'K', '(', ':', '_', '~', $00, '|', '@'      ; Col 3
    .byte   ' ', '<', '>', $00, $00, $00, $00, $00       ; Col 4
    .byte   'U', 'I', 'O', 'P', $00, $08, '}', '{'      ; Col 5
    .byte   'Y', 'H', 'G', 'E', $00, 'A', 'S', 'W'      ; Col 6
    .byte   '*', 'L', ')', '?', $00, $0D, '~', '+'      ; Col 7

;===============================================================================
; FDC Driver - Microdisc WD1793 routines (in CODE segment)
;===============================================================================
; Calling conventions:
;   fdc_read_sector:  X=track(0-39), Y=sector(1-17), dsk_buf=buffer
;   fdc_write_sector: X=track(0-39), Y=sector(1-17), dsk_buf=buffer
;   fdc_get_status:   returns A=0 ready, A=$FF not ready (C=1 if error)

; Wait for FDC not busy
_fdc_wait:
    lda     FDC_STAT
    and     #$01
    bne     _fdc_wait
    rts

; Wait for a byte: DRQ is bit 7 of $0318 and is active low
_fdc_drq:
    lda     FDC_DRQ
    bmi     _fdc_drq
    rts

; Seek to track in A (cached in cur_trk)
_fdc_seek:
    cmp     cur_trk
    beq     @done
    sta     FDC_DATA        ; target track goes in the data register
    sta     FDC_TRK
    sta     cur_trk
    lda     #FDC_CMD_SEEK
    sta     FDC_CMD
    jsr     _fdc_wait
@done:
    rts

; Read one 256-byte sector
fdc_read_sector:
    jsr     _fdc_wait
    txa
    jsr     _fdc_seek
    sty     FDC_SEC
    lda     #FDC_CMD_READSEC
    sta     FDC_CMD
    ldy     #0
@byte:
    jsr     _fdc_drq
    lda     FDC_DATA
    sta     (dsk_buf), y
    iny
    bne     @byte
    jsr     _fdc_wait
    lda     FDC_STAT
    and     #$1C            ; lost data / CRC error / record not found
    beq     @ok
    sec
    rts
@ok:
    clc
    rts

; Write one 256-byte sector
fdc_write_sector:
    jsr     _fdc_wait
    txa
    jsr     _fdc_seek
    sty     FDC_SEC
    lda     #FDC_CMD_WRITESEC
    sta     FDC_CMD
    ldy     #0
@byte:
    jsr     _fdc_drq
    lda     (dsk_buf), y
    sta     FDC_DATA
    iny
    bne     @byte
    jsr     _fdc_wait
    lda     FDC_STAT
    and     #$7C            ; + write protect / write error
    beq     @ok
    sec
    rts
@ok:
    clc
    rts

; Get FDC status
fdc_get_status:
    jsr     _fdc_wait
    lda     FDC_STAT
    and     #$80
    beq     :+
    lda     #$FF
    sec
    rts
:   lda     #0
    clc
    rts

;===============================================================================
; 6502 interrupt handlers (used when overlay ROM is disabled)
;===============================================================================
nmi_handler:
    rti

irq_handler:
    pha
    lda     VIA_IFR
    sta     VIA_IFR         ; clear VIA interrupt flags (write-1 clears)
    pla
    rti

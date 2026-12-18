# UCSD p-System Oric Port

## Overview

Port of Apple II UCSD Pascal 1.3 (p-System) to the Oric-1/Atmos (6502 @ 1MHz, 48K RAM).

Both machines use the 6502 CPU but differ significantly in hardware. The strategy is to keep the p-code interpreter core (6502) where possible and rewrite the Apple II-specific BIOS/I/O layer for Oric hardware (VIA 6522, ULA text/hires, WD1793 Microdisc FDC).

**Status: work in progress (boot/bring-up).** The build produces a bootable Microdisc **MFM_DISK** image, but the system is not yet booting to a usable UCSD p-System environment.

### Project constraints / conventions

- **No `system.rom`** in the boot path. The payload loaded by our boot flow is `out/SYSTEM.ORIC` (generated from this repo).
- Emit and use **`MFM_DISK`** images for Microdisc testing (Oricutron rejects other formats in this setup).
- Prefer `/usr/local/bin/oricutron` for emulator launches in this environment when running manually.

## Current status

Implemented / in progress:
- Sedoric-compatible Microdisc boot structures and MFM disk image generation (`makedisk.py`)
- SYSTEMDOS boot loader (`src/boot.asm`): a stub at `$0200` (ROM entry `$024A`) whose real body is relocated to `$9000` by the descriptor; it reads 48 sectors (12288 bytes) from track 1 into `$C000-$EFFF` and jumps to `COLD` (`$C152`)
- Main BIOS/interpreter image build pipeline (`src/bios.asm`, `src/oric.cfg`, `build_image.py` -> `out/SYSTEM.ORIC`, 12288 bytes)
- Partial WD1793 FDC, console, and BIOS bring-up in `src/bios.asm`
- UCSD p-System volume/directory on disk (`ORIC:`, blocks 2-5) with UCSD files installed from block 33: `SYSTEM.PASCAL`, `SYSTEM.COMPILER`, `SYSTEM.EDITOR`, `SYSTEM.FILER`, `SYSTEM.LIBRARY`, `SYSTEM.MISCINFO` (patched for 28-line console), `SYSTEM.CHARSET`, `SYSTEM.SYNTAX`
- p-code/CSP dispatch fixes: RTS return-address `handler_addr-1`/`csp_return-1` convention; `boot_pcode` bring-up stub uses `STO (ptr,val)`
- p-code/CSP data-move + control-flow implementation (in progress in `src/bios.asm`): frame helpers (`trvstat`, `get_seg_addr`, `call_setup`, `patch_local`, `patch_global`, `patch_base`, `patch_intermediate`), call/return (`P_CXP/P_CGP/P_CLP/P_CBP/P_CIP/P_RNP/P_RBP`), data moves (`P_LOD/P_STR/P_LDA/P_LDE/P_STE/P_LDM/P_STM/P_MOV`) implemented against the annotated p-machine reference (`/tmp/opencode/pmach13.txt`).
- Additional opcodes implemented (best-effort, reference-checked): `IXS` (now validation-only per reference), `EFJ`/`NFJ` (structured compare/jump with `cmp_bytes` helper), `XJP` (case jump), `ADJ` (set adjust/grow-shrink), `SAS` (string assign), `IXP`/`LDP`/`STP` (packed-array indexing and field load/store, with `divmod16`/`mul16_regs`/`get_field_mask` helpers), set ops `INT`/`DIF`/`UNI`/`INN`/`SGS`/`SRS`/`SQI`/`CHK` (with `SET_A`/`SET_B` scratch buffers and set stack helpers), real unary/conversion ops `ABR`/`NGR`/`FLT`/`FLO` (with `float_int` and packed-real scratch buffers), and real arithmetic `ADR`/`SBR`/`MPR`/`SQR`/`DVR`. `LSA`/`LPA` now share an Apple-derived string/packed-array constant loader with `FIND_S`-style chaining via `STRP`. `FJP` skips the operand when the condition is false. Still missing: real/string/set comparison type dispatch and several CSP routines.

### This session's verified/corrected p-machine behaviors (src/bios.asm)

- `patch_intermediate`: walk the static chain checking the **current** frame's `MSJTAB` (procedure number/lex level) **before** following `MSDYN` to the caller frame; on match load `MSSTAT` from `MSDYN`.
- Data-move addressing bias: `P_STL` / `P_SRO` now add the `+10` activation-record data-area bias to the data pointer before accessing/storing the word.
- `P_MOV` (DOMOV): copies `BIG` bytes with a single-byte-per-iteration loop (reference `DOMOV` copies the full byte count, not 2x words).
- `P_UJP`: jump semantics corrected/verified against reference: operand offset is relative to the byte **after** the operand; implementation keeps `IPC` pointing at the operand (post-MAINLOOP-increment) and targets `operand_addr + 1 + offset`. Negative offsets resolve through the jump table (`JTAB + signed offset`, stored word subtracted) per the `INJTAB` path.
- `boot_pcode` bring-up echo loop: `UJP` offset corrected to `-16` (`$F0`) since the offset is relative to the byte after the operand.
- `do_SLDC` (short load constant): now pushes high byte then low byte (`hi=0`, `lo=value`) like all other stack-push sites; previously it pushed low-then-high (byte-swapped), which silently broke `STO` in the boot stub.
- JSR-called helpers that consume p-machine stack operands (`cmp16`, `cmp16_signed`, `mul16`, `div16`, and the set helpers) save/restore the JSR return address around `PLA` operand pops via `call_dest`. `div16` leaves quotient then remainder (both high-byte first in memory), with `P_DVI`/`P_MODI` discarding the unneeded result.
- Set ops use scratch buffers `SET_A`/`SET_B` (max 32 words), pop size-before-data into `int_ptr`, and push result data words followed by length. `P_SQI` duplicates TOS high-byte-first and jumps to `P_MPI`; `P_CHK` uses signed comparisons in `value - lower` / `value - upper` order.
- Packed UCSD REALs occupy four stack bytes: sign/exponent-high, exponent-low + mantissa-high, mantissa-middle, mantissa-low. `float_int` reproduces the Apple `FLOATI` normalization (initial exponent 142, shift until the high byte is negative), and push helpers preserve their JSR return address via `call_dest` around the four pushed bytes.
- FP work areas follow Apple's six-byte layout `[sign, biased exponent, mantissa-high..low, guard]`. `POPFL`/`PUSHFL` pack/unpack the exponent low bit in the high mantissa byte. Addition/subtraction use `ADJUST`/`BUMPEX`/`ROUND`/`BUMPEX`; multiplication and division use `BUMPEX`/`ROUND`/`BUMPEX` (no left normalization). The work areas live in BSS; only indirect pointer variables remain in zero page so p-machine registers `$50-$63` are never clobbered.
- `LPA`/`LSA` constants are keyed by the code address of the inline length byte. First use copies the constant to the program stack (padding packed arrays to an even byte count, strings include the length byte), stores a code pointer plus previous `STRP` link, and returns a pointer to the copied data; later uses reuse the stored pointer.

Known issues / TODO:
- Boot handoff is now traced end-to-end on Oricutron: the ROM enters at `$024A`, the relocated loader reaches `COLD` (`$C152`), and no loader error marker is raised. A usable p-System prompt is still not reached because of the p-machine/CSP gaps below.
- Bring-up echo loop: `boot_pcode` (starts at `$DE75`) is executing; `STO`/`SLDC` now push/store correctly (`$0070` = `'!'`), echo loop `UJP` offset fixed (`$F0`), and the run was re-verified to reach the echo loop after the fixes.
- Remaining p-code stubs (`jmp MAINLOOP`) include most real/string/set comparison paths and several CSP routines; `LPA`, `LSA`, real arithmetic (`ADR/SBR/MPR/SQR/DVR`), and the simple integer/byte comparison paths are implemented but not all exercised by real UCSD segments.
- CSP catch-all/stubs remain (`csp_unimpl` for `SCN,13,14,ULS,SIN,COS,LOG,ATAN,LN,EXP,SQRT,POT`, and stubbed behaviors such as `TRS/LDS/TNC/RND`)
- p-machine/runtime and segment-loading integration incomplete for running UCSD system files; no UCSD `SYSTEM.ORIC` file on the UCSD volume
- Prereleases named `bringup-YYYYMMDD-<short-sha>` track bring-up artifacts for the corresponding `main` commit

## Project structure (current)

```text
AGENTS.md
README.md
Makefile
.gitignore
build_image.py               # convert linked output -> out/SYSTEM.ORIC (12288 bytes)
makedisk.py                  # build bootable out/SYSTEM.dsk (MFM_DISK, Sedoric + UCSD volume)
src/
  bios.asm                   # BIOS + interpreter/system code (single assembly unit)
  oric.cfg                   # ld65 config for main image (BIOS + CODE)
  boot.asm                   # SYSTEMDOS boot loader (stub at $0200, body at $9000)
  boot.cfg                   # ld65 config for boot loader
  include/
    oric_hardware.i          # Oric memory map, VIA/FDC/ULA constants
    pcode_constants.i        # p-code/CSP/unit constants
ucsd/                        # UCSD system files placed on disk image
out/                         # build artifacts (generated)
  boot.bin
  SYSTEM.bin
  SYSTEM.ORIC
  SYSTEM.dsk
  system.map
```

Notes:
- `AGENTS.md` previously described a larger split file layout (`src/bios/*.s`, `src/interpreter/*.s`, etc.); the current implementation is consolidated primarily in `src/bios.asm` and `src/boot.asm`.
- `out/` and local logs may be untracked in git.

## Build system

Toolchain: **cc65** (`ca65`, `ld65`) + **Python 3**.

```sh
make          # build out/SYSTEM.dsk
make image    # build out/SYSTEM.ORIC only
make emul     # oricutron -m atmos -k microdisc -d out/SYSTEM.dsk
make clean    # remove out/
```

Build flow:
1. Assemble `src/bios.asm` -> `out/bios.o`
2. Link with `src/oric.cfg` -> `out/SYSTEM.bin` (+ `out/system.map`)
3. `build_image.py` lays out BIOS/BIOSDATA and CODE into a 12288-byte image -> `out/SYSTEM.ORIC` (`$C000-$EFFF`)
4. Assemble/link boot loader (`src/boot.asm`, `src/boot.cfg`) -> `out/boot.bin`
5. `makedisk.py` creates `out/SYSTEM.dsk` (MFM_DISK, 1 side, 40 tracks, 17 sectors/track), writes Sedoric boot structures, system image, and UCSD volume/files

## Disk / boot (current implementation)

### Microdisc ROM expectations (Sedoric-style)

The Microdisc ROM does **not** chain-load raw sectors like an Apple II boot PROM. It expects a Sedoric-style disk structure and looks for `SYSTEMDOS` on track 0.

High-level ROM flow:
- Read track 0, sector 1 to `$C000`
- Perform init checks and search directory for `SYSTEMDOS`
- Load SYSTEMDOS descriptor/data as defined by ROM/Sedoric conventions
- Transfer control via ROM vectors / loaded payload

(See **Microdisc ROM Boot Flow** and **Sedoric File System Format** below for reverse-engineered details; these notes are critical reference material.)

### Current p-System boot strategy

- `makedisk.py` writes:
  - Track 0, sector 1: boot sector (Sedoric header fields required by ROM)
  - Track 0, sector 2: SYSTEMDOS descriptor
  - Track 0, sector 3: directory with `SYSTEMDOS` entry
  - Track 0, sectors 5-12: UCSD p-System volume/directory (blocks 2-5)
  - Track 1, sector 1+: `out/SYSTEM.ORIC` (48 sectors, 12288 bytes)
  - UCSD file data from block 33 onward
- SYSTEMDOS descriptor:
  - First block loads a 77-byte stub to `$0200`; entry vector is `$024A` (the fixed address used by the boot ROM)
  - `$0244` must contain the ROM IRQ trampoline `4C 22 EE` (`JMP $EE22`)
  - A second `0xFF` block copies the real loader body to `$9000`, away from ROM page-2 scratch (`$024E/$024F`, `$0272/$0273`, `$02C0+`)
  - The stub at `$024A` jumps to `$9000`
- `src/boot.asm` (body running at `$9000`):
  - Enables overlay RAM / Microdisc FDC access (`$0314`, shadow `$0480`)
  - Restores/seeks and reads 48 sectors from disk into `$C000-$EFFF` using WD1793 registers and DRQ polling
  - Uses a zero-page `(dstptr),y` pointer with the page in `pg` to fill each destination page
  - Jumps to `COLD_START` (`$C152`) after loading

No `system.rom` file is used.

## Architecture (target / in-progress)

### Layer 1: Bootloader (Microdisc, stage payload)
- Sedoric-compatible `SYSTEMDOS` payload loaded by Microdisc ROM
- Current implementation: stub at `$0200`/`$024A` hands off to the relocated loader at `$9000`, which loads the 12288-byte system image to `$C000-$EFFF` and jumps to `$C152`

### Layer 2: BIOS = SYSTEM.ORIC ($C000-$CFFF) - main port task
Replaces Apple II BIOS behavior for Oric hardware. Entry points/calling conventions must remain compatible with the p-machine/interpreter expectations.

Representative entry points (subject to refinement as bring-up progresses):

| Address | Name   | Function                     | Oric Implementation |
|---------|--------|------------------------------|---------------------|
| $C000   | DWRITE | Disk write sector            | WD1793 @ $0310      |
| $C003   | DREAD  | Disk read sector             | WD1793 @ $0310      |
| $C100   | CSPTBL | CSP routine jump table       | Same structure      |
| $C152   | COLD   | Cold start entry             | Init HW, boot p-machine |
| $C899   | CONCK  | Console check (key ready?)   | Keyboard scan       |
| $C9F8   | CINIT  | Console init                 | Set text mode       |
| $CA27   | PINIT  | Printer init                 | VIA printer setup   |
| $CA3F   | GRINIT | Graphics init                | Set hires mode      |
| $CA84   | DINIT  | Disk init                    | FDC + overlay RAM   |
| $CA9F   | CWRITE | Console write char           | ULA text output     |
| $CAD1   | PWRITE | Printer write char           | VIA parallel out    |
| $CB3B   | CREAD  | Console read char            | Keyboard + echo     |
| $CBCA   | CSTAT  | Console status               | Check key buffer    |
| $CC68   | DSTAT  | Disk status                  | FDC status check    |

### Layer 3: p-code interpreter (target $D000-$EFFF) - adaptation needed
Planned to be largely based on Apple II 6502 p-machine code, with Apple II-specific hardware/memory-banking behavior removed or adapted for Oric flat RAM and I/O.

### Layer 4: SYSTEM.PASCAL / p-code segments - portable
Compiler/editor/filer/library segments should run unchanged on a correct p-machine once the interpreter and BIOS are functional.

## Memory map (target / working assumptions)

```text
$0000-$00FF   Zero page (p-machine registers, BIOS/loader workspace)
$0100-$01FF   6502 stack (p-machine evaluation stack)
$0200-$02FF   ROM/SYSTEMDOS scratch + boot stub ($0244 IRQ trampoline, entry $024A)
$0300-$03FF   VIA 6522 I/O + Microdisc FDC registers
$0400-$04FF   Disk buffer / workspace
$0500-$96FF   User heap / p-machine stack / workspace (relocated loader body at $9000 during boot)
$9700-$97FF   SYSCOM (system communication area)
$9800-$9FFF   Character sets / HIRES-related video memory
$A000-$BFDF   HIRES bitmap
$BB80-$BF3F   TEXT screen (40x28)
$C000-$CFFF   BIOS (loaded system image)
$D000-$EFFF   Interpreter/system code region (target)
$F000-$FFFF   ROM/overlay-dependent region (Microdisc overlay control involved)
```

Actual runtime layout and segment placement may evolve during bring-up.

## Oric hardware notes (key)

### VIA 6522 ($0300-$030F)
- Keyboard, printer, PSG access, timers/IRQ
- Timer 1 commonly used for system tick (~10ms)

### ULA / display
- Text screen: `$BB80-$BF3F` (40x28)
- Attribute bytes encoded in text stream (colors/modes/styles); code must preserve/handle attributes correctly

### Keyboard matrix
- Columns selected via VIA/PSG port A, row sense via VIA PB3

### Microdisc WD1793 FDC
- WD1793 register mapping as used by Microdisc/Oricutron: `$0310` command/status, `$0311` track, `$0312` sector, `$0313` data, `$0314` control, `$0318` DRQ status (bit 7; byte ready when 0 / DRQ asserted)
- Writing the track register does **not** seek; use a Seek command (target track in data register) and wait for BUSY to clear
- Overlay RAM/ROM control is critical during boot and disk I/O

## Microdisc ROM boot flow (critical - reverse engineered)

The Microdisc ROM (8KB at `$E000-$FFFF`) has its own boot sequence that is **not** compatible with Apple II-style chain-loading from sector 0. Understanding this is essential for creating a bootable p-System disk.

### ROM reset flow (high-level)

```text
RESET -> init hardware -> init I/O vectors
  -> display default boot message/screen
  -> read track 0, sector 1 to $C000
  -> validate/init checks (e.g. non-zero marker at $C013)
  -> search directory for "SYSTEMDOS"
    -> if found: load descriptor/data per ROM rules, set up vectors, execute payload
    -> if not found: remain in boot/error state
```

### Key facts (reference)

- ROM reads **track 0, sector 1** (not sector 0) to `$C000` via the Microdisc FDC.
- "Insert system disc" is the default boot screen until a valid `SYSTEMDOS` is found/loaded.
- Directory entries are 16 bytes starting at offset `$26` in the directory sector (Sedoric-style layout).
- Expected primary filename is `SYSTEMDOS` (BOOTUPCOM handling is ROM-specific; not required for our current strategy).
- Boot-sector/init checks require expected marker bytes to be non-zero (commonly including `$C013` in observed layouts); exact checks are ROM-specific.
- Descriptor/data-sector conventions and ROM vector behavior are subtle and ROM-specific; see format notes below and validate against ROM/Oricutron behavior.
- The boot path **enters SYSTEMDOS at the fixed address `$024A`** (observed as `JMP $024A` in the RAM code loaded by the ROM), not at the descriptor load address `$0200`.
- `$0244` must retain `4C 22 EE` (`JMP $EE22`) as the ROM IRQ trampoline, and page 2 is ROM scratch during boot; our loader keeps only a stub there and relocates its body to `$9000` via a second descriptor block.

## Sedoric file system format (reference)

The Sedoric format uses indirection for file storage (directory -> descriptor -> data sectors).

### Directory sector (256 bytes, typical)

```text
$00-$22 Header/reserved
$23-$24 Forward pointer (track, sector) for next directory sector (0,0 = last)
$25     File count in directory
$26+    16-byte entries:
  [0-8]  Filename (9 bytes, space-padded)
  [9-11] Extension/type bytes
  [12]   Descriptor sector
  [13]   Descriptor track
  [14]   Sector/count-related field (usage varies by implementation/context)
  [15]   Flags (e.g. $40 = UNPROT)
```

### Descriptor sector (256 bytes)

Contains forward pointer and block/data references (pairs of track/sector), plus metadata used by ROM loading/copy routines.

### Data sector (256 bytes) - count-group/copy format (ROM-dependent)

Data sectors can encode copy operations/count groups consumed by ROM routines, including destination/forward-pointer fields in sector header/metadata areas. Exact behavior is ROM-specific and was reverse engineered for this project.

**Important:** For this project, the authoritative implementation details are in `makedisk.py`, `src/boot.asm`, and emulator/ROM behavior observed during debugging.

## Apple II differences to remove/adapt (interpreter/BIOS)

Examples of Apple II-specific behavior that must be removed or replaced:

| Apple II feature | Oric replacement |
| --- | --- |
| `$C000` KBD / `$C010` KBDSTRB | VIA/PSG keyboard matrix scan |
| `$C051/$C052/$C054/$C057` soft switches | ULA/text-hires attribute/control handling |
| `$C081/$C083/$C08B` LC banking | No LC banking (flat RAM model / overlay control differences) |
| `$C002/$C004` aux/main memory | No aux memory |
| Slot I/O (`$C0nX`) | Microdisc WD1793 registers (`$0310+`) |
| BIOS placement assumptions | Oric layout (`$C000` BIOS region in this port) |

## Debugging notes

- A useful local debugging approach is attaching `gdb` to Oricutron and inspecting emulator state (e.g. `struct machine`/CPU/memory) to diagnose freezes or illegal-opcode/JAM conditions.
- If the emulator enters `EM_DEBUG`, CPU execution may stop until mode is changed back to running (implementation-dependent; see Oricutron source).

## Reference documents

- Apple Pascal 1.3 p-machine source (annotated 6502 disassembly): `http://pascal.hansotten.com/uploads/ucsd/pcode/applepascalinterpreter%20PMACH13.TXT`
- P-Source guide (Hyde, PDF): `http://pascal.hansotten.com/uploads/ucsd/apple/ii/Hyde_P-Source-A%20Guide%20to%20the%20APPLE%20Pascal%20System_1983.pdf`
- P-Source guide (Hyde, plain-text/DjVu OCR, `hyde_djvu.txt`): `https://archive.org/stream/Hyde_P-Source-A_Guide_to_the_APPLE_Pascal_System_1983/Hyde_P-Source-A_Guide_to_the_APPLE_Pascal_System_1983_djvu.txt` (searchable reference for p-code/CSP/procedure-call and runtime details)
- UCSD p-System / UCSD Pascal Internal Architecture Guide: `http://pascal.hansotten.com/uploads/ucsd/softech/UCSD%20P-System%20&%20UCSD%20PASCAL_Internal_Architecture_Guide.pdf`
- Oric hardware wiki: `https://wiki.defence-force.org/index.php?title=Oric_hardware`
- Oric ULA notes: `http://www.defence-force.org/computing/oric/docs/ula.txt`
- Oricutron source: `https://github.com/pete-gordon/oricutron` (and local emulator sources when available)

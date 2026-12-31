# Native development backends

Run `python3 tests/native_machine.py` from the repository root. On a Mac,
add `--roundtrip` to disassemble and reassemble the entire x86-64 fixture
corpus with Xcode's llvm-objdump and cc. The old native_arm64.py entry
point runs the shared suite. The compiler here was
the one built beside this worktree.
Without that sibling worktree the script uses SQUIDC_SELF or
`self/zig-out/bin/squidc-self` in the checkout. Outputs live in `.cache/native`.

## What ran

- **Apple arm64** ran all nine generated images including the intentional
  trap, plus malformed-image tests. The suite builds the IR in self/tests/arm.sq
  and runs the bytes with compiler/lib/runtime/runner.c. No C fallback.
  The plain runner printed 42. The checked list sum returned 42.
- The C oracle exercised integer operations and comparisons, checked
  arithmetic at all four widths, conversions, NaNs, indirect calls, all
  Pass and Take forms, aggregate mutation and mixed register/stack arguments.
  The suite also checks switch holes and bounds, variable shifts, import
  addends, spill reuse, 300 integer and 300 floating values across repeated
  calls, a 70,011-byte copy, a frame over 140 KB, long forward and backward
  branches, init and a data fix. Mach queries verified RX, R and RW.
  The trap exited 134 with inner then main. Invalid images returned 126.
- 72 arm64 and 120 x86-64 assembler comparisons passed. For Intel the
  reference was `cc -target x86_64-apple-macos -c`. All 897,821 instructions
  in the nine Intel images also reassembled byte for byte, retaining branch
  widths. The independent vectors check instruction selection and operands.
  The round trip checks encodings and instruction boundaries.
- Both fixture generators ran under squidc-self run --sanitize on arm64.
  Generated instructions are uninstrumented. Squid fmt --check passed.
  Normal and test runner objects cross-compiled with -Wall -Wextra -Werror
  for Intel macOS with Apple cc and Linux x86-64 with Zig cc.
- **Never run here** — any emitted x86-64 code, either Intel runner,
  Linux mapping and trace checks, or the Intel C ABI tests. CI still needs
  to run the shared suite on both hosts. The Linux protection test reads
  /proc/self/maps. Cross-assembly alone cannot establish ABI correctness.
  There is no integrated lowering, bootstrap or confinement test here.

## Apple arm64 measurements

Each row gives the code section alone, the number of loader fixes across
all sections and median load time in microseconds. A temporary instrumented
test runner used CLOCK_MONOTONIC over 31 launches per cell, starting just
before opening the image and ending after mprotect and cache flush. This
excludes process startup, sq_start, generated code and compilation. The
calls fixture alternates 15,000 local calls and 15,000 calls to plus_one.
The far fixture uses the same 265,000 padding instructions in all runs.

| Image | Stage | Code bytes | Fixes | Load µs |
|---|---|---:|---:|---:|
| far | baseline | 5,300,812 | 9 | 558 |
| far | after call/address changes | 5,300,748 | 3 | 555 |
| far | final | 5,300,708 | 3 | 660 |
| calls | baseline | 720,088 | 30,000 | 1,616 |
| calls | after call/address changes | 360,088 | 1 | 55 |
| calls | final | 360,080 | 1 | 62 |

The far image still has two import cells and one pointer in constant data.
Its load times varied considerably under concurrent work. There was no
clear speedup for that image. The call-heavy image eliminated 29,999 fixes.
The new table consumes eight bytes per import in the constants.

### Checked list sum

The sum fixture walks three signed words (10, 12, 20). x13 points to the
next word, x14 holds bytes left and x15 holds the sum. Overflow branches
to BRK. These are llvm-objdump excerpts from the loop header through the
back edge, with hexadecimal offsets relative to the code section. The
whole image including init fell from 212 to 124 code bytes.

Before (28 instructions)

```asm
50:  mov    x9, #0x0
54:  str    x9, [sp]
58:  ldr    x10, [sp]
5c:  cmp    x14, x10
60:  cset   x9, gt
64:  str    x9, [sp, #0x8]
68:  ldr    x9, [sp, #0x8]
6c:  cmp    x9, xzr
70:  b.eq   0x78
74:  b      0x7c
78:  b      0xc0
7c:  ldr    x16, [x13]
80:  str    x16, [sp, #0x10]
84:  ldr    x10, [sp, #0x10]
88:  adds   x11, x15, x10
8c:  b.vc   0x94
90:  b      0xd0
94:  mov    x15, x11
98:  b      0x9c
9c:  mov    x9, #0x8
a0:  str    x9, [sp]
a4:  ldr    x10, [sp]
a8:  add    x11, x13, x10
ac:  mov    x13, x11
b0:  ldr    x10, [sp]
b4:  sub    x11, x14, x10
b8:  mov    x14, x11
bc:  b      0x50
```

After (11 instructions)

```asm
3c:  cmp    x14, #0x0
40:  b.gt   0x48
44:  b      0x68
48:  ldr    x8, [x13]
4c:  adds   x11, x15, x8
50:  b.vc   0x58
54:  b      0x78
58:  mov    x15, x11
5c:  add    x13, x13, #0x8
60:  sub    x14, x14, #0x8
64:  b      0x3c
```

## Interfaces and limits

- Use native_arm64.emit(m) with native_blob.write(b), or native_x64.emit(m)
  with native_blob.write_x64(b). Both require !alloc. native_ir.sq is
  unchanged. The runner accepts SQARM001 on arm64 and SQX64001 on x86-64.
  Compile with -O1 -fno-omit-frame-pointer and add -pthread -lm on Linux.
  Pass the image first. Its path becomes argv[0].
- Fields are little-endian 64-bit words. Code, constants and data lengths,
  import, fix and name counts, then init and main offsets follow the magic.
  Sections travel without padding. In memory each starts at a 16,384-byte
  boundary relative to the mapping. Import names are length-prefixed.
  Fixes use -1 for image-relative pointers. Names contain start, end and
  a length-prefixed string. All offsets include in-memory padding.
- Supply both entries. The runner calls sq_start, init, sq_leaks_from_here,
  a no-argument main returning i64, then sq_finish. Invalid status values
  become 255. Unit returns zero. Lower Result handling, test dispatch and
  aggregate main into wrappers. Use writable data for init writes.
- native_regs.sq computes live intervals across the CFG, allocates homes,
  reuses expired spill slots, lays out frames and builds the blob. It also
  identifies adjacent single-use comparisons for branches. Both machines
  rematerialize small block-local literals, fold immediate right operands
  and use indexed branch tables for six or more cases spanning at most
  twice their count. Sparse switches use comparisons. No interval splitting.
- Apple arm64 uses BL for local calls and refuses branches or calls outside
  the signed 26-bit word range. ADRP uses 4 KiB units. ADD completes local
  addresses and LDR reads runtime cells before BLR. Direct pointers in
  initialized data still require their own fixes. x8 carries sret, saved
  before use. A leaf can then reuse x8. The Apple stack argument rules
  are selected in native_arm64.sq.
- System V x86-64 uses rel32 calls, RIP-relative addresses and indirect
  import calls. Out-of-range displacements are refused. Integer homes use
  rbx and r12–r15. xmm8–13 hold short intervals and floats across calls
  spill. Division uses rdx:rax and variable shifts use cl. Large structures
  are copied to the stack. A two-word pair that cannot fit entirely in
  registers leaves the remaining register available. Hidden result pointers
  arrive in rdi and return in rax. Both machines preserve frame chains,
  align the stack to 16 at calls and probe in 4096-byte steps. No red zone.
- The runner enables SQ_TRACE_HOOK and installs a signal-safe PC lookup
  before sq_start. The pointer defaults to NULL. Misses fall through to the
  platform lookup. Preprocessing trace.c without the define confirmed the
  hook is absent from ordinary builds.
- Development only. This executes trusted local code with full permissions.
  The emitter assumes typed, well-formed IR. It checks indices, alignment,
  selected ranges and data fix bounds, without validating every size,
  signature or use before definition. The loader rejects unknown imports
  and checks section and fix bounds. Optional libraries, thread-local
  sq_site and C macros still need separate integration.

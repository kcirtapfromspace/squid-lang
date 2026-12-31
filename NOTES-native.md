# Native development backends

Run `python3 tests/native_machine.py` from the repository root. On a Mac,
add `--roundtrip` to disassemble and reassemble the entire x86-64 fixture
corpus with Xcode's llvm-objdump and cc. The old native_arm64.py entry
point runs the shared suite. The compiler here was
the one built beside this worktree.
Without that sibling worktree the script uses SQUIDC_SELF or
`self/zig-out/bin/squidc-self` in the checkout. Outputs live in `.cache/native`.

Use `--combined` to build the optional compiler tools and exercise actual
Squid source. It copies the reader and lowering into the cache from this
tree or the sibling native worktree. The resulting driver is
`.cache/native/driver`. Set `SQUID_NATIVE_TOOLS=.cache/native` and
`SQUID_CACHE=.cache/native` for its development run and test commands.
The compiler in the sibling self worktree built the fixtures and the driver.
Set `SQUID_JOBS` to limit compilation. The suite caps it at four.

## Loop performance on Apple arm64

The clearest cost in the original disassembly was stack traffic on every
iteration. In matmul, the test at 0x520 loaded both the induction variable
and its limit from the stack. The body then copied two stack slots through
x16 and reloaded indices, lengths and bases for the checked accesses.
The FP allocator already used d8 through d15. The product at 0x5a8 read d8.
Heat spilled intermediate results between checked arithmetic and bounds
tests, with branches to the very next instruction. Life reloaded inputs to
both remainders and built -1 in four instructions. Levenshtein reloaded
both string lengths, spilled a byte and the conditional result, then called
the same 17-instruction minimum function twice per cell. In particles the
sort repeatedly copied 40 bytes through five trips around a word loop.

### Changes and evidence

* Both allocators count reads and definitions with a factor of eight per
  enclosing backward edge, capped at six levels. Cold blocks have zero
  weight. The estimates only rank spill candidates. Liveness still includes
  all successors. A more expensive interval can displace a cheaper one for
  its whole lifetime. A second scan assigns reusable stack slots. Arm64 can
  also use x2–x8 between calls outside argument setup and parameter entry.
* Both emitters use fall-through in physical block order. Arm64 emits a
  single conditional branch and retries with wide jumps if any displacement
  is too large. Integer and FP arithmetic can write their homes directly.
  With just the branch and instruction changes matmul still took 314 ms and
  life 553 ms in a focused run. Adding allocation brought them to 91 and
  290 ms. The matmul counter and limit were then both in registers.
* A direct call whose complete IR is a two-word comparison and move-only
  selection can use CMP and CSEL or CMOV. The recognizer checks both paths
  including the return. It rejects any extra work, including a possible
  trap. Arm64 copies or zeros up to 64 bytes with straight-line paired
  accesses and exact tails. No check was hoisted or removed.
* For lowering, express pure minimum and maximum directly as a selection
  if the IR grows that operation. Avoid redundant aggregate temporaries
  before by-value comparator calls when aliasing and ownership allow it.
  With selection and small copies enabled together, Levenshtein went from
  130 to 100 ms and particles from 140 to 85 ms in focused runs. These
  measure the backend changes together. Any further savings in lowering
  are unknown. The reader, lowering and checker were left untouched.
* Separate shifts and adds still precede indexed accesses. String length
  reuse needs a proof that the header is unchanged. The repeated -1 is
  still present because shortening it also shrank the padding in the
  long-branch test below its required five MiB. Change that padding to a
  nontrivial full-width constant before revisiting literal emission.

### Timings

The full native_speed run matched all 24 outputs, including the release
comparison. Native time divided by development C time at -O1 went from
1.57 to 1.49 at the median and 4.81 to 2.07 at the maximum. These runs
include startup and translation and use the faster of two attempts.
The supplied earlier measurements were 1.89 and 4.67. Machine load changed
substantially between runs, so the table below uses a second, paired run.
It alternates old/C/new and new/C/old by program with the same inputs and
timing rule. All three outputs agreed for every row.

| Program | Before ms | C ms | After ms | Before/C | After/C |
| --- | ---: | ---: | ---: | ---: | ---: |
| dijkstra | 890 | 250 | 501 | 3.56 | 2.00 |
| lru | 112 | 78 | 108 | 1.43 | 1.38 |
| levenshtein | 271 | 89 | 149 | 3.06 | 1.68 |
| groupby | 84 | 44 | 74 | 1.91 | 1.70 |
| matmul | 432 | 97 | 164 | 4.47 | 1.70 |
| sieve | 91 | 65 | 80 | 1.40 | 1.23 |
| life | 947 | 255 | 503 | 3.71 | 1.97 |
| calc | 78 | 45 | 77 | 1.74 | 1.74 |
| huffman | 154 | 68 | 127 | 2.26 | 1.87 |
| particles | 214 | 83 | 133 | 2.56 | 1.60 |
| wordfreq-structs | 92 | 61 | 73 | 1.51 | 1.20 |
| queens | 333 | 136 | 204 | 2.46 | 1.50 |
| ledger | 58 | 34 | 46 | 1.67 | 1.33 |
| limiter | 61 | 36 | 58 | 1.69 | 1.60 |
| catalog | 81 | 54 | 96 | 1.50 | 1.76 |
| replicas | 85 | 46 | 73 | 1.83 | 1.57 |
| paths | 134 | 84 | 96 | 1.61 | 1.15 |
| packets | 45 | 31 | 39 | 1.45 | 1.26 |
| runs | 68 | 49 | 53 | 1.40 | 1.08 |
| folders | 50 | 37 | 47 | 1.38 | 1.29 |
| prefixes | 197 | 121 | 164 | 1.63 | 1.36 |
| trials | 56 | 36 | 53 | 1.57 | 1.47 |
| filter | 172 | 67 | 86 | 2.57 | 1.28 |
| heat | 295 | 86 | 140 | 3.44 | 1.62 |
| Median | | | | 1.72 | 1.54 |
| Worst | | | | 4.47 | 2.00 |

Catalog regressed by 15 ms in the paired run. The standalone run put
it at 1.71 times C. For `squidc run self -- version`, ten interleaved
samples per encoder gave medians of 293.3 and 300.6 ms (+2.5%). A repeat
gave 316.9 and 324.4 ms (+2.4%). Both fit the relative 10% budget.
Neither reproduced the supplied 250 ms baseline under this load.

### Verification and limits

* The enclosing macOS sandbox rejects another sandbox_init. For trusted
  benchmark and test inputs only, a temporary runner build omitted the
  nested confinement call. Both encoders used that harness. The copies
  of native_speed and native_programs pointed at the temporary tools.
  The build script's worker count was capped at four. No runner or policy
  source changed in the checkout. Confined performance still needs a run
  outside this sandbox.
* All 54 program tests passed. The SQUIDC wrapper removed --sanitize,
  set SQUID_NATIVE_TOOLS and set SQUID_CC to the empty string. Of fuzz
  seeds 1–601, one exceeded the generator limit and the other 600 agreed
  with the model, including 203 expected traps. All 600 flow seeds agreed,
  including 251 expected traps.
* The checkout failed native_symbols.py --check on native_version.h.
  In a scratch copy, regenerating the ABI files with tools/native_symbols.py
  let tests/native_machine.py --unconfined --roundtrip pass with the stock
  runner. This includes refusal of nested confinement, trap frames, loader
  checks, 72 arm64 and 120 x86-64 assembler comparisons and the x86-64
  fixture round trip. The kernel comparison was skipped. x86-64 execution
  remains for the container. Coordinate ABI regeneration with the runtime
  owner before running the suite in the main checkout.

## Previous runner measurements

- `python3 tests/native_machine.py --unconfined --combined` passed on
  Apple arm64. All 14 machine fixtures ran, including the expected faults.
  The 72 arm64 and 120 x86-64 assembler comparisons passed. New arm64 code
  sizes in bytes were 120 for the permission probe, 228 for the test
  table, 272 for TLS isolation, 324 for the worker trap and 252 for stack
  overflow. No new timing study was made.
- With C compilation disabled in the rebuilt driver, a real test spawned
  and joined a task, pushed its result into a vector and passed. A separate
  deliberate worker panic reported its source location and closure in
  spawn. The hand-built table reported one pass and three failures, with
  captured trap text, one leaked block and a timeout. The worker overflow
  trace included deep and worker. Mach queries checked current and maximum
  RX, R and RW protections. The ordinary runner linked only libSystem.
- **Confinement ran outside of a sandbox** on this Mac and on Linux arm64
  (Debian 13 in a container, kernel with Landlock): both policies, and an
  image that brings its own sq_may. `--unconfined` is for places where the
  system refuses, such as another sandbox or an emulator.
- **Linux arm64 and x86-64 ran** the whole suite on 2026-12-30, the second
  one in an emulator and with `--unconfined`. Still never run: Intel Macs,
  real Intel processors, and pages of 64 KiB.

## Earlier measurements and checks

- **Apple arm64** ran the original nine generated images including the intentional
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
- The timings below predate descriptor handoff, ABI validation and
  confinement. They measure the earlier loader only.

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

- native_ir.sq is unchanged. Use native_arm64.emit_for with APPLE and
  native_blob.write for SQARM001, or LINUX and native_blob.write_linux
  for SQLNX001. The old emit entry chooses Apple. Use native_x64.emit
  with native_blob.write_x64 for SQX64001. Build the runner with -O1
  -fno-omit-frame-pointer and add -pthread -lm on Linux.
- Fields are little-endian 64-bit words. Code, constants and data lengths,
  import, fix and name counts, then init and main offsets follow the magic.
  Sections travel without padding. In memory each starts at a 16 KiB
  boundary relative to the mapping, or 64 KiB for Linux ARM64 so both
  4 KiB and 64 KiB pages work. Import names are length-prefixed.
  Fixes use -1 for image-relative pointers. Names contain start, end and
  a length-prefixed string. All offsets include in-memory padding.
  A final ABI word covers the runtime sources and import table. Older
  images must be regenerated.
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
- Arm64 uses BL for local calls and refuses branches or calls outside
  the signed 26-bit word range. ADRP uses 4 KiB units. ADD completes local
  addresses and LDR reads runtime cells before BLR. Direct pointers in
  initialized data still require their own fixes. x8 carries sret, saved
  before use. A leaf can then reuse x8. Both targets leave x18 alone.
  Linux uses eight-byte stack slots and extends narrow inputs on receipt.
  Apple packs stack arguments by size. The choice is per emission.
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

## Runtime and authority

Run `python3 tools/native_symbols.py` after runtime changes. The generator
expands the header macros and scans core and module definitions, including
static functions. Taking an inline function's address gives it a callable
body with the same sq_threads atomic path. Vec push uses the element type's
size, and the reader can also expand it into sq_vec_put. sq_set_site and
the TLS address accessors resolve the current thread on each call. The
runner uses task.c's own thread entry and alternate signal stack. Compile
time checks include the native reader's 112-byte lock storage and offset
144 for SqMutex.value on every target. The suite checks the generated
files, direct codegen names, arithmetic families and standard externs.

Optional modules use the existing C fallback. HTTP, WebSocket, net TLS,
SQLite, gzip and PostgreSQL bring their own libraries there. This avoids
loading curl, sqlite3, zlib or libpq on startup and maintaining another
native runtime variant. Unsupported imports or lowering return 8 from the
encoder before launch. Explicit confinement modes, sanitizer builds,
release builds and profiling also stay on the ordinary compiler path.
Loader or confinement failure never triggers fallback.

The compiler keeps codegen.Output.may separate from the encoder response.
Its launch helper opens and unlinks the temporary image, writes a magic
word and six permission bits in two 64-bit words to a pipe, and execs
the runner with both descriptor numbers followed by the program argv.
The runner validates and closes both streams, finishes relocation and
page protection, installs the trace lookup and calls confine.c before
sq_start or init. The policy channel assumes a trusted parent. It does
not authenticate the parent or verify arbitrary machine instructions.

Linux uses NO_NEW_PRIVS, Landlock and seccomp in that order. As in
confine.c, without Landlock the filter still limits writes but reads can
succeed. The runner filter also denies executable mmap, mprotect,
pkey_mprotect where available, and executable shared memory. macOS
lowers the Mach maximum protections and requires sandbox_init even for
pure Squid. It has no equivalent general ban here on fresh executable
mappings. As in the C backend, a program allowed to start other programs
and the compiler's full test policy skip kernel confinement. That also
means no seccomp ban on new executable memory in those runs.

The test table is an ordinary relocated SqTest array. Generated main
calls sq_run_tests, so sampling, output and fork isolation stay shared.
The test runner enables SQ_LEAKS block counting without ASan's allocation
size checks. The old ordinary fork loop waited indefinitely. It now
accepts SQ_TEST_TIMEOUT_MS; without it both wait as long as before. The fixture uses 500 ms.
The parent kills and reaps an overdue test and reports it in table order.

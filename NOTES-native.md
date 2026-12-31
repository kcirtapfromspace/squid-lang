# Apple arm64 development backend

Run `python3 tests/native_arm64.py` from this worktree. It uses the sibling
`self/zig-out/bin/squidc-self` and puts compiler cache and fixtures in
`.cache/native`. The compiler builds a Squid program that constructs IR by
hand. Only the runner executes the resulting images. There is no C fallback
for the functions under test.

## Contract for the lowering

- `native_arm64.emit(m)` needs `!alloc`. Pass its successful result to
  `native_blob.write(b)` for a `Vec(u8)`. Compile `compiler/lib/runtime/runner.c`
  with `cc -O1 -fno-omit-frame-pointer` and pass the image path first, followed
  by the program arguments. The image path becomes argv[0].
- Blob has no page size, architecture, signature for main or permission data.
  SQARM001 uses 16,384-byte section alignment and little-endian 64-bit fields.
  Code, constants and data lengths, import, fix and name counts, then init
  and main offsets follow the magic. Sections travel without page padding.
  Imports are length-prefixed strings. Fixes use -1 for image-relative.
  Names contain start, end and a length-prefixed string. Offsets include
  page padding in memory. Use writable data for anything init will write.
- Both entry indices are required. Supply an empty init when necessary.
  The runner calls sq_start, init, sq_leaks_from_here, a no-argument main
  returning i64, then sq_finish with status clamped to 255 for invalid values.
  A unit return clears x0. Lower Result handling and test dispatch into
  wrappers. A raw aggregate main cannot be called with this wire format.
- For Func.result.memory(r) the backend binds r to the incoming x8 pointer
  and also saves x8 in the frame. Last.give.memory copies from the indicated
  address into that saved destination. Other result registers in the signature
  are descriptive. Call results use the actual Take operands.
- No changes to native_ir.sq. The runner is **development only**. It executes
  arbitrary trusted local instructions with the runner's permissions. There
  is no policy, authentication, confinement, or hardened runtime support.

## Implementation and limits

All Inst and Last variants have emission paths. Intervals propagate live-in
uses through predecessors, including loops. Values spanning calls get
x19–x28 or d8–d15. Short intervals get x13–x15 or d18–d31. Remaining values
spill to separate slots. No interval splitting or spill reuse. Every function
links x29 and x30 and probes the frame in 4096-byte steps. APPLE controls
small stack arguments and reservation of x18. Linux has not been tested.

Conditional transfers skip a single B instruction. Local branches outside
the signed 26-bit word range are refused. Addresses and direct calls use
adjacent relocated literals, avoiding ADR range limits at the cost of code
size and load-time fixes. Switches use linear comparisons. Cold blocks
follow the others except that block zero is always first.

Emission refuses missing entries, empty functions, invalid register, slot,
branch or relocation indices, unsupported checked operations, nonstandard
alignment (stack up to 16, data up to 16384, powers of two), and out-of-bounds
data fixes. This assumes typed, well-formed IR. It does not validate all
sizes, type agreement, argument signatures or definedness. The runner
checks section and relocation write bounds and rejects unknown imports.
The table includes core helpers and type descriptors. Optional library
modules, thread-local sq_site and C macros need separate integration.
trace.c has no registration hook. A local preprocessor adapter redirects
the call to sq_frame_name using the spelling of its pc argument. This is
fragile if that file changes. A real lookup hook would be preferable.

## Measurements and checks on this Mac

- 64 comparisons to the Mach-O text bytes from cc -c. The suite exercises
  every opcode form in the encoder, not every operand combination.
- The regular runner printed 42. The C fixture checked all integer Ops and
  comparisons at signed and unsigned extremes for all four widths, checked
  overflow and success paths, NaN comparisons, conversions, all Pass and Take
  forms in both directions, independent aggregate copies, and indirect calls.
- 300 integer and 300 floating values survived repeated calls in a loop.
  The 5,300,812-byte code image crossed the padding in both directions,
  copied 70,011 bytes in a frame over 140 KB, and checked init and data
  relocation. Mach region queries saw RX, R and RW respectively.
- The deliberate trap exited 134 with inner then main. Invalid loader inputs
  returned 126. The Squid fixture generator passed under --sanitize. Generated
  machine code itself is uninstrumented. Both runner builds passed Clang
  -Wall -Wextra -Werror. Squid fmt --check passed on the three Squid files.
- After one warmup, median wall time over 30 Python subprocess launches
  with stdout discarded was 1.73 ms for the 140-byte print image and 2.27 ms
  for the large fixture. This includes process start and loading. It excludes
  compilation, lowering, emission and serialization.
- No integrated lowering, whole-compiler bootstrap, random differential
  campaign, confinement, worker or Linux tests in this worktree. The first
  git add and commit failed creating the worktree index.lock with Operation
  not permitted. Changes are uncommitted.

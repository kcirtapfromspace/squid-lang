# Keeping a release

HEAD before this work is d999cb4. No commit here. After publishing a stable tag run
`tools/keep.py v0.2.0` (substitute the new tag) and check in the resulting directory.
Use trusted tags only. The reader runs the setup of that tag's tests/docs.py through
the definition of jobs and builds its Zig compiler. If the reader changes shape the
extractor may need updating. No checkout or download. Running twice gave identical
files.txt, the SHA-256 list covering every generated file but itself. It excludes the
handwritten broken.md, which survives regeneration.

The release build fetches history and checks the inventory for every stable version
tag except the one being built. Without 0.2.0 the check for 0.3.0 said
`before releasing, run tools/keep.py v0.2.0`. It passed with the folder present.
The normal suite runs the programs. No second build of the historical compiler in CI.

## What survived

90 whole programs (2 guide, 88 book), 84 output blocks, 3 proof reports, 54 run pairs,
10 standalone examples and 2 example packages. No other packages in tests at that tag.
Tests run on a temporary copy with relative paths for diagnostics. As in tests/docs.py
we run the examples' tests, not arbitrary server mains. The three deliberately wrong
book programs have to fail as shown. A book example that calls proc.exit(2) caught an
early mistake here. We check failure as the book did, not necessarily exit 1. The run
pairs specify exact exits. Traces allow inlined callers as in tests/run.py.

1,402 entries across 99 library files. The module list printed by doc repeats term,
so we ask about every file in the tag, but for _lz and _search, which nobody can import,
and native, which is there for squidc. Signatures
include type members and defaults, without comments or proof badges. One safe change
we recognize is dropping effects on the function itself. Other differences get
reviewed conservatively. This cannot see a change the compiler leaves out of doc.
A new name is fine. Identical names and signatures alone cannot guarantee behaviour.

No break, no compiler change, no exceptions. Outside of the sandbox, both compilers agreed with
every signature and 156 of 156 programs passed. Inside of it 147 did: eight chapter 11 programs and chat
could not listen on localhost in the sandbox. They still fail the suite. They aren't
waived. Three workers, warm caches, direct runs took 9.7 s (Zig) and 4.0 s (Squid)
including those failures. Recheck those nine on a host with loopback.

## Making it fail

Each change was in a separate build of the current Zig compiler under .cache,
restoring the source between builds.

- Renamed crockford and from_crockford with their callers. Both std/base names came
  back as missing. Changing only the definition first broke the library's own test
  at doc time, so that alone wouldn't have demonstrated the comparison.
- Changed the HTTP timeout from 30.0 to 31.0. The failure showed the two Request
  declarations with both defaults.
- Refused a block as a while condition. tests/run/lazy.sq:24 still reported
  PRS_EXPECTED after fix. Removing while altogether had broken the compiler bootstrap
  before we could test a saved program.
- (Coordinator) Gave `zigzag` in `std/base` an `!alloc` that it does not need: `FAIL std/base.zigzag`, with both signatures.
  The first try, `Running.mean` in `std/stats`, showed nothing: other functions there call it, so the library itself did not compile.
- Added one before printing a float. tests/run/shortest_edge.sq changed from
  5e-324, 1e-323 and 1.5e-323 to three lines of 1.0. basics.sq and others failed too.

A scratch release with a missing !io compiled after fix and printed 42. Its saved
file stayed untouched. A missing public name failed, passed with an exception and
a second exception for the repaired file failed as unused. Each line of broken.md
takes the form “- `std/base.name` Use base.replacement instead.” A program uses its
relative path. A person reviews the advice. The test checks presence and use.

Neither the design nor the code review with Codex could start in the sandbox (operation not
permitted). In local review I checked for omitted modules, missing fixtures, exit
status hidden by matching text, and edits to the originals.

## If we retire a function

Keep a forwarding function. Mark it with its replacement and the first deprecated
version. Warn at the resolved call, underline the name and offer the replacement as
an edit for squidc fix when arguments, effects and result still fit. For a change
of arguments, show an example and leave the edit to the caller. Test the diagnostic
in both compilers and keep the old calls here. No new warning implemented.

Suggested release note and roadmap update: The compiler checks programs and library
signatures back to 0.2.0 on every test run. See chapter 15 for the limits.

I also ran the tagged Zig compiler against the snapshot, using today's Squid compiler
for the three proofs. The same nine listeners failed. Six more examples printed the
correct output followed by a sandbox initialization warning on that older compiler.
The snapshot uses the published output blocks, never output captured on this host.

## Verification

Zig build, unit tests and the self build passed. tests/docs.py reported 9 bad out
of 165, the same listeners. The final direct timings above include a stricter check
that a printed line saying “exit 1” cannot stand in for a nonzero exit status.
The locked tests/all.py run with Zig passed 14 of 26 suites in 327 s. The failures
were kept, confine, docs, libs, libs_media, libs_services, std, audit, postgres,
tls, ws and http_stress. This sandbox denies local sockets, writing under the
home directory for confine, and downloading Unicode data for libs_media.
With squidc-self the same 14 of 26 suites passed in 123 s under the lock.

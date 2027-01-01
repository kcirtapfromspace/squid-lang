# Resume

Read this first, then act.

## Where it stands

Squid v1 is on branch `main` (since 2027-01-01; `v1` before that), public since 2026-12-30 under MIT or Apache 2.0. It is a new compiler (`compiler/`, Zig 0.16, one C
backend) for a new language under v0's rule. v0 is tag `v0`; its phase notes are in the
`RESUME.md` of that tag.

v1 stands on its own. Its yardstick is `spotter`, a real service that also exists in Rust and in Blood: all pass the
same black-box tests. `docs/measurements.md` has the numbers, `docs/neighbours.md` says where Squid stands among other
languages and what it does not do.

There are two compilers. `compiler/` is in Zig: it needs nothing but Zig and is the referee. `self/` is in Squid: it compiles
itself, alone has `prove`, `debug` and machine code of its own for `run` and `test`, and is what `tools/release.sh` packs.
A change of the language is made in both, and `python3 tests/self.py compare` says whether they still agree to the byte.

## Read order

1. `SQUID.md`: the design, and why
2. `docs/guide.md`: the language as its users see it. `squidc guide` prints it, so it must stay true. `docs/book/` is the
   same at length
3. `docs/internals.md`: how the compiler works, how to add to the library, the tests
4. The last rounds of `docs/duck-log.md`

## Working on it

```sh
zig build && zig build test && python3 tests/all.py     # some minutes; nothing is done before this passes
python3 tests/self.py all                               # after any change to a compiler: both give the same
python3 tests/fuzz.py 3000 1                            # after any change to codegen.zig or squid.c
python3 tools/native_symbols.py && python3 tools/native_protos.py   # after any change to the runtime's functions,
python3 tests/native.py && python3 tests/native_machine.py          # for the machine code of our own
python3 tests/flow.py 3000 1                            # the same, about control flow
python3 claims/claims.py try memory                     # the same again with new seeds, and a third maker of programs (tests/shapes.py)
python3 tests/prove_fuzz.py 3000 1                      # after any change to the prover: "proved" must be true
python3 tests/docs.py --write                           # puts what programs print into the guide; read the difference
python3 bench/run.py                                    # after any change meant to make it faster
```

- A new rule of the language needs a case in `tests/run` or `tests/errors`, and a line in the guide.
- A bug gets a test that fails before it is fixed.
- Every change of design and every review is a round in `docs/duck-log.md`. Append; never edit earlier ones.
- The one who did not write the code reviews it. For Codex, use its own review command with plain instructions:
  `codex exec --cd DIR --sandbox workspace-write review -o OUT.md - < prompt.txt`, in a worktree with a built
  `zig-out/bin/squidc`. Its safety filter had refused earlier prompts that spoke of hostile input and memory errors;
  this one it never refused. Then let it review the fixes too, until it finds nothing (see v1, Round 6).
- Codex has not seen the compiler's core and the runtime of the first v1 round. Other Claude agents reviewed those,
  and Gemini (Antigravity's `agy`) wrote and reviewed parts of the second round.

## Next

- Before a release: set `version` in `compiler/main.zig`, `self/src/main.sq` and `self/squid.toml`, push a tag of the same name
  (`v0.0.3`; one step for each release, see `docs/book/15-packages.md`), after CI is green on that commit. `.github/workflows/release.yml` then makes a draft with binaries from `tools/release.sh`.
  Look at the draft, try `SQUID_VERSION=… tools/install.sh`, publish it with `gh release edit TAG --draft=false --latest`, run `tools/keep.py TAG`, then set the version to the next one with `-dev`. The site gives out `tools/install.sh`.
- `ROADMAP.md` says what comes next and why. A program is held to its `main` by `runtime/confine.c`; after a change there run `tests/confine.py` on macOS, on Linux
  with glibc, with musl, and once without Landlock (a seccomp profile that refuses `landlock_*`).
- The site shows `docs/`, and its build stops at a link that leads nowhere: after a change there, run `zig-out/bin/squidc run site -- build` before you push.
- Still missing: vector instructions in the language. The runtime has them in one place, written by hand: the search
  of `std/regex`.
- WebAssembly has no threads and no network. WASI preview 2 would bring the network.
- Packages: `squidc add` takes a path or a git tag. There is no registry, on purpose, until there are packages.

# Trials

Five parts are measured: [speed](speed/README.md) with two sets that nobody had tuned for, [one](heldout/README.md) and [another](heldout2/README.md), [compression](compression/README.md), [safety](safety/README.md),
[security](security/README.md) and [a package that turns hostile](supply/README.md). A sixth, [coding models](agents/README.md), is a design that nobody has run.

See the [speed and compression trial notes](TRIAL.md) for the rule critique, setup, input checks and profiles. Run `python3 evals/fetch.py` and inspect the downloaded sources before starting the trials.

Squid says that it is fast, safe and small. This folder tries to show that it is not, next to Rust, Zig, Python, Blood and,
where it helps, C. Every number can be made again: `python3 evals/run.py`.

The rules were written before the first result of these trials. Only `nbody` and a program with trees had been measured before, against
Rust, in `bench/`.

## What is claimed, and what would refute it

| Claim | Refuted when | So far |
|---|---|---|
| A program that calls no C cannot touch memory that is not its own | one case in `safety/` goes on after such an access, or a sanitizer reports one | holds in these 33 cases, but **our own search refuted it** for the version before 67eee35, see below |
| A mistake is refused or stops the program with its place; it is never silent | a case in `safety/` ends with exit code 0 and a wrong answer | **refuted**: 3 of 33, see below |
| Speed is near Rust's, and far from an interpreter's | the geometric mean over `speed/` is more than 1.5 times that of safe Rust with overflow checks | holds: [0.83](speed/README.md), or 0.93 without the two rows that flatter us. On [twelve programs that nobody had tuned for](heldout/README.md) it was 1.21 when they were first run |
| Compression in the library is correct and usable | a file does not come back, a reference program cannot read what we wrote or we cannot read what it wrote, or we are more than 5 times slower than the reference | holds: [every file](compression/README.md), at worst 3.7 times the time |
| Input from outside cannot stop a program or make it do endless work | a case in `security/` traps, hangs, or takes memory out of proportion | holds for [26 attacks](security/README.md), after one repair |
| A dependency cannot do in secret what its signature does not say | a package in `supply/` reads a file or opens a connection, and the program that uses it still compiles without saying so | holds for [code in Squid](supply/README.md) |
| A program cannot do what its `main` does not say, not even through C | a secret arrives in the rows of `report` in `supply/`, or an attempt in `tests/confine.py` works | holds on Linux; on a Mac **not for code that a library runs when it is loaded** |
| A program reaches no file and no host but those that its `[limits]` name, not even through C | the secret arrives in the rows of `limited` in `supply/`, or an attempt in `tests/confine.py` works | the same. Which host it is, our own gate decides and no kernel |

**Where Squid was not safe.** On 30 December 2026 we found that `?` on an `Option` or `Result` lying inside its own type
(`enum E { more(Option(E)) }`) took the value out of a block that others still held: a use after free, in safe code, by a fault in the compiler.
None of the 33 cases has such a type, so this folder did not find it; reading the compiler did. It is repaired, `tests/run/boxed_try.sq` keeps it, and the random
programs of `tests/fuzz.py` now make such types and find it in the old version within 40 programs. A language is as safe as its compiler, and ours is young.

**Where Squid is silent.** A number that loses an update because two threads read and wrote it under two locks (`lost-update`); an ID that
is rounded on its way through a `f64` (`rounded-id`); a bit that leaves an unsigned number in `<<` (`shift-loses-bit`). The second and third are
by definition, as in the other languages, and the first is a mistake in the order of steps that no language here sees. The claim that
remains: *no mistake with memory, sizes, indices, missing values or errors is silent.* The table is in [safety/README.md](safety/README.md).

## Rules

1. **Programs of other languages come from their own people** where they exist: the Benchmarks Game, and the benchmark collections of
   the languages themselves. They are fetched, not copied, at a fixed revision. What we had to write ourselves is marked, and its
   reviewer is not its author.
2. **The same work.** Outputs are compared before anything is timed. Each speed row says whether it is the same algorithm line by line,
   or the best safe program we know.
3. **Each language as its users ship it**: `cargo build --release`, `zig build-exe -O ReleaseSafe`, `python3`, `squidc build`,
   `blood build --release`. Rows for Rust with overflow checks and for Zig's `ReleaseFast` are extra, and marked, since they
   promise something else.
4. **In turns** (A B C, C B A), at least ten rounds, on a machine that does nothing else. Medians, with the spread. A difference smaller than
   the spread is "the same".
5. **Losses stay in.** No row is removed because of its result. A case that cannot be written in a language says why.
6. **Safety cases are the plainest program with the mistake in it**, in safe code, in the build that people ship. Next to it stands the
   same program without the mistake, which has to build and give the right answer: so a program is never refused for a slip of ours. The outcomes:

   | | |
   |---|---|
   | `-` | cannot be written in the language, and the case says why |
   | `refused` | by the compiler |
   | `right` | the mistake is none here: the right answer comes out |
   | `stops` | with a message |
   | `crashes` | by luck: a segmentation fault |
   | `hangs`, `grows` | goes on for ever, or takes memory until there is none |
   | `silent` | goes on with a wrong answer and says nothing |
7. Versions, flags, machine and date are in every result file.

## Where the cases come from

- `speed/`: the [Benchmarks Game](https://benchmarksgame-team.pages.debian.net/benchmarksgame/), and work that services do: JSON, sorting, maps, text.
- `safety/`: classes of the [Common Weakness Enumeration](https://cwe.mitre.org/), chosen from its list of the 25 most dangerous and from
  [NIST's Juliet suite](https://samate.nist.gov/SARD/test-suites), which exists for C, C++, Java and C# only. Ours are new programs, not a port.
- `compression/`: the Silesia corpus, against the reference programs.
- `security/`: [Wycheproof](https://github.com/C2SP/wycheproof) for cryptography, [JSONTestSuite](https://github.com/nst/JSONTestSuite) for the parser,
  and inputs made to do harm: archives that unpack to a thousand times their size or out of their folder, patterns that take exponential
  time, keys that collide, requests that two servers read differently.

We made Squid, so read our results as those of an interested party, and run them yourself.

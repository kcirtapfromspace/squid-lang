# Where Squid stands

Models write much of the code now, and people have to answer for it. So one question matters more than it did:
how do you know what a program does without reading all of it? A [catalogue](https://agentlanguages.dev/) counts
83 languages that try to answer. Squid is one of them, and it stands on older ones.

## Squid's answer

- **Every signature says what the function can do.** Twelve words, such as `!fs` and `!net`. The compiler writes
  them, checks them, and follows them through every call. The kernel [holds the finished program](confinement.md) to those of `main`, C code included.
- **Values.** What you give away stays as it was for you. There are no references, so nothing changes behind
  your back.
- **Mistakes are loud.** Errors are values that must be looked at. A number that does not fit, or an index out of
  range, stops the program and says where. [Three of 33 plain mistakes](../evals/safety/README.md) still pass unnoticed.
- **Little to learn.** The language fits on one page.

## Neighbours

What each does best, and when to take it instead of Squid. As of 30 December 2026, from their own pages.

| Language | How you know what the code does | Take it when |
|---|---|---|
| [Rust](https://rust-lang.org) 1.101 | Ownership: no memory errors and no data races, without a garbage collector | It has to work for ten years. Nothing here has its libraries, its people or its record |
| [Zig](https://ziglang.org) 0.17 | Nothing is hidden: no hidden control flow, no hidden allocation | You work close to the machine, or next to C |
| [Koka](https://koka-lang.github.io) 3.2 | Effects in types, and handlers that give them a meaning. Squid's effects come from this line of research | You want to define effects yourself |
| [Gleam](https://gleam.run) 1.19 | Types without null and without exceptions, on Erlang's machine | A service must live on while parts of it fail |
| [Roc](https://www.roc-lang.org) 0.1 | Pure functions; those with effects carry a `!` in their name | You like to think in functions |
| [Blood](https://blood-lang.org) 0.0.28 | Services in signatures that a test can replace, model checking, random tests that shrink. Early pre-alpha | You need its 128 packages, or windows and buttons |
| [Rattle](https://github.com/anthropics/rattle) | Proofs down to the bytes of the program, checked by a small kernel. A research preview, for x86 Linux | A mistake is not an option, and there is time to prove it |
| [SPARK](https://www.adacore.com/about-spark) | Contracts that are proved, on top of Ada. In aircraft and railways for decades | Somebody has to certify it |

Claude, which made a good part of Squid, comes from the company that made Rattle.

## What Squid does not do

- **Libraries.** 102 modules come with it, but nothing for gRPC, windows or graphics cards, and nobody from
  outside has audited the cryptography. There is no package registry; a
  dependency is a repository and a revision.
- **Windows.** Squid makes programs for macOS and Linux, and WebAssembly.
- **Proofs of everything.** `squidc prove` shows that an index is in range or that a contract holds, one function at a
  time. It has no "for all" and no "there is", and it says nothing about the machine code. Rattle and SPARK go further.
- **Control over memory.** Counting references costs time. An array of fixed size lies in the value that has it;
  beyond that you cannot choose where a value lives. For the last bit of speed take Rust, Zig or C.
- **Stopping by force.** `task.group` ends its threads together, but it asks them: a thread stops where it waits
  or where it looks, and not in the middle of a long calculation or of a call into C. There is no async.
- **Years.** The first version is from 2026, and few people have used it.

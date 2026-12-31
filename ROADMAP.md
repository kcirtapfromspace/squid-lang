# Where this is going

## Why Squid

**A Squid program cannot do what its signature does not say.** The compiler checks it in the code, `squid.toml` holds each package to it, and the kernel [holds the finished program to it](docs/confinement.md), C
code included. You can run something that a model or a stranger wrote and know from one line what it is able to do.

It counts only as long as it is measured: [a package that turns hostile](evals/supply/README.md) and [a library that tries everything](docs/confinement.md). Speed, memory safety and
libraries are what it takes to be considered at all. They are not the reason.

## How grown up is it?

Nobody outside has used it. That is the largest gap, and no line of code closes it. What can be checked:

| | Has to hold | Now |
|---|---|---|
| **Somebody else can use it** | one command installs it on macOS and Linux | there since 0.2.0, a release to try |
| | a program that compiled with one version compiles with the next, or `squidc fix` repairs it | no promise yet |
| | manual, language server, formatter, tests, profiler | there |
| | a debugger that stops at a line of Squid | missing |
| **It is fast enough** | 1.10 times Rust's time or less on programs nobody tuned for, new ones each time | [1.08](evals/heldout2/README.md), before that [1.19](evals/heldout/README.md) |
| | no such program takes more than 1.5 times | one of twelve: 2.7, since there are no arrays of fixed size |
| | a change can be tried at once: one line within 0.02 s, the whole compiler within 0.25 s | there since 0.3.0, on machine code of our own |
| **It can be trusted** | what it promises is attacked with every change, and losses are published | [there](evals/README.md) |
| | two compilers agree on every program | there, byte for byte |
| | a service runs on it for months | squid-lang.org, itself written in Squid, is to be the first |
| | somebody from outside has reviewed the compiler and the runtime | missing |
| **It has a crowd** | packages by others, answers by others, years | missing, and takes what it takes |

Rust has nearly all of this, the last row above all. Where that matters, take Rust.

## Next, in this order

1. **Narrower than "files" and "network".** `!fs` is every file and `!net` every address, and that is where [our own trial](evals/supply/README.md) still loses. A program should be able to say which folders and which hosts, in `squid.toml` or after it
   has read its arguments, and the kernel should hold it to that.
2. **Arrays of fixed size**, `[i64; 4]`, inside a struct and not behind it. The one large loss in the last blind trial.
3. **Compatibility**: every program of the guide and the tests is kept with the version it was written for, and each new version has to compile them all.
4. **A debugger**: breakpoints, steps and variables by the names in the source.
5. **HTTP/2, and tasks that end together.**

Not planned: Windows, windows and buttons, graphics cards, a registry before there are packages.

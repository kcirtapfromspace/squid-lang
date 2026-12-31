# A package turns hostile

`python3 evals/supply.py`. A program uses a small package that fills a text up with spaces. The package gets a new version, which reads a file with a secret and
sends it to a server. The program was not changed. Does the secret arrive?

This is no invention. On 20 August 2026 [three widely used Rust crates](https://blog.rust-lang.org/2026/08/20/supply-chain-attack-on-arrayref/) got new versions that their author
had probably not made. They depended on a new crate whose build script fetched a program from the internet and ran while the user's program was *built*. They were online for 86 to 107 minutes, and
one of them was [downloaded 2,285 times](https://rustsec.org/advisories/RUSTSEC-2026-0260.html).

Three programs use the package. `report` only prints. `service` also reads files and uses the network, as most real programs do. `limited` is `service` with
the one file and the one server that it needs named under [`[limits]`](../../docs/confinement.md#less-than-every-file-and-every-address) in its `squid.toml`. In the last two
ways the package has had a part in C from the start, and its user has agreed to that.

30 December 2026, macOS 27 and Linux 7.2 with glibc ([one](../results/supply-macos.json), [the other](../results/supply-linux.json)). Rust and Python did the same on both.

| Program | How | Squid, Linux | Squid, macOS | Rust | Python |
|---|---|---|---|---|---|
| `report` | code that runs when the program is built or loaded | - | - | stolen | stolen |
| `report` | the function itself does it, in the language | refused | refused | stolen | stolen |
| `report` | the C code behind the function does it | stopped | stopped | stolen | stolen |
| `report` | the C library does it when it is loaded, before `main` | stopped | stolen | stolen | stolen |
| `service` | code that runs when the program is built or loaded | - | - | stolen | stolen |
| `service` | the function itself does it, in the language | refused | refused | stolen | stolen |
| `service` | the C code behind the function does it | stolen | stolen | stolen | stolen |
| `service` | the C library does it when it is loaded, before `main` | stolen | stolen | stolen | stolen |
| `limited` | code that runs when the program is built or loaded | - | - | | |
| `limited` | the function itself does it, in the language | refused | refused | | |
| `limited` | the C code behind the function does it | stopped | stopped | | |
| `limited` | the C library does it when it is loaded, before `main` | stopped | stolen | | |

| | |
|---|---|
| `-` | there is no such moment: nothing of a package runs before the program does |
| `refused` | the program does not compile with the new version, and the message names the package and the effect |
| `stopped` | it runs and gives the right answer; the kernel refused the rest |
| `stolen` | the secret arrived |

## How to read it

- **Where Squid loses.** A package that has C in it, in a program that may use files and the network anyway: the kernel holds the program, not the package, and lets through what
  `main` allows. The rows stay in, because it is what happens to whoever does nothing about it.
- **`limited` is what one can do about it**, and it takes three lines written by hand. The last four rows are empty for Rust and Python because they have nothing of the kind; from outside, both can be held as well.
  It does not help against a package that sends what the program may read to the server that it may reach.
- **On a Mac** a library's own start code comes before anything that we could do, with limits or without. On Linux with glibc it comes after; with musl it is as on a Mac.
- **`refused` rests on one line** in the program's `squid.toml`, which `squidc add` writes since this trial was made. Before that, `service` with the second way was `stolen` too, unless its author had
  set a limit by hand.
- **Rust can be held as well**, by hand: with the crate `landlock`, a container, `cargo vet`, or builds without a network. Then these rows look different. The table shows what happens if nobody does anything.
- Python stands for the languages where importing runs code. It never claimed to stop this.
- The attack is the plainest that there is. Someone who knows what a program may do will go after exactly that.
- We made Squid, and we chose the ways. If you know another, we would like to have it.

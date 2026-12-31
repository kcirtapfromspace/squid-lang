# Held to its signature

A signature says what a function can do, and the compiler checks it. But a program also contains things that the compiler
never sees: libcurl, libsqlite3, a driver that somebody wrapped with `extern fn`. And a compiler can have a fault. So before the first line of a
program runs, it gives up everything that its `main` does not mention. The kernel sees to that, for every thread and for C code too, and
nothing in the program can take it back.

```squid
fn main() !io {
    print("no network, no files, no other programs")
}
```

There is nothing to switch on. To see it, set `SQUID_CONFINED`:

```
$ squidc build hello.sq && SQUID_CONFINED=1 build/hello
confined: no other programs; no network; no files
no network, no files, no other programs
```

## What `main` decides

| `main` does not say | Then nothing in the program can |
|---|---|
| `!net` | open a connection or a socket, look up a name, accept anybody |
| `!fs`, `!db` | read, write, create, move or delete a file, except as listed below |
| `!proc` | start another program, send a signal to one |

`!proc` also stands for signals and for `proc.exit`. So if `main` says it, the compiler looks at what is in the program: if nothing
there can start another one, that stays forbidden. If something can, **nothing is held**: the other
program would inherit the limits, and nobody could tell from its signature why it fails. C code counts as able to start programs if its `extern fn` says `!proc`.

Whatever `main` says, a program that is held cannot use `io_uring`, trace other processes or read their memory, mount, make new
namespaces, load anything into the kernel, or type into the terminal it was started from.

On Linux, the kernel can refuse signals to others from version 6.12 on.

`!alloc`, `!env`, `!panic`, `!io`, `!time`, `!rand`, `!thread` and `!ffi` are matters of the compiler alone. A program without `!time` whose C code asks for the
time gets it, and C code can always read the environment. So can another program that yours starts: it inherits all variables, and `Command.env` only adds to them or replaces those that it names. And `!ffi` gives C nothing: a wrapper for a library that reads files has to say `!fs` as well, or it will not work.

## Less than every file

`!fs` is every file. A program that needs two folders can say so in its `squid.toml`:

```toml
[package]
name = "till"

[limits]
read = ["fares.txt", "/etc/till"]
write = ["receipts"]
```

What only the arguments tell is limited once they are read:

```squid run
import "std/env"
import "std/limits"

fn main() !alloc !env !fs !io -> Result(unit) {
    limits.files(env.args(), [])?
    print("from here on, only what the arguments name can be read")
    .ok
}
```

A name is a file, or a folder with all that is in it. Names without a `/` in front count from the folder in which the program is started. If one of
`read` and `write` is there, the other is empty when it is missing; `["/"]` is everything. `write` alone does not let the program read what it wrote.
Where both ways are used, what both allow is left. Neither can be taken back, by nobody in the program, nor by the programs that it starts.

| | `[limits]` in `squid.toml` | `limits.files` |
|---|---|---|
| Holds from | the start: with glibc before the libraries run their own start code, with musl and on a Mac after that | its return, for every thread, also those that were there before |
| Something named is not there | the program does not start | an error, and nothing has changed |
| The kernel cannot hold it | the program does not start, `--confined` or not | an error, and nothing has changed |
| What was open before | does not exist | stays open |
| Programs that it may start | are held to the same | are held to the same if they are started later |

What a limit on files covers: to read, list, write, make, move, link, cut and delete, by whatever name, over symbolic links and `..` too. If `write` is not everything, then also to change
modes, owners, times and attributes; on Linux nobody in the program can do that any more, not even in the folders to write. A socket with a path counts as a file to write.
What it does not cover:

- What is listed under [what it can still read](#what-it-can-still-read) stays readable. On a Mac also the names in the working folder, without which `getcwd` fails.
- Whether a file exists, how large it is and whom it belongs to can be seen everywhere.
- A name stands for what it was at the start. If a file is replaced by another, as `fs.write_atomic` and most editors do it, the limit stays with the old one: name the folder. That also
  gives SQLite room for its journal.
- To start a program is to read it. Those in `/usr`, `/bin` and `/sbin` can be started, others have to be named under `read`.
- Whoever may write everywhere can leave something for another program to run.

Linux needs Landlock for this (5.13 or later, not switched off). `limits.files` needs Linux 5.19; before 7.0, call it before the first thread is started, or it gives an error. Before 6.2, nobody in the program
can cut a file by its name, and before 7.1 it cannot use a socket with a path at all.

## What it can still read

A program without `!fs` needs a few files to work at all: its own, those in `/usr` and `/lib`, certificates, how names are looked up (`/etc/hosts`,
`/etc/resolv.conf` and their like), what the kernel says about the machine and about this process, `/dev/null`, `/dev/tty` and `/dev/urandom`; on a Mac, `/System`,
`/Library` and `/opt/homebrew`. With `!net` also what `SSL_CERT_FILE`, `SSL_CERT_DIR` and `CURL_CA_BUNDLE` name. The list is in
[`confine.c`](../compiler/lib/runtime/confine.c). Homes, `/tmp`, `/var`, `/home` and mounted secrets are not on it. That a file exists, and how large it is, can still be seen.

## How, and where not

- **Linux**: a seccomp filter and Landlock. It starts before the libraries that a program is linked with run their own start code; with musl, after that.
  The filter names what is forbidden, and refuses every system call that is newer than itself. On a kernel without Landlock (before 5.13, or switched off) the program can
  read files, but not write them.
- **macOS**: the system's sandbox. It needs about 4 ms, more than twice what an empty program takes, so there only programs that contain something the
  compiler has not checked are held: C, a `trusted fn`, or a library that is linked. `--confined` holds every one, and so does `squidc run`. Code that a library runs when it is loaded comes first and is free.
- **Not held**, to limits neither: `squidc test`, `--sanitize` and `squidc profile`, a program that already runs inside of a sandbox on a Mac, 32-bit systems, WebAssembly (which has its own walls).

`squidc build --confined` makes a program that stops with a message where it cannot be held, and also if it may start others. Without it, such a program runs as any other
would; `SQUID_CONFINED=1` says why. `--unconfined` leaves it all out.

## What it does not do

- **It holds the program, not the package.** If `main` says `!net` and `!fs`, C code in any package has both. In Squid code the compiler keeps each package to
  what `squid.toml` allows it, and `squidc add` writes that down when a package is added.
- **`!net` is every address.**
- What the program was given at its start, such as an open file or a socket as standard input, stays usable.
- It is a second wall. The first is that there is no such code in the program.

## What it costs

Medians on an Apple M5 Max, 30 December 2026; Linux in a virtual machine with six cores. The same program was built with and without, and both ran in turns.

| | Held | Not held |
|---|---|---|
| Linux: start a program that prints one line | 0.33 ms | 0.17 ms |
| macOS: the same (held there only with `--confined`) | 6.5 ms | 2.3 ms |
| Linux: a web server, requests a second | 206,000 | 202,000 |
| Linux: one that looks at a file for each request | 198,000 | 196,000 |
| macOS: a web server | 205,000 | 203,000 |
| macOS: one that looks at a file for each request | 186,000 | 187,000 |

So it costs a moment at the start. In the servers, the difference is smaller than that between two runs of the same one.

## How it is tested

`tests/confine.py` links a [hostile library](../tests/confine/hostile.c) that tries 16 things, once when it is loaded and once later, from programs with four different signatures. Each
attempt is also made with nothing held, because one that never works proves nothing. [Another](../tests/confine/escape.c) does the same with 31 ways around the limits on files. [`evals/supply`](../evals/supply/README.md) asks the larger question: a package turns
hostile, what gets out?

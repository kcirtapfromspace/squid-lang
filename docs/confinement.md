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
namespaces, load anything into the kernel, or type into the terminal it was started from. On a Mac it cannot reach the keyboard, the mouse and other devices either, and [the graphics card](#the-graphics-card) only if its `squid.toml` says so.
(In 0.2.0, C code on a Mac could still type, mount and reach the keyboard: the profile for the Mac begins with "everything" and did not take these away. That is mended since 0.2.1.)

On Linux, the kernel can refuse signals to others from version 6.12 on.

`!alloc`, `!env`, `!panic`, `!io`, `!time`, `!rand`, `!thread` and `!ffi` are matters of the compiler alone. A program without `!time` whose C code asks for the
time gets it, and C code can always read the environment. So can another program that yours starts: it inherits all variables, and `Command.env` only adds to them or replaces those that it names. And `!ffi` gives C nothing: a wrapper for a library that reads files has to say `!fs` as well, or it will not work.

## Less than every file and every address

`!fs` is every file and `!net` every address. A program that needs two folders and one server can say so in its `squid.toml`:

```toml
[package]
name = "till"

[limits]
read = ["fares.txt", "/etc/till"]
write = ["receipts"]
listen = [8080]
connect = ["bank.example:443"]
```

What only the arguments tell is limited once they are read:

```squid run
import "std/env"
import "std/limits"

fn main() !alloc !env !fs !io !net -> Result(unit) {
    limits.files(env.args(), [])?
    limits.network([], ["bank.example:443"])?
    print("from here on, only what the arguments name can be read, and one server reached")
    .ok
}
```

| | |
|---|---|
| `read`, `write` | files, or folders with all that is in them. Without a `/` in front they count from the working folder, at the start or at the call. `["/"]` is everything |
| `listen` | ports. 0 is any that is free; `["*"]`, in `squid.toml`, every one |
| `connect` | hosts with a port: `"bank.example:443"`, `"127.0.0.1:5432"`, `"[::1]:5432"`; `"*:443"` is that port of every host, `"*"` everything |

`read` and `write` belong together, and so do `listen` and `connect`: if one of the two is there, the other is empty when it is missing. `write` alone does not let the program read what it wrote.
Where both ways are used, what both allow is left. Nobody in the program can take that back, nor can a program that it starts.

| | `[limits]` in `squid.toml` | `std/limits` |
|---|---|---|
| Holds from | the start: with glibc before the libraries run their own start code, with musl and on a Mac after that | its return, for every thread, also those that were there before |
| Something is written wrongly | the program is not built | an error, and nothing has changed |
| A file or folder is not there | the program does not start | an error, and nothing has changed |
| The kernel cannot hold it | the program does not start, `--confined` or not | an error, and nothing has changed |
| Half of it holds, and the rest cannot be taken back | the program does not start | the program stops, with a message |
| What was open before | what whoever starts the program hands it, such as its input, stays open | stays open |
| Programs that it may start | are held to the same | are held to the same if they are started later |

C code that runs before the call has until then everything that `main` says. It can also spoil the call. What has to hold in any case belongs into `squid.toml`.

### The graphics card

C code of the system can draw and calculate on the graphics card, and a card's driver is a large piece of the kernel. So on a Mac a program that is held gets no card, unless its `squid.toml` asks for it:

```toml
[limits]
graphics = true
```

That opens the card of Apple's own chips (bare metal or virtualised) to Metal, the memory that its pictures lie in, and the process of the system that compiles shaders. It opens no window, no other device and no file: compiled shaders are not kept from one
start to the next, and Metal says so on stderr. If the kernel cannot hold the program to the rest, it does not start. Of a Mac with an Intel chip nothing is promised; its cards have other names.

On Linux the setting changes nothing. There a card is a file in `/dev/dri`, and what `main` and `read` and `write` say about files counts for it too. That has not been tried with a card.

### Who holds what

| | Linux | macOS | Held by |
|---|---|---|---|
| `read`, `write` | Landlock, and seccomp for modes, owners, times and attributes | the sandbox | the kernel |
| No connection but those that the gate makes | seccomp | the sandbox | the kernel |
| `graphics`: no card without it | as any other file | the sandbox | the kernel |
| `listen`, `connect`: only the ports and hosts that are named | the gate | the gate | **our own code**, in another process |

No kernel knows the names of hosts. So a program with a limited network has a second process beside it, its **gate**. The gate compares the name with the list, looks it up, connects, and hands the open connection over.
The program itself cannot connect, listen or look up a name any more, and that is what the kernel holds. Which hosts the gate serves is decided by [300 lines of C](../compiler/lib/runtime/gate.c). It started before any
limit did, takes nothing from the program but a name and a port, and once a list that leaves less. It is held to the network itself, and ends with the program. If nothing at all is allowed, there is none. It never looks up a name that is not on the list, because the question for a name can carry a secret too.

### What a limit on files does not cover

- What is listed under [what it can still read](#what-it-can-still-read) stays readable. On a Mac also the names in the working folder, without which `getcwd` fails.
- Whether a file exists, how large it is and whom it belongs to can be seen everywhere, and on Linux also what its extended attributes say.
- A name stands for what it was at the start. If a file is replaced by another, as `fs.write_atomic` and most editors do it, the limit stays with the old one: name the folder. That also
  gives SQLite room for its journal.
- To start a program is to read it. Those in `/usr`, `/bin` and `/sbin` can be started, others have to be named under `read`.
- Whoever may write everywhere can leave something for another program to run.

If `write` is not everything, nobody in the program can change modes, owners, times and attributes on Linux, not even in the folders to write. A socket with a path counts as a file to write.

### What a limit on the network does not cover

- **A host that is named is open for everything.** Whoever may send to `api.example:443` can send a secret there, and if other people have accounts at the same host, also to them.
- A host is a name, not a person: who answers for the name in DNS, or can write to `/etc/hosts`, decides where the connection goes. TLS says who is there, as always.
- What is asked for by name has to be named by name. `"localhost:5432"` does not open `127.0.0.1`. A redirect to a host that is not named fails. To listen, a program names an address or `localhost`.
- It is TCP alone, and only through `std/net`, `std/http`, `std/ws` and `std/postgres`. **Other C code gets no connection**, and neither does a program that is started. On Linux, C code loses all but TCP already
  at the start of a program that calls `limits.network` later. A proxy that the environment names is not used, and sockets with a path are closed.
- **HTTP/3** is not there: it needs a UDP socket, and that can send to every address. A server with `http3: true` says so and does not start.
- **PostgreSQL on a Mac** is reached only at `localhost`, named in `squid.toml` as `"localhost:5432"`, and not in a program that calls `limits.network`. Its library opens its own connections, and `localhost` is the
  one host that the sandbox knows by name. Other C code can connect there too then. On Linux every host that is named works, up to 16 in one address of a database.
- On a Mac, a library that does much when it is loaded can break the gate, because the system does not allow every process to be doubled. Then there are no connections.

### Which kernels

Files need Linux 5.13 with Landlock switched on, `limits.files` Linux 5.19. Before 7.0, that has to be called while the program has only one thread, or it gives an error. Before 6.2, nobody in the program
can cut a file by its name, and before 7.1 it cannot use a socket with a path at all.

A limit on the network alone needs no Landlock. But without it, a program that may write every file can write into the memory of other programs of the same user through `/proc`, if the system allows that, and have those send something.
As an administrator with all rights it can do so with its gate as well.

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
  compiler has not checked are held: C, a `trusted fn`, or a library that is linked. `--confined` holds every one, and so do `squidc run` and `squidc debug`. Code that a library runs when it is loaded comes first and is free.
- **Not held**, to limits neither: `squidc test`, `--sanitize` and `squidc profile`, a program that already runs inside of a sandbox on a Mac, 32-bit systems, WebAssembly (which has its own walls).

`squidc build --confined` makes a program that stops with a message where it cannot be held, and also if it may start others. Without it, such a program runs as any other
would; `SQUID_CONFINED=1` says why. `--unconfined` leaves it all out.

## What it does not do

- **It holds the program, not the package.** If `main` says `!net` and `!fs`, C code in any package has both. In Squid code the compiler keeps each package to
  what `squid.toml` allows it, and `squidc add` writes that down when a package is added.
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

Limits cost more, because of the gate, and because on a Mac the sandbox is not used without them. An empty program that may use files and the network, median of 100 starts (macOS: 60), all in turns:

| | Linux | macOS |
|---|---|---|
| not held | 0.21 ms | 2.5 ms |
| held to its signature | 0.29 ms | 2.3 ms (not used) |
| `read` and `write` in `squid.toml` | 0.35 ms | 6.5 ms |
| `connect` in `squid.toml` | 0.46 ms | 7.5 ms |
| both | 0.53 ms | 7.9 ms |
| `limits.files` | 0.40 ms | 8.0 ms |
| `limits.network` | 0.65 ms | 7.9 ms |
| One connection to the same computer, directly | 0.034 ms | 0.034 ms |
| The same through the gate | 0.131 ms | 0.062 ms |

What then goes over a connection does not pass through the gate, and costs nothing more.

## How it is tested

`tests/confine.py` links a [hostile library](../tests/confine/hostile.c) that tries 16 things, once when it is loaded and once later, from programs with four different signatures. Each
attempt is also made with nothing held, because one that never works proves nothing. [Another](../tests/confine/escape.c) does the same with 31 ways around a limit on files, and [a third](../tests/confine/reach.c)
with 15 around one on the network: before `main`, after it, from a thread that is older than the limit, and from programs that may start others. [`evals/supply`](../evals/supply/README.md) asks the larger question: a package turns
hostile, what gets out?

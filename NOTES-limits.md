# Limits: folders, ports, hosts

Notes for the design log. What users read is in `docs/confinement.md`.

## Design, round 1

The question: `!fs` is every file and `!net` every address. How does a program get less, held by the kernel?

1. **`[limits]` in the program's `squid.toml`**: `read`, `write` (files or folders), `listen` (ports), `connect` (`"host:port"`, `"*:443"`, `"*"`).
   `read` and `write` belong together, and so do `listen` and `connect`: if one of a pair is there, the other is empty when it is missing. What is
   written wrongly is an error of the build; what is not there on the machine stops the start.
2. **`std/limits`**, once the arguments are read: `limits.files(read, write)`, `limits.network(listen, connect)`. Each works once and only takes away. Together with
   squid.toml, what both allow is left.
3. If the kernel cannot hold what `[limits]` says, the program does not start, with or without `--confined`. Somebody who writes a limit down counts on it. The call gives
   an error instead, and the program decides. Where something was already given up and the rest fails, the program stops: a half is what nobody asked for.
4. **Linux, files**: a Landlock layer. seccomp refuses what Landlock does not see (modes, owners, times, attributes). Later calls use a second layer, for all
   threads (Landlock 8), or for the only one.
5. **macOS, files**: rules in the one profile that a process can have. A second `sandbox_init` is refused, so the later call works by *extensions*: the profile allows
   files only to whoever holds one; the program begins with a wide one and gives it back. Narrow ones for named folders are made by the *gate*.
6. **The gate**: a small second process, started before the program gives anything up. It makes those extensions, once; and it opens connections (steps 2 and 3).
   Hosts have no other way: neither kernel knows names.
7. The limits travel to the runner in the policy pipe, never in the image.
8. A program that may start others is held to its limits and to nothing else; what it starts inherits them.

## What Codex said to it, and what became of it

Taken:
- State exactly when a later call is complete, and for whom: when it returns, for every thread, also those that were there before. Tested with one.
- Say what a partial failure does: everything is checked first; after the first step that cannot be undone, a failure stops the program.
- Keep the promise at the start and the promise of the later call apart in the documents, with the exception for code that a library runs when it is loaded (musl, macOS).
- Define a host as a name in DNS, not as an address and not as somebody proven by TLS; a folder as the folder itself, not its name.
- Publish what stays readable next to the limits. Say that `write` does not let a program read.
- Tests: missing and empty and everything are three things; both orders; children before and after; old Landlock versions; glibc, musl, macOS.

Refused:
- To leave the later call out of the first release. Arguments are what most tools are limited by; the task asks for it.
- To fork once instead of twice. With one, a library that waits for any child finds one it never started. The second costs 0.3 ms at the start.

## What was measured or tried before building

macOS 27.0.1:
- A second `sandbox_init`: "Operation not permitted". An identical one returns 0 and changes nothing.
- Extensions of a made-up class work with `(allow … (extension "class"))`. They have to be made before `sandbox_init` and consumed after it. Released, they are gone for all threads and
  for programs started later. Their text works again for whoever kept it, so it is wiped.
- `sandbox_extension_issue_file_to_process` makes one for a folder that only one process can use, from another process.
- `getcwd` opens the working folder. Without the right to read it, SQLite cannot open anything. So the names in the working folder can be seen.
- Under `(deny network*)`, sockets from another process work.

Linux (7.2, Landlock 10):
- Landlock without its flag for all threads binds one thread. With musl, a library's thread from before `main` was free: this was so before the limits, for programs without `!fs` too.
  Fixed for both; on kernels before Landlock 8 such a program is told that it cannot be held.
- To start a program is to read it: `/bin` and `/sbin` are readable for programs that may start others.

## Ports and hosts

How it was built, as far as it is not in `docs/internals.md`:

- The kernel's part is only this: no `connect`, `bind`, `listen`, no datagrams, no sockets with a path. Landlock's rules for ports (ABI 4) would have added nothing: a port without a host is no limit worth
  much, and what is allowed is opened by the gate. So a limit on the network needs seccomp alone.
- Every wish goes over its own pair of sockets, so that one slow host does not hold up other threads. Both sides keep their copy of a descriptor until the other has it: macOS can lose one in
  flight if the sender closes first.
- What the gate hands over is a connected socket, and Linux lets one connect it again. So `connect` is refused for those too, and so is the flag for opening while sending.
- A host is compared as text (or as a number), before the lookup. To compare addresses afterwards would let any name through that points at an allowed address, and refuse hosts whose addresses change.
- A program with `limits.network` has only TCP from the start on Linux, since nothing takes an open socket for datagrams back.
- libpq opens its own connections and cannot be given one. On Linux the program's `connect` stands before that of the C library; it recognises the stand-in addresses that we gave libpq, and asks the gate.
  On a Mac the names of a library are bound to the library that they come from, so this does not work; there `localhost` is a rule of the sandbox.

Found by the tests, and mended:

- A pooled HTTP connection from before `limits.network` was used again after it. Now the pool starts over.
- `socketpair` for datagrams gives an end that can write to any socket with a path. It is refused where those are closed.
- `trustd` on a Mac fetches what a certificate names, for whoever asks. Only programs with `!net` reach it now.
- A rule for `localhost` cannot be taken back. So a program that calls `limits.network` does not get it. Found while writing it down; the test failed before the repair.
- The gate closed 65,536 descriptors one by one: `limits.network` took 11.5 ms on Linux and 16.9 on a Mac, now 0.65 and 7.9.

## The code, reviewed

Codex read it (30 December). It declined to look for ways around the limits, so that part is my own reading of the code, plus the attempts in `tests/confine`. **Nobody else has looked for them.**

What I found:
- **To listen, the gate looked up any name**, and the question for `the-secret.somebody.example` goes to somebody. Now it takes an address or `localhost`. Attempt 16 in `reach.c`; it got through in seven places of the test before the repair.
- An empty line in a list from the program would have made the gate read far out of bounds, and end. Seen in the code, not tried.
- Without Landlock, an administrator's program could have opened the gate's memory in the moment before the gate forbade it. It does so from its first moment now. What remains is in the documents.

What Codex found, all taken:
- Whoever asked got no answer if the gate could not start another thread, and waited for ever.
- With 512 slow connections at once the gate did not notice that the program had ended. (`poll` without asking for input does not report it on a Mac; sending nothing does.)
- The time limit of an HTTP request did not cover the gate's lookup. Tested with a gate that is stopped.
- The second `fork` could fail unseen; two descriptors stayed open after a failure; two threads could get each other's message; the second of two calls at once was told "it holds" before it did.
- `read = [123]`, `"[abc]:443"` and `"127.1:443"` were taken for good.
- Four sentences in the documents promised too much.

A second round looked at the repairs. Taken: the time limit did not count the wait for room when very many ask at once; one descriptor still stayed open after a failure; a Mac's `inet_pton` took `01.2.3.4`, which `[limits]`
refuses; a very long time limit for PostgreSQL turned into none; a failed `build` left its new file behind; the test could stop another run's gate; three sentences in the documents.
From the third of these came a suspicion that was wrong: that the gate compares `0177.0.0.1` as one address and connects to another. macOS, glibc and musl each read it the same way in both functions, though not the same way as
each other. The gate now compares with the function that it connects with, so that nothing depends on it.

Refused: to leave out the include of `poll.h` in `gate.c` because `dial.c` has it. A name for the new file of `build` that cannot be taken already: it has the number of the process in it.

What does not hold, or not well:

- On a Mac, a library that starts Network.framework (or anything else that does not survive `fork`) from its start code makes the gate end at the first name that it looks up. Then there are no connections.
  The way out would be to start the program's own file again as the gate; then the libraries' start code would run inside the gate, which is worse.
- PostgreSQL on a Mac: `localhost` only.
- The code before `main` on musl and on a Mac, as everywhere in `docs/confinement.md`.

## By the way

`squidc build -o` of the compiler in Squid wrote into the old file. If that program still ran, a Mac killed both (10 of 10 times the new one, 9 the old one). The suite met it once, because a gate lives a moment longer
than its program. Now a new file takes the place of the old one, as with the compiler in Zig; `tests/cli.py` has it.

## To merge with `v1`

`v1` has tasks that can be stopped since this branch began. The conflicts are in `net.c`, `tls.c`, `tools/native_symbols.py` and the generated `native_version`:
- `net_open` keeps `if (!server && sq_stopping()) return ETIMEDOUT;` and then calls `sq_dial`. The loop over the addresses is in `dial.c` now and needs the same question before each of them, but not in the gate.
- `sq_gate_ask` in `gate.c` waits with `poll`. It has to wait in pieces of `sq_slice` and to look at `sq_stopping()`, or a stopped task waits for a slow host.
- In `tls_connect`, `tls_open` takes the place of `curl_easy_perform`, between `tls_gate` and `tls_gate_done`. The same for `tls_perform` in `http.c`.
- `native_version` and the symbols come new out of `tools/`.

## Sentences for other files

ROADMAP.md, under what is done: *A program can be held to certain folders, files, ports and hosts, in `squid.toml` or once its arguments are read. The kernel holds the files and refuses every connection of its own; which hosts are
reached is decided by a small process of ours beside it. A Mac does not hold the start code of a library, and reaches PostgreSQL only at `localhost`.*

CHANGELOG.md: *`[limits]` in `squid.toml` (`read`, `write`, `listen`, `connect`) and the module `std/limits`. If the kernel cannot hold a program to them, it does not start.* And: *On a Mac, a program without `!net` no longer reaches the service that checks
certificates.* And: *On Linux, a C library's thread from before `main` is held too with musl (kernel 7.0 or later).*

CHANGELOG.md, under what is mended: *On a Mac, building a program again while it runs no longer kills it.*

site/, safety page: *Less than every file: name the folders and hosts, and nothing in the program gets past them, not even its C code. On a Mac a library's own start code comes first.* The table of `evals/supply` has four more rows.

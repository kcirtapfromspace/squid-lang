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

# Programs for the terminal

Command-line tools read flags, streams and files, run other programs and exit with a status code. Squid puts those
pieces in small standard modules whose effects show what each part of a tool touches: `!io` for the terminal, `!fs` for
files, `!env` for arguments and environment variables, `!proc` for child processes and signals.

## Command-line arguments

`std/cli` parses switches, options with values and positional arguments. Give each `cli.Arg` a long name without dashes;
leave `value` empty for a boolean flag, or set `value` to a label such as `"COUNT"` for an option that takes an
argument. `--help` and `-h` are built in and set `args.help` to `true`, so you can print `parser.help()`.

```squid
import "std/cli"

fn main() !io !alloc -> Result(unit) {
    let parser = cli.Parser {
        usage: "tail [options] FILE"
        options: [
            cli.Arg { name: "lines", short: "n", value: "COUNT", help: "Lines to show" },
            cli.Arg { name: "quiet", short: "q", help: "Hide file headers" },
        ]
    }
    let args = parser.parse(["-n", "5", "--quiet", "server.log"])?
    let lines = args.options.get("lines") ?? "10"
    print("lines=${lines} quiet=${args.options.contains("quiet")} files=${args.positionals}")
    .ok
}
```

```output
lines=5 quiet=true files=["server.log"]
```

In a real tool, pass `env.args()` to `parser.parse`. Options accept `--lines 5`, `-n 5` and `--lines=5`. A bare `--`
ends option parsing and puts every word after it into `args.positionals`. Unknown options, repeated options and missing
values return an error.

## Reading standard input

`io.read_line` reads one line from standard input without its trailing `\n` or `\r\n`, replacing malformed UTF-8 with
U+FFFD, and returns `.none` at end of input. Putting it in a `while let` loop handles streams of any size without
loading the whole input into memory.

```squid
import "std/env"
import "std/io"
import "std/proc"

fn count_errors() !io !alloc {
    let n = 0
    while let .some(line) = io.read_line() {
        if line.starts_with("ERROR") { n += 1 }
    }
    print("${n} errors")
}

fn main() !io !env !proc !alloc -> Result(unit) {
    if env.args() == ["--stdin"] {
        count_errors()
        return .ok
    }
    let sample = "INFO boot\nERROR timeout\nERROR disk\n"
    let cmd = proc.Command { program: env.program(), args: ["--stdin"], input: sample }
    write(cmd.run()?.text())
    .ok
}
```

```output
2 errors
```

When the whole stream fits in memory, `io.read_all` reads it as text and `io.read_bytes` as `Vec(u8)`. `print` writes
to standard output with a newline, `write` without one, and `eprint` writes to standard error.

## When output arrives

A line that a program prints is sent at once. That holds for a terminal and just the same for a pipe or a file, so
`tail -f`, a supervisor such as systemd or Kubernetes, and a program that reads yours through a pipe see each line
when it is printed, not when a buffer fills or the program ends. `write` counts as a line here, so a question is there
before its answer is read.

Two programs can therefore talk through pipes, line for line. Here the program starts itself as a second one that
doubles each number it reads, and gives every answer back as the next question:

```squid
import "std/env"
import "std/io"
import "std/proc"

fn double() !io !alloc {
    while let .some(line) = io.read_line() {
        let n = line.to_i64() ?? 0
        print(n + n)
    }
}

fn main() !io !env !proc !alloc -> Result(unit) {
    if env.args() == ["--double"] {
        double()
        return .ok
    }
    let cmd = proc.Command { program: env.program(), args: ["--double"], input: "1\n", timeout: .some(30.0) }
    let out = cmd.dialogue(|line, mut next| {
        next = line + "\n"
        line.len() < 3
    })?
    write(out.text())
    .ok
}
```

```output
2
4
8
16
32
64
128
```

If `print` kept its line until a buffer was full, both would wait for each other for ever.

Sending each line by itself would make a program that prints millions of them many times slower, so there is a limit:
a hundred lines go out one by one, and one more for each hundredth of a second that passes. Lines beyond that gather,
as they do in C or Python, and are sent together

- with the next line that is within the limit, so about a hundredth of a second later if the program goes on printing,
- before the program waits: for `time.sleep`, standard input, the network, a lock, a channel, a thread, another
  program, a pipe with a name or a device, and while a server serves,
- when the program ends: at the end of `main`, by `proc.exit`, by a trap, and after a signal that it caught.

Three cases are left to you, and `io.flush()` is the answer to each. A program that prints more than a hundred lines
in one go and then calculates for a long time, without printing or waiting, keeps the last of them until it does. So
does one that then waits where Squid does not see it: inside a function of C that it calls, or in SQLite while another
program holds the database, which is five seconds at most. And `io.write_bytes` is for bytes, not lines: it gathers
until `io.flush()`, or until the program waits or ends. A program that a signal kills without having caught it loses
what it had gathered, which is little: it was printing faster than a hundred lines a second at that moment. The same
holds for a stack that is full, the one trap that comes as a signal.

Threads do not mix their lines: each `print` is whole, in a terminal, a pipe or a file.

## Files and paths

`std/path` works on path strings alone and never touches the disk, so its functions need no `!fs`. `std/fs` reads and
writes files, creates and walks directories, and returns structured `FsError` values whose `kind` tells missing files
apart from permission errors or invalid UTF-8.

```squid
import "std/fs"
import "std/path"

fn main() !io !fs !alloc -> Result(unit) {
    let dir = fs.temp_dir()?
    defer { let _ = fs.remove_all(dir) }
    let nested = path.join(dir, "reports/2026")
    fs.make_dir(nested)?
    let report = path.join(nested, "sales.csv")
    fs.write_text(report, "item,qty\nbolt,40\n")?
    let name = path.name(report)
    let ext = path.extension(report) ?? ""
    print("${name} (${ext}) files=${fs.walk(dir)?}")
    .ok
}
```

```output
sales.csv (csv) files=["reports/2026/sales.csv"]
```

`fs.make_dir` creates missing parent folders, `fs.list` returns sorted names in one directory, and `fs.walk` returns
sorted relative paths beneath it without following symlinks. For large files, `fs.open` returns a `File` handle with
`read` and `read_line` that closes itself when its last copy goes. When overwriting an important file, `fs.write_atomic`
writes and syncs a temporary file beside the target and renames it into place so a crash never leaves half a file.

## Running other programs and the environment

`proc.run(["git", "status"])` runs a program directly without a shell, so arguments never need shell quoting. For a
working directory, environment overrides, standard input or a timeout, fill out a `proc.Command` and call `run`.

```squid
import "std/env"
import "std/proc"

fn main() !io !env !proc !alloc -> Result(unit) {
    let cmd = proc.Command {
        program: "sh"
        args: ["-c", "printf '%s' \"$APP_MODE\""]
        cwd: .some("/")
        timeout: .some(5.0)
    }
    cmd.env["APP_MODE"] = "check"
    let out = cmd.run()?
    let has_path = env.get("PATH").is_some()
    print("mode=${out.text()} code=${out.code} path=${has_path}")
    .ok
}
```

```output
mode=check code=0 path=true
```

A nonzero exit code from a child is normal output in `Output.code`, not an error; a child killed by a signal reports
`128` plus the signal number. Only a missing program, an invalid argument or an expired `timeout` returns a `ProcError`.
`Command.attach` runs an interactive child on the current terminal and forwards signals; `proc.replace` replaces the
current process with another program.

`env.get` returns `Option(str)`, keeping an empty variable distinct from a missing one; `env.all`, `env.home`,
`env.cwd` and `env.program` read the rest. There is no `env.set`: changing the process environment would race with
readers in other threads and in C libraries, so overrides go into `Command.env` for each child instead.

## Exit codes

When `main` returns `Result(unit)`, `.ok` exits with status `0` and `.err(e)` prints `error: ${e}` and exits with
status `1`. To choose another exit code, call `proc.exit(code)`. It flushes output and terminates with the low eight
bits of `code`, skipping any pending `defer` blocks.

```squid
import "std/proc"

fn main() !io !proc !alloc {
    let port = 0
    if port <= 0 {
        eprint("error: port must be positive")
        proc.exit(2)
    }
    print("listening on ${port}")
}
```

```output
error: port must be positive
```

## Colours, tables and logs

`std/term` formats output for standard output. `term.color` wraps text in ANSI escape codes only when `io.is_terminal()`
is true and `NO_COLOR` is absent, so piped output stays plain text. `term.table` aligns columns using `term.width`,
which ignores escape sequences and counts wide characters as two columns.

```squid
import "std/term"

fn main() !io !env !alloc -> Result(unit) {
    let rows = [
        ["service", "status", "latency"],
        ["api", term.color("up", .green), "4 ms"],
        ["worker", term.color("slow", .yellow), "120 ms"],
    ]
    write(term.table(rows)?)
    .ok
}
```

```output
service  status  latency
api      up      4 ms
worker   slow    120 ms
```

`term.progress(done, total)` formats a twenty-column bar that updates in place on a terminal and emits only the final
line when redirected.

`std/log` writes timestamped UTC lines to standard error with `log.info`, `log.warn`, `log.error` and `log.debug`.

```squid
import "std/env"
import "std/log"
import "std/proc"

fn main() !io !time !env !proc !alloc -> Result(unit) {
    if env.args() == ["--log"] {
        log.info("worker started")
        log.warn("queue depth 80")
        return .ok
    }
    let out = proc.run([env.program(), "--log"])?
    for line in str.from_utf8_lossy(out.err).lines() {
        if let .some(parts) = line.split_once(" ") { print(parts.after) }
    }
    .ok
}
```

```output
INFO worker started
WARN queue depth 80
```

Each line starts with an ISO-8601 UTC timestamp such as `2026-12-30T09:10:00Z`, which is why every `std/log` function
carries `!time` along with `!io`.

## Stop signals

Long-running tools should finish their current unit of work on `SIGINT` or `SIGTERM` instead of stopping mid-write.
`proc.catch_stop` turns both signals into a sticky stop flag. `proc.stopping` checks the flag without waiting, and
`proc.wait_stop(seconds)` sleeps until either signal arrives or the time runs out.

```squid
import "std/proc"

fn main() !io !proc !alloc -> Result(unit) {
    if !proc.catch_stop() { return .err(error("cannot install stop handler")) }
    let _ = proc.run(["sh", "-c", "kill -TERM ${proc.pid()}"])?
    if proc.wait_stop(1.0) && proc.stopping() {
        print("stopped cleanly")
    }
    .ok
}
```

```output
stopped cleanly
```

Next: [web](11-web.md).

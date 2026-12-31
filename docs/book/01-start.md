# Getting started

Squid compiles to C and builds native binaries through a C compiler. One program, `squidc`, handles running,
testing, checking, formatting, docs and editor support.

## Installing squidc

On macOS or Linux:

```sh
curl -fsSL https://squid-lang.org/install.sh | sh
```

The script fetches the latest release, compares its checksum and puts `squidc` in `~/.local/bin`. `SQUID_BIN` names another
folder, `SQUID_VERSION=v0.2.0` another release. Up to 0.2.1 you also need a C compiler; from 0.0.3 on, the release after it,
the installer fetches one, for all but `--sanitize`, `squidc profile` and programs that link libraries of the system: `xcode-select --install` on a Mac,
`apt install clang` on Debian.

To build it yourself you need Zig 0.16 as well. Clone the branch `v1`, since `main` holds the first Squid, another language:

```sh
git clone -b v1 https://github.com/kcirtapfromspace/squid-lang
cd squid-lang
zig build --release -p ~/.local
```

Either way, run `squidc version` to check that the shell finds it. If it does not, add the
directory to your `PATH`, in the file your shell starts with:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

`squidc` does not need Zig for native programs. It calls the C compiler that came along, `cc` where there is none, or the one named in
`SQUID_CC`. Standard
library modules that wrap C libraries link them only when a program imports them: `std/http` needs `libcurl`,
`std/sqlite` needs `libsqlite3`, `std/gzip` needs `zlib`, and `std/postgres` needs `libpq`. Encrypted connections in
`std/net` use `libcurl` as well.

## Hello

Save a single file and run it directly with `squidc run`:

```squid
fn greet(place: str) !io !alloc {
    print("hello from ${place}")
}

fn main() !io !alloc {
    greet("squid")
}
```

```output
hello from squid
```

```sh
squidc run hello.sq
```

`squidc run` type-checks the file, makes machine code of it in memory and executes that. Up to 0.2.1, and still for a program that
needs C of its own, it goes by way of C instead: it compiles that into a cache directory, and running the same file again
reuses the binary.

Notice `!io !alloc` on both functions. Every Squid function declares what it can do outside plain computation: `!io`
covers terminal output such as `print`, and `!alloc` covers allocating memory such as building an interpolated string.

## Starting a project

For more than one file, `squidc new` creates a project directory:

```sh
squidc new hello
cd hello
squidc run
squidc test
```

The command writes four files: `squid.toml` for the package name and dependencies, `.gitignore` ignoring `/build/`,
`AGENTS.md` with short notes for tools, and `src/main.sq`:

```squid
fn greeting(name: str) !alloc -> str { "hello, ${name}" }

fn main() !io !alloc {
    print(greeting("world"))
}

test "greeting" {
    assert_eq(greeting("squid"), "hello, squid")
}
```

```output
hello, world
```

Inside a project folder, commands that take a path default to the project when no path is given. `squidc run` executes
`src/main.sq`. `squidc test` compiles and runs every `test` block in `src/` and `tests/`.

## Checking, fixing, formatting and docs

`squidc check` verifies types and effects without invoking the C compiler. Pass `--json` to print one JSON diagnostic
per line for scripts or editors. When a function omits an effect it uses, `check` tells you where the effect came from
and offers a fix:

```squid
// error
fn main() {
    let host = "127.0.0.1"
    let port = 8080
    print("${host}:${port}")
}
```

```output
main.sq:2:4: error: `main` uses !alloc !io but its signature does not say so [EFF_MISSING]
    2 | fn main() {
      |    ^^^^
      = `!alloc` comes from building a string (main.sq:5:11)
      = `!io` comes from `print` (main.sq:5:5)
      = `squidc fix` writes: !alloc !io
1 error
```

Run `squidc fix FILE` (or `squidc fix` in a project) to apply the compiler's suggested fixes in place. It repeats until
nothing fixable remains, so adding an effect to a helper also updates its callers.

`squidc fmt` formats `.sq` files in place in one fixed layout. Pass `--check` to exit with status 1 when any file would
change, without rewriting it.

`squidc doc` lists the standard library modules. Pass a module name such as `squidc doc std/path` to print its types and
functions, or add an item name to view one entry. `squidc doc ./file.sq` works on your own files, `squidc guide`
prints the language on one page, and `squidc guide threads` this book's chapter about threads.

```squid
import "std/path"

fn main() !io !alloc {
    let file = path.join("logs", "2026-12-30.csv")
    let ext = path.extension(file) ?? "none"
    print("${path.stem(file)} (${ext})")
}
```

```output
2026-12-30 (csv)
```

## Building a binary

`squidc run` and `squidc test` are made for fast turnaround, not for fast programs. `squidc build` lets the C compiler make an
optimised binary with `-O3` and writes it to `build/NAME` inside a project, or next to the source file for a standalone `.sq` file:

```sh
squidc build --release
squidc build src/main.sq -o logcheck
```

`squidc build` enables `-O3` by default, and accepts `--release` as well. Passing `--release` to `squidc run` or
`squidc test` also switches them to `-O3`.

## Reading arguments and a file

This program reads a log level from its command-line arguments, writes sample log lines to a temporary file, reads the
file back and prints the lines that match:

```squid
import "std/env"
import "std/fs"
import "std/path"

fn main() !io !fs !env !alloc -> Result(unit) {
    let level = env.args().first() ?? "WARN"
    let dir = fs.temp_dir()?
    defer { let _ = fs.remove_all(dir) }
    let file = path.join(dir, "events.log")
    let sample = [
        "INFO server started on port 8080",
        "WARN disk usage at 84 percent",
        "ERROR connection timed out",
        "WARN retry queue has 12 items",
    ]
    fs.write_text(file, sample.join("\n"))?
    let found = 0
    for line in fs.read_text(file)?.lines() {
        if line.starts_with(level) {
            print(line)
            found += 1
        }
    }
    print("${found} matching")
    .ok
}
```

```output
WARN disk usage at 84 percent
WARN retry queue has 12 items
2 matching
```

Program arguments go after `--` so `squidc` does not read them as its own flags:

```sh
squidc run events.sq -- ERROR
```

With `ERROR`, `env.args().first()` returns `.some("ERROR")` instead of `.none`, and the program prints the one error
line. `defer` removes the temporary directory when `main` exits, whether it succeeds or returns early on `?`.

## Editor support

`squidc lsp` starts a language server over standard input and output. It provides diagnostics as you type, completion,
hover signatures, go to definition and rename. Put `squidc` on your editor's `PATH` and open a `.sq` file.

For VS Code, the repository includes an extension under `editors/vscode`. Neovim 0.11+ and Helix need a few lines of
configuration pointing at `squidc lsp`, and Zed uses a small language extension. The `editors/README.md` file in the
repository has the exact snippets for each editor.

See [values](02-values.md).

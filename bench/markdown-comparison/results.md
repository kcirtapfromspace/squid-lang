# Phase 26 R3 Markdown Comparison Results

## Methodology

Captured at `2026-05-06T21:31:33.424531+00:00` on `Darwin 25.4.0` `arm64` (Apple M-series). Toolchains: clang `Apple clang version 21.0.0 (clang-2100.0.123.102)`, Zig `0.16.0`, Rust `rustc 1.94.1 (e408947bf 2026-03-25)`, Go `go version go1.26.2 darwin/arm64`, Python `Python 3.12.11`, Node `v25.9.0`.

`run.sh` uses Python `time.monotonic_ns()` timing, 3 warmups, and 30 measured E2E runs. Throughput uses 3 warmups and 5 measured runs against generated `big.md`, which is `full.md` repeated 100 times. MB/s is bytes in divided by median seconds and `1024 * 1024`. Timings are reported in milliseconds; 1ms median differences are not significant, and ordering claims should use at least a 5ms threshold.

Project-clean build commands match the Phase 26 contract. They remove only per-project generated artifacts: Squid emitted binaries in `examples/markdown/bin`, C++ `bin/`, Zig `zig-out` and local `.zig-cache`, Rust `target/`, Go `bin/markdown-go`, Python `__pycache__`, TypeScript `dist/`, and asm `bin/`. Compiler/tool caches are not cleared, including LLVM/toolchain caches, cargo registry/cache, Zig global or stdlib cache, Go module/build cache, npm cache, and installed runtimes. A truly cold run would require rebuilding or isolating the toolchains themselves, which is out of scope.

Squid interp reports build `0` and runs the already-built `zig-out/bin/squidc-markdown-tests run examples/markdown/main.sq`; `run.sh` now exits `2` with ``run `zig build` first`` if the required Squid binaries are missing. RSS first attempts `/usr/bin/time -l`; this sandbox blocks its `sysctl kern.clockrate` call, so the harness records a `resource.getrusage(RUSAGE_CHILDREN).ru_maxrss` fallback in the same bytes-to-MiB normalization. Tokens are a rough LLM proxy: total source bytes divided by 4, not tokenizer output.

Throughput correctness is checked once per port after timing. Squid C-emit's `big.actual.html` becomes generated reference `big.html`, and every other available `MARKDOWN_BIG` output is byte-diffed against it. TypeScript note: the requested `npx tsc -p .` command timed out because local `node_modules` is absent in this sandbox, so the harness used cached npm packages under `${HOME}/.npm`; the project-clean build number includes that 20s `npx` attempt.

## Headline Table

| Port | LOC | Files | Project-clean build s | E2E ms median ± sd | Big MB/s | Big correct | RSS MB | Size bytes | Tokens | Deps | Unsafe/manual surface | A1 | A2 | A3 | A4 | A5 | A6 | A7 | Score | Correct |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Squid interp | 386 | 4 | 0.000 | 31.09 ± 0.70 | 0.29 | pass | 3.52 | N/A | 2876 | squidc-markdown-tests interpreter runner | Explicit allocator and defer calls; interpreter/runtime own execution details. | 2 | 2 | 2 | 2 | 2 | 1 | 2 | 13 | P/P/P |
| Squid C emit | 386 | 4 | 0.269 | 29.18 ± 1.11 | 1.06 | pass | 7.17 | 73648 | 2876 | single native binary linked with squid_runtime.c | Squid source is allocator-visible; emitted C/runtime contains manual memory machinery. | 2 | 2 | 2 | 2 | 2 | 1 | 2 | 13 | P/P/P |
| C++17 | 534 | 7 | 1.588 | 27.95 ± 0.65 | 1.53 | pass | 1.56 | 61872 | 3402 | libc++/standard library | Manual byte indexing plus std::string/std::vector ownership; no raw new/delete in converter. | 2 | 2 | 1 | 1 | 1 | 2 | 1 | 10 | P/P/P |
| Zig | 418 | 4 | 10.104 | 30.90 ± 1.15 | 1.52 | pass | 1.73 | 399168 | 3172 | single native binary | Allocator ownership is explicit; arena temporaries and caller-owned rendered buffer. | 2 | 2 | 2 | 2 | 2 | 2 | 2 | 14 | P/P/P |
| Rust | 363 | 4 | 0.391 | 28.53 ± 1.73 | 1.54 | pass | 1.64 | 424704 | 2341 | single native binary | No unsafe blocks observed; ownership enforced by Rust. | 2 | 2 | 2 | 2 | 2 | 2 | 2 | 14 | P/P/P |
| Go | 433 | 4 | 0.207 | 28.96 ± 0.80 | 1.49 | pass | 4.23 | 2267682 | 2172 | Go runtime in native binary | GC-managed slices/strings; byte indexing is bounds-checked. | 2 | 2 | 1 | 1 | 1 | 1 | 1 | 9 | P/P/P |
| Python | 376 | 4 | 0.068 | 54.86 ± 1.41 | 0.64 | pass | 18.69 | 9724 | 2431 | python3 standard library | GC-managed bytes/list objects; no manual memory management. | 2 | 0 | 1 | 0 | 1 | 1 | 1 | 6 | P/P/P |
| TypeScript | 456 | 4 | 21.226 | 94.48 ± 2.98 | 0.44 | pass | 47.58 | 10785 | 2702 | node runtime; compiled JS in dist | GC-managed Buffer slices; byte indexing is explicit but runtime-checked. | 2 | 2 | 1 | 1 | 1 | 1 | 1 | 9 | P/P/P |
| aarch64 asm appendix | 1077 | 1 | 0.108 | 27.86 ± 1.38 | N/A | not_available | 1.59 | 54416 | 5584 | macOS libc | Manual registers, fixed buffers, libc calls, and explicit branch error paths. | - | - | - | - | - | - | - | B 6/8 | P/P/P |

Correctness shorthand: `H/F/E` means hello, full, edge; `P` is pass. `Big correct` is the post-throughput byte diff against Squid C-emit's generated `big.html` reference.

## Correctness Table

| Port | hello | full | edge | big |
| --- | --- | --- | --- | --- |
| Squid interp | pass | pass | pass | pass |
| Squid C emit | pass | pass | pass | pass |
| C++17 | pass | pass | pass | pass |
| Zig | pass | pass | pass | pass |
| Rust | pass | pass | pass | pass |
| Go | pass | pass | pass | pass |
| Python | pass | pass | pass | pass |
| TypeScript | pass | pass | pass | pass |
| aarch64 asm appendix | pass | pass | pass | not_available |

## Per-Port Commentary

### Squid interp
Squid interp has the strongest signature surface among the original source rows: `convert(src: str) !alloc -> str` and `main() !fs !alloc -> i64` make allocation and I/O impossible to miss. The runner now uses the already-built markdown test binary rather than the debug CLI path, so allocator leak tracing does not contaminate timing.
The weak point is not E2E startup, where it stays near the native ports on this tiny fixture set, but big-file throughput. The current exemplar is concat-heavy and allocator-heavy, so the effect visibility win does not translate into raw throughput.

### Squid C emit
The C-emitted Squid row keeps the same Squid source score but removes interpreter dispatch from the measured binary. It passes the corpus and lands close to native C++/Rust/Zig/Go on small E2E startup.
On `big.md`, it is faster than Squid interp but behind the hand-written native ports. The emitted C/runtime path is useful for deployment comparison, but the source-level allocation pattern still matters.

### C++17
The C++ port is idiomatic small-system C++: `std::string_view` for borrowed input, `std::string`/`std::vector` for ownership, and RAII around file streams. Its E2E and throughput numbers are among the best in this run.
The main visibility gap is failure typing. `FileError` is clear once read, but C++ signatures do not declare that `read_file` and `write_file` throw.

### Zig
Zig scores highest on the rubric because allocator, error union, `try`, `const`/`var`, and slice ownership are all present in the local syntax. The conversion API is explicit: `convert(allocator, src) ![]u8`.
The project-clean build is the slowest native build here because the harness deletes `zig-out` and the port-local `.zig-cache` before ReleaseFast build timing. Runtime throughput is still near the top.

### Rust
Rust also scores highest: ownership, borrowing, `mut`, enums, and `io::Result` make the control and failure model visible without much commentary. The byte-oriented `Vec<u8>` implementation stays close to the locked fixture contract.
It has good throughput and a moderate binary size. The code is slightly more copy-heavy than it could be, but the compiler-enforced ownership model keeps the safety story strong.

### Go
Go is one of the fastest project-clean builds and the source is compact. The standard library makes the fixture driver simple, and the native binary performs well on big input.
Its rubric score is lower because the driver collapses I/O errors into integer status codes and mutability/lifetime are mostly conventions around slices and the GC.

### Python
Python has clean byte-mode code and useful type hints, and it passes all fixtures after pinning the harness to the workspace Python. The implementation is straightforward to read for humans.
The dynamic type hints are not enforced by `py_compile`, allocation is hidden behind bytes concatenation, and runtime/throughput are behind native ports. The small script surface is the main win.

### TypeScript
TypeScript exposes a good block model with interfaces and strict signatures, then runs byte-oriented Buffer code under Node. It passes the byte-equal corpus and keeps generated JS small.
This sandbox penalizes its project-clean build because `npx tsc -p .` cannot resolve local dependencies and times out before the cached compiler fallback. Node startup and Buffer concatenation also make it the slowest E2E row.

### aarch64 asm appendix
The asm appendix is intentionally not a headline language row. It proves the fixture contract can be met at the AArch64/libc boundary with explicit fixed buffers and branch-level status handling.
It is large for the subset, has no `MARKDOWN_BIG` mode, and needs comments to explain register and buffer discipline. Its value is as a low-level appendix, not an LLM-friendliness contender.

## Side-by-Side `convert(src)` Snippets

### Squid interp
```squid
fn convert(src: str) !alloc -> str {
    let a = c_allocator()
    let tokens = lex(a, src)
    let blocks = parse_tokens(a, tokens)
    let html = render_blocks(a, blocks)
    vec_free(blocks)
    vec_free(tokens)
    return html
}
```

### Squid C emit
```squid
// Same Squid source as squid-interp; emitted to C, then linked native.
fn convert(src: str) !alloc -> str { ... }
```

### C++17
```cpp
std::string convert(std::string_view src) {
    const std::vector<std::string> tokens = lex(src);
    const std::vector<Block> blocks = parse_tokens(tokens);
    return render_blocks(blocks);
}
```

### Zig
```zig
pub fn convert(allocator: Allocator, src: []const u8) ![]u8 {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const tokens = try lexer.lex(arena_state.allocator(), src);
    const blocks = try parser.parseTokens(arena_state.allocator(), tokens);
    return renderBlocks(allocator, blocks);
}
```

### Rust
```rust
pub fn convert(src: &[u8]) -> Vec<u8> {
    let tokens = lex(src);
    let blocks = parse_tokens(&tokens);
    render_blocks(&blocks)
}
```

### Go
```go
func convert(src []byte) []byte {
    tokens := lex(src)
    blocks := parseTokens(tokens)
    return renderBlocks(blocks)
}
```

### Python
```python
def convert(src: bytes) -> bytes:
    tokens = lex(src)
    blocks = parse_tokens(tokens)
    return render_blocks(blocks)
```

### TypeScript
```ts
export function convert(src: Buffer): Buffer {
  const tokens = lex(src);
  const blocks = parseTokens(tokens);
  return renderBlocks(blocks);
}
```

### aarch64 asm appendix
```asm
// convert reads g_in_buf/g_in_len and writes rendered HTML to g_out_buf.
convert:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    ...
```

## Side-by-Side Missing-Input Handling

### Squid interp
```squid
return match read_file(a, input) {
    Result.ok(src) => { ... },
    Result.err(_) => 1,
}
```

### Squid C emit
```squid
// Same Result.err(_) => 1 source path before C emission.
```

### C++17
```cpp
std::ifstream in(path, std::ios::binary);
if (!in) { throw FileError(1, "failed to open input: " + path); }
```

### Zig
```zig
convertFile(io, allocator, fixture.input, fixture.output) catch |err| switch (err) {
    error.FileNotFound => return convertFile(io, allocator, fixture.alt_input, fixture.alt_output),
    else => return err,
};
```

### Rust
```rust
fn convert_file(input: &str, output: &str) -> io::Result<()> {
    let src = fs::read(input)?;
    fs::write(output, convert(&src))
}
```

### Go
```go
src, err := os.ReadFile(resolveFixturePath(input))
if err != nil { return 1 }
```

### Python
```python
try:
    src = src_file.read()
except OSError:
    return 1
```

### TypeScript
```ts
try { src = fs.readFileSync(resolveFixturePath(input)); }
catch { return 1; }
```

### aarch64 asm appendix
```asm
bl _open
sxtw x23, w0
cmp x23, #0
b.lt process_input_fail
```

## Memory Model Commentary

- **Squid interp:** Allocator use and cleanup are explicit in source; the interpreter runner owns execution.
- **Squid C emit:** Same allocator-visible source, but emitted C/runtime adds a manual-memory deployment layer.
- **C++17:** RAII owns strings/vectors, with allocation mostly implicit inside standard containers.
- **Zig:** Allocator parameters and arenas make ownership/lifetime decisions visible at call sites.
- **Rust:** Ownership and borrowing are enforced; no unsafe blocks were observed in the port.
- **Go:** GC-managed slices and buffers keep code short, with lifetime mostly implicit.
- **Python:** GC-managed bytes/list objects hide allocation and lifetime from signatures.
- **TypeScript:** Node Buffers and arrays are GC-managed; Buffer slices make byte sharing somewhat visible.
- **aarch64 asm appendix:** Everything is manual: fixed malloc buffers, global state, explicit frees, and branch-based status codes.

## Bias

### Tilts Toward Squid
- The Markdown subset began as the Squid exemplar, so the shape naturally rewards Squid’s decomposition.
- Byte-oriented strings and hardcoded fixture drivers fit Squid’s current runtime model.
- The rubric explicitly values effects and allocator visibility, which are Squid design goals.

### Tilts Against Squid
- Mature standard libraries give C++/Rust/Go/Zig/Python/Node easier file I/O and string/buffer utilities.
- The current Squid exemplar is concat-heavy and allocator-heavy, which hurts big-file throughput.
- Squid still needs an interpreter or emitted runtime path, while most other rows are normal single-language builds.

### Tilts Against Python/TypeScript
- Process startup E2E strongly favors native binaries; Node and Python pay roughly 30-40ms before user code runs on this fixture-sized workload.
- TypeScript specifically is penalized by this sandbox's unusual dependency/cache situation: npm install is blocked, so the harness uses a cached compiler and cached Node types. A healthy local install would likely have about a 1-2s project-clean build here, not 21s.

## Headline Observations
- Squid wins on source-level visibility: effects, allocator use, and file failures are obvious in signatures and call sites.
- Zig and Rust tie or beat Squid on the manual rubric while also delivering much better big-file throughput.
- Go has one of the best project-clean build times in this run and strong throughput, but a larger binary and weaker failure/mutability visibility.
- TypeScript’s build number is not representative of a healthy local install; it includes a 20s `npx` timeout before cached compilation.
- The asm appendix passes correctness but should remain appendix-only: high LOC, fixed limits, and no throughput mode.

## Tagging

- Date: 2026-05-06
- Commit: e26140e placeholder; working tree is dirty pending Phase 26 aggregation review
- Harness: `bench/markdown-comparison/run.sh` custom Python monotonic timing

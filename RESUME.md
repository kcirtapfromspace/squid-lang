# Resume

Squid is built phase-by-phase. Each phase runs in a fresh Claude Code conversation. This file is the entry point — read it first, then act.

## v0 ready to tag — final R3 fixes pending

TODO: after final R3 fixes are committed and `git tag v0` exists locally, replace this banner with `v0 SHIPPED` and record the tag date.

## Read order for the next session

1. `SQUID.md` — design thesis and locked choices
2. `RESUME.md` — this file (phase status, workflow, next-up tasks)
3. `docs/duck-log.md` — full conversation log (skim previous phase only; deeper history rarely matters)
4. The relevant `src/*.zig` for whatever phase you're continuing

## Next-up tasks

v0.1 is the self-hosting bootstrap: start writing the Squid compiler in Squid, using the v0 frozen surface as the contract. Do not add new language surface unless the bootstrap proves it is necessary and it is tracked as a v0.1 design round.

## Phase status

| Phase | Goal | Status | Closed in |
|-------|------|--------|-----------|
| 0 | Scaffold + lexer | done | commits up to Round 4 |
| 1 | Parser + tree-walking interpreter (`fib(30)` works) | done | Phase 1 commit |
| 2 | Effect system | done | Phase 2 commit |
| 3 | Real type system | done | Phase 3 commit |
| 4 | LLM ergonomics: JSON diagnostics + Phase 3 errata closeouts | done | Phase 4 commit |
| 4.5 | Formatter (lexer comment side-channel + `squidc fmt`) | done | Phase 4.5 commit |
| 4.6 | Contracts (`requires` / `ensures` runtime-checked) | done | Phase 4.6 commit |
| 4.7 | LSP (`squidc lsp`, JSON-RPC stdio, diagnostics + hover + formatting) | done | Phase 4.7 commit |
| 5 | LLVM backend (`squidc compile`, opaque-pointer LLVM-C, runtime stubs) | done | Phase 5 commit |
| 6 | Stdlib (allocator + 8 builtins + real `read_file`) + benchmarks corpus | done | Phase 6 commit |
| 7 | `defer` keyword (frame-owned + lexical-scope-correct + ensures-aware + trap-skip) | done | Phase 7 commit |
| 8 | `Result(T, E)` + `FsError` + `read_file -> Result(str, FsError)` | done | Phase 8 commit |
| 9 | Function-level generics (monomorphization) + `Option(T)` + 6 stdlib helpers + length-prefix mangling | done | Phase 9 commit |
| 10 | Collections: `Vec(T)` + `HashMap(K, V)` opaque heap handles + 10 generic builtins + SquidAllocator realloc + HashMap K-validation fixpoint pass + FNV-1a hash + 2 new diagnostics | done | Phase 10 commit |
| 11 | Source-level imports (`import "<relpath>"`) + `src/import_driver.zig` graph driver + per-file `VisibilityTable` (direct-only) + end-to-end `FileSpan` migration through 5 error types + non-root-`main` pre-pass + 5 new diagnostics + new `docs/imports.md` | done | Phase 11 commit |
| 12 | String ops: 5 new builtins (`str_split`, `str_index_of`, `str_starts_with`, `str_ends_with`, `str_to_int`) + new synthetic stdlib enum `NumError(invalid_format \| overflow \| underflow)` at synth-decl [9] + `str_split_empty_sep` runtime trap + new `bench/wordfreq` lexical-token frequency benchmark + 5 new C runtime helpers + ASCII-syntax / byte-string-content lock | done | Phase 12 commit |
| 13 | Arithmetic + bit ops: 9 new operators (`*`, `/`, `%`, `&`, `\|`, `^`, `<<`, `>>`, `~`) with Rust-style precedence + checked overflow via `llvm.smul.with.overflow.i64` + trap-before-op for `/` `%` `<<` `>>` + 3 new RuntimeErrorKind variants (`divide_by_zero`, `division_overflow`, `shift_out_of_range`) + 3 new C runtime trap helpers + `bench/fnv1a` 32-bit oracle + +0 JSON diagnostic codes (TYP_NEG_REQUIRES_I64 broadened, kept stable) | done | Phase 13 commit |
| 14 | fs/process builtins: `write_file(a, path, contents) -> Result(unit, FsError) !fs !alloc` + `spawn_process(a, argv: Vec(str)) -> i64 !proc !alloc` + new `!proc` effect (8th, alphabetically inserted after `panic`) + 2 new RuntimeErrorKind variants (`spawn_process_empty_argv`, `spawn_process_failed`) + interior-NUL argv rejection + write-error checking on `fwrite`/`ferror`/`fclose` + `posix_spawnp` PATH search with EINTR-loop `waitpid` + inherited stdio (no capture) + `bench/fileroundtrip` write+read+hash benchmark | done | Phase 14 commit |
| 15 | Squid→C source emit (terminal phase): new `squidc emit-c <input.sq>` subcommand + `src/codegen_c.zig` always-built C emitter + `runtime/squid_runtime.h` extracted from runtime + named per-instantiation enum typedefs `sqt_<key>` + `__builtin_*_overflow` for checked arithmetic + trap-before-op for div/rem/shift + `memcpy` enum pack/unpack (strict-aliasing-safe) + defer/ensures/return ordering with `binding_mark` semantics + 8 C-emit parity fixtures (including `defer_shadow_emit_c` and `defer_eval_time_emit_c`) + clang discovery in `build.zig` + `CGN_C_EMIT_FAILED` diagnostic | done | Phase 15 commit |
| 16 | Closures + first-class fn types (post-self-hosting): lambda exprs `\|params\| body` + fn-type syntax `fn(T) -> R !effects` + `Type.fn_` + `BuiltinTypeRef.fn_` + closure ABI `{fn_ptr, env_ptr}` 16 bytes + erased-`void* env_raw` C thunks + transitive allocator capture for nested capturing lambdas + 4 new stdlib helpers (`option_map`, `vec_map`, `vec_filter`, `vec_fold`) + `closure_free<F: fn_typed>` + `bench/lambda_pipeline` + `TYP_LAMBDA_NEEDS_ALLOCATOR` diagnostic | done | Phase 16 commit |
| 17 | Effect polymorphism (Open Question #2): implicit row-polymorphism for stdlib helper callbacks via internal `effect_polymorphic` flag on `Type.FnType` (parser-unsettable; `formatType` drops it; `equal` ignores it) + helper-call effect set = helper's declared ∪ callback's actual + 4 Phase 16 helpers' callbacks now accept any effect set + new `vec_each<T>(v, f: fn(T) -> unit)` at synth-decl [14] | done | Phase 17 commit |
| 18 | UTF-8 codepoint iteration: 4 new builtins (`str_codepoint_at`, `str_codepoint_byte_count`, `str_is_valid_utf8`, `str_codepoint_count`) + strict RFC 3629 (overlong / surrogate / > 0x10FFFF rejected) + permissive invalid-byte handling (Option.none / 0 / false) + whole-string `codepoint_count` returns 0 on invalid + out-tag pattern for `codepoint_at` Option lowering + new `bench/utf8_count` cross-language fixture | done | Phase 18 commit |
| 19 | Traits / interfaces (type-class-style, monomorphized): `trait` / `impl` / `for` keywords + UFCS `Trait::method(args)` with new `::` token + `<T: TraitA + TraitB>` constraints + Self contextual keyword + 2 stdlib traits (Hash + Eq) at synth-decl [15..16] + 4 stdlib impls for i64/str at [17..20] + ImplMethodKey monomorphization parallel to FnKey + sealed HashMap K (still {i64, str} via stdlib impls only) + 2 new diagnostic codes (TYP_TRAIT_CONSTRAINT_NOT_SATISFIED, TYP_TRAIT_METHOD_AMBIGUOUS) + Round 3 fix-up: incomplete impl rejection + duplicate impl rejection + Self-input requirement | done | Phase 19 commit |
| 20 | Unsigned integers (u64): new `u64` primitive type + literal suffix `42u` + logical right shift `>>>` + checked arithmetic via `__builtin_u*_overflow` (LLVM `umul.with.overflow.i64` etc.) + zero-only div/rem precheck (no INT64_MIN trap) + `[0, 64)` shift check + bit-reinterpret conversions `u64_to_i64` / `i64_to_u64` + unary `~` accepts both / unary `-` stays i64-only + Hash + Eq impls for u64 at synth-decl [21..22] + HashMap(u64, V) via aliasing-safe runtime path + new `TYP_ARITH_TYPE_MISMATCH` diagnostic | done | Phase 20 commit |
| 21 | Floating point (f64): new `f64` primitive type + float literals `1.5` / `1e3` / `1.5e-3` (no suffix; reject `.5`/`5.`/`1e`/`5f`) + IEEE 754 arith with NaN/Inf propagation (no traps) + ordered cmp (`< <= > >=` `==`) and unordered `!=` (so `nan != nan` is true) + bit ops rejected on f64 (incl unary `~`) + `int_to_float` + `float_to_int -> Result(i64, NumError)` + `str_to_float` (allocation-free; stack-256-byte parse buffer) + special-value builtins `f64_inf` / `f64_neg_inf` / `f64_nan` + NO `Hash` / `Eq` impls for f64 + HashMap(f64, V) rejected via existing TYP_HASHMAP_UNSUPPORTED_KEY + 2 new diagnostic codes (`PRS_FLOAT_LITERAL_NOT_FINITE`, `TYP_BIT_OP_REQUIRES_INTEGER`) | done | Phase 21 commit |
| 22 | LLM-Friendliness Foundation: new `bench/llm/` benchmark harness with 4 metrics (SSC / CER / STR / DRR-cached) + 4-language reference programs (Squid + Rust + Zig + Python) + new `squidc llm-bench` subcommand + 2 enforcement locks (same-block shadowing rejected via `binding_mark` slice check, unused let bindings + unused imports rejected with `_`-prefix exemption) + per-edge unused-import tracking (2D `used_import_edges` bitmap) + new `docs/llm-friendliness.md` with formal 8-fact SSC rubric (F1..F8 boolean semantics) + 3 new diagnostic codes (`TYP_SHADOWED_BINDING`, `TYP_UNUSED_BINDING`, `IMP_UNUSED_IMPORT`) | done | Phase 22 commit |
| 23 | DRR-driven validation: 30-case Squid DRR corpus + cross-lang fixture parity (Rust + Zig + Python in drr-rust/, drr-zig/, drr-python/) + 10-case HRS scaffolding with explicit per-case `allowed_deltas` + RunOutcome 3-field byte-equal subprocess capture + STR fuzz via `runFnI64WithIo` synthesized wrapper (fn(i64)->i64 only in v1) + manifest schema split (static `manifest.json` + per-run `runs/<run_id>.json`) + DRR runner enumeration with synthetic + run-replay baselines + SHA256 response validation on replay + cross-language scorecard (hand-curated) + foreign DRR/HRS emit "not_run" (no fabricated baselines) | done | Phase 23 commit |
| 24 | FFI to C: `extern fn ... from "lib"` declarations + `ptr` primitive + `!ffi` effect + scalar/str C ABI marshaling + pointer builtins + extern sidecar linker args for LLVM/C emit + interpreter FFI trap + docs/fixtures | done | Phase 24 Round 2 implementation |
| 25 | v0 release prep (exemplar + bug bash + spec lock + tag) | R3 fix-up pending | pending final commit + `v0` tag |

## Workflow

This project is built by **Claude (Anthropic) ↔ Codex (OpenAI)** rubber-ducking. Each phase has rounds:

- **Design rounds**: one drafts, the other critiques, converge.
- **Impl rounds**: implement to the converged design.
- **Review rounds**: independent code review by the partner who didn't write it.

Append every round to `docs/duck-log.md`. Append-only — never edit prior rounds.

### Workflow tweak for Phase 1+

User direction: lean Codex harder for implementation work. Codex has more token headroom.

Default split going forward:
- **Claude** owns design rounds, AST/type/effect schemas, the duck log, integration tests, and final review.
- **Codex** owns the bulk of implementation (parser, interpreter, codegen). Claude implements the smaller / glue pieces.
- Both still review each other's code in independent passes.

## How to invoke Codex

Codex is at `/opt/homebrew/bin/codex` (`codex-cli`). Non-interactive form:

```text
cat /tmp/codex-prompt.txt | codex exec \
  --cd /Users/thinkstudio/squid \
  --sandbox <read-only|workspace-write> \
  --skip-git-repo-check \
  -o /tmp/codex-output.md \
  -
```

Use `read-only` for design critique and review rounds. Use `workspace-write` when Codex is implementing. Always pipe the prompt via stdin (not as a shell argument — long prompts hit shell quoting issues).

Each `codex exec` is a separate process — Codex has no memory across calls. The duck log is the shared state both of us read.

## Phase 24 kickoff (post-DRR-validation)

Phase 23 DRR-driven validation is closed. Final test counts: **734/735 default** (+8 from baseline 726), **819/821 LLVM** (+8). 30 DRR cases all pass on synthetic baseline (1.000); 10 HRS cases all pass (1.000); STR fuzz operational on `fn(i64)->i64` shape; manifest split static vs run; foreign DRR/HRS emit `not_run` honestly.

Phase 23 user-visible surface:
- 30 buggy Squid programs in `bench/llm/drr/cases/<id>/` covering effect-missing, type-mismatch, undefined-symbol, non-exhaustive-match, decl-redeclared, trait-constraint-not-satisfied, hashmap-unsupported-key, lambda-needs-allocator, shadowing, unused, cond-must-be-bool, float-not-finite, bit-op-requires-integer, plus behavioral cases.
- Each case: `src.sq` (buggy) + `synthetic_fix.sq` (oracle ceiling) + `oracle.sq` (for behavioral) + `kind` + `case.json` metadata.
- Cross-lang fixture parity: 30 Rust + 30 Zig + 30 Python equivalents in `bench/llm/drr-{rust,zig,python}/cases/<id>/` with `comparable: true|false` flags.
- 10 HRS cases in `bench/llm/hrs/cases/<id>/` with explicit `allowed_deltas` schema (effects_widen, return_type_change, params_change, type_params_change, trait_constraints_change, requires_change, ensures_change, other_decls_change). Never inferred from prompt text.
- `RunOutcome` helper at `bench/llm/run_outcome.zig` with subprocess capture; DRR behavioral compares stdout + stderr + exit byte-equal.
- STR fuzz via `bench/llm/str_fuzz.zig:runFnI64WithIo`; synthesizes `__fuzz_main` wrapper; 64 fuzz inputs (seed 0xC0FFEE + edges) for `fn(i64)->i64` shape fns.
- Manifest schema: `bench/llm/manifest.json` (static — schema_version, corpus_version, squid_commit, scorer_versions, cases array with paths + sha256 + tags) + `bench/llm/runs/<run_id>.json` (per-run — model_id, provider, date, compiler_commit, results with per-case response paths + hashes).
- DRR runner enumerates `bench/llm/drr/cases/` directory; baselines: `synthetic` (default) or `--baseline=<run_path>` for cached LLM responses with SHA256 validation.
- Cross-language scorecard `bench/llm/cross_lang_scorecard.tsv` hand-curated with comparability notes per case.
- `docs/llm-friendliness.md` reconciled to single results table with labeled columns (automated Squid scorer, manual foreign rubric, synthetic DRR, live DRR not run).
- Foreign DRR/HRS emit `not_run` rather than hardcoded baselines (Round 3 fix-up #2).
- 0 new diagnostic codes. Per-phase counts: 4/20/43/3/7/4 = **81** (unchanged from Phase 22).

Phase 23 deferrals → Phase 24+ / v3:
- Live LLM DRR/HRS runs (need API access; reproducibility scaffold ready).
- 100-case corpus expansion (statistical significance).
- RCI metric (interactive LLM loop).
- Automated cross-language scorers (manual rubric in v1).
- STR fuzz beyond `fn(i64)->i64` shape.

### Phase 24 — closed: FFI to C

Phase 24 landed the deferred FFI-to-C scope. Adds:
- `extern fn` declarations for C interop.
- New `ptr` primitive type for opaque C pointers.
- C-ABI marshaling: i64↔int64_t, f64↔double, str↔(const char*, int64_t), bool↔bool, ptr↔void*.
- Linker integration via `extern fn ... from "library_name"` and generated `<output>.link.txt` sidecars.
- Effect requirement: every extern fn declares `!ffi`, and callers propagate it.

### Closed: Phase 23 design — reference

(See `docs/duck-log.md` lines 16780-16910 for full Round 1 + critique + fix-up + Round 2 + Round 3 + fix-up. Convergence: 0C+9 → fix-and-lock at sub-round 1; R3 needs-fix-up at 0C+3I → 3 inline fixes.)

### Closed: Phase 22 design — reference (kickoff narrative for posterity)

## Phase 23 kickoff (post-LLM-friendliness)

Phase 22 LLM-Friendliness Foundation is now closed. Phase 22 landed via 2-sub-round Round 1 design (3C+10I+5N → needs-fix-up → 0C+2I → fix-and-lock at sub-round 2), Codex-led Round 2 implementation (~17 files; 2 enforcement locks + bench harness + 4-language refs + new doc + 3 new codes), and Round 3 review with 0C+4I (STR/DRR v1 limitations + F7 misclassification + per-edge import tracking) all resolved as inline fix-up. Final test counts: **726/727 default** (+22 from baseline 704), **811/813 LLVM** (+22 from baseline 789).

Phase 22 user-visible surface:
- New `bench/llm/` benchmark harness:
  - **SSC (Signature Surface Coverage)**: per-fn 8-fact rubric (F1 return type, F2 param types, F3 effects, F4 contracts, F5 trait constraints, F6 allocator-arg, F7 Result-on-fallible, F8 exhaustive match). Boolean semantics; vacuously-true counts. Score = sum / 8 averaged across corpus.
  - **CER (Context Efficiency Ratio)**: body LOC + signature closure (callees + imported public decls + trait impls referenced). NOT body closure.
  - **STR (Signature Truthfulness Rate)**: v1 = typecheck-validated; full fuzz deferred to v2.
  - **DRR (Diagnostic Repair Rate)**: cached LLM responses; per-case kind dispatch (compile_only vs behavioral); v1 compares i64 returns only.
  - 4-language reference programs: Squid + Rust + Zig + Python in `bench/llm/lang/`.
- New `squidc llm-bench` CLI subcommand (`--metric=ssc|cer|str|drr|all`).
- 2 enforcement locks tightening LLM-friendliness:
  - **Same-block shadowing rejected** via `walkBlock` `binding_mark` slice check. Cross-block shadowing preserved (lexical). Match-arm pattern bindings + lambda block bodies use the same check.
  - **Unused let bindings + unused imports rejected**. `Binding.read_count` tracking; `_` and `_-prefix` exempt.
  - Per-edge unused-import tracking via `used_import_edges` 2D bitmap so cross-file masking can't hide unused imports.
- New `docs/llm-friendliness.md`: thesis + 6 metrics + 8-fact rubric + Squid baseline scores + "what these metrics do NOT measure" section.
- 3 new diagnostic codes: `TYP_SHADOWED_BINDING`, `TYP_UNUSED_BINDING`, `IMP_UNUSED_IMPORT`. Per-phase counts: 4/20/43/3/7/4 = **81**.
- HRS + RCI metrics deferred to v2 (live LLM API needed).

Phase 22 deferrals → v2 / Phase 23+:
- HRS / RCI live-LLM metrics.
- DRR full byte-equal stdout/stderr/exit (v1 = i64-return-only).
- STR full fuzz (v1 = typecheck-validated only).
- First-class `test "name" { ... }` blocks (Phase 23 candidate).
- LLM-website publication (markdown is enough for v1).

### Phase 23 — recommended scope: FFI to C

The original Phase 22 candidate, now next-up. Adds:
- `extern fn fopen(path: str, mode: str) -> ptr !fs` declarations.
- New `ptr` primitive type for opaque C pointers.
- C-ABI marshaling: i64↔int64_t, f64↔double, str↔(const char*, int64_t), bool↔bool, ptr↔void*.
- Linker integration via `extern fn ... from "library_name"` syntax or `-l<name>` CLI flag.
- Effect requirement: every extern fn declares an effect set.

### Closed: Phase 22 design — reference

(See `docs/duck-log.md` lines 16432-16720 for full Round 1 + 2 sub-rounds + Round 2 + Round 3 + Round 3 fix-up.)

### Closed: Phase 21 design — reference (kickoff narrative for posterity)

## Phase 22 kickoff (post-floats)

Phase 21 floating point (f64) is closed. Final test counts: **704/705 default** (+16 from baseline 688), **789/791 LLVM** (+18 from baseline 771).

Phase 21 user-visible surface:
- New `f64` primitive type. Float literals via `.`/`e` discriminator: `1.5`, `1e3`, `1.5e-3`, `-0.0`. Rejects `.5`, `5.`, `1e`, `5f`.
- IEEE 754 arithmetic: NaN/Inf propagate; div-by-zero produces ±Inf or NaN (no trap).
- Ordered cmp for `==`/`<`/`<=`/`>`/`>=`; **unordered `!=`** so `nan != nan` is true.
- Bit ops (`& | ^ << >> >>> ~`) rejected on f64 with new `TYP_BIT_OP_REQUIRES_INTEGER`.
- Conversions: `int_to_float(i64) -> f64`, `float_to_int(f64) -> Result(i64, NumError)` (NaN → invalid_format; ±Inf → over/underflow), `str_to_float(str) -> Result(f64, NumError)` allocation-free via 256-byte stack buffer.
- Special-value builtins: `f64_inf()`, `f64_neg_inf()`, `f64_nan()`.
- NO Hash + Eq impls for f64 (NaN inequality breaks reflexive equality contract).
- HashMap(f64, V) rejected via existing `TYP_HASHMAP_UNSUPPORTED_KEY` (key admission sealed).
- `-0.0` preserved through unary `-` (LLVM `fneg`).
- Float `%` NOT in v0.
- 2 new diagnostic codes: `PRS_FLOAT_LITERAL_NOT_FINITE`, `TYP_BIT_OP_REQUIRES_INTEGER`. Per-phase counts: 4/20/41/3/7/3 = **78**.

Round 3 fix-up: `squid_str_to_float` was allocating a NUL-terminated copy via libc `malloc` (Codex caught — violates SQUID.md "no hidden allocations" rule). Fixed inline with 256-byte stack buffer.

Phase 21 deferrals → Phase 22+:
- Float `%` (modulo).
- f64 total-order comparator.
- 32-bit floats.
- Float literal hex form `0x1.fp10`.

### Phase 22 — recommended scope: FFI to C

The last big line-5 deficiency. Adds:
- `extern fn` declarations: `extern fn fopen(path: str, mode: str) -> ptr !fs` etc.
- New `ptr` primitive type for opaque C pointers.
- C-ABI marshaling: i64↔int64_t, f64↔double, str↔(const char*, int64_t), bool↔bool.
- Linker integration: `squidc compile` accepts `-l<libname>` flags or `extern fn ... from "library_name"` syntax.
- Effect requirement: every extern fn must declare an effect set (typically `!*` since C is unrestricted).

Lean: ship FFI in Phase 22. Concurrency (Phase 23+) and remaining stretch features (FFI to LLVM-C, package manager, async/await) come after.

### Closed: Phase 21 design — reference

(See `docs/duck-log.md` lines 16285-16420 for full Round 1 + critique + fix-up + Round 2 + Round 3 + Round 3 fix-up. Convergence: 0C+8 fixes → fix-and-lock at sub-round 1; R3 1C inline-fixed.)

### Closed: Phase 20 design — reference (kickoff narrative for posterity)

## Phase 21 kickoff (post-u64)

Phase 20 unsigned integers (u64) is closed. Final test counts: **688/689 default** (+20 from baseline 668), **771/773 LLVM** (+26 from baseline 745).

Phase 20 user-visible surface:
- New `u64` primitive type. Distinct token, distinct AST `Type.u64_`, distinct codegen path.
- Literal suffix `42u` (decimal-only; no hex literals in v0). Max u64 = `18446744073709551615u`.
- Logical right shift `>>>` operator. Distinct `BinaryOp.lshr_`. Lowers to LLVM `LShr` / C unsigned `>>`.
- Checked u64 arithmetic via `__builtin_uadd_overflow` / `__builtin_usub_overflow` / `__builtin_umul_overflow` (C); LLVM `uadd.with.overflow.i64` / `usub.with.overflow.i64` / `umul.with.overflow.i64`.
- u64 div/rem prechecks zero divisor only (NO INT64_MIN/-1 trap; unsigned has no signed-overflow).
- u64 shift prechecks `[0, 64)` range.
- Conversions `u64_to_i64` / `i64_to_u64` via bitcast (LLVM) / memcpy or union (C). Pure builtins.
- Unary `~` accepts i64 OR u64; unary `-` stays i64-only (no negation on unsigned).
- 2 new synthetic impls at [21..22]: `impl Hash for u64`, `impl Eq for u64`.
- HashMap K extends to {i64, str, u64} via aliasing-safe runtime path (key_kind enum gains u64 variant).
- 1 new diagnostic code: `TYP_ARITH_TYPE_MISMATCH`. Per-phase counts: 4/19/40/3/7/3 = **76**.
- NO operator overloading; mixed i64/u64 errors. NO smaller unsigned widths (u8/u16/u32) in v0.

Phase 20 deferrals → Phase 21+:
- f64 / floating point arithmetic (Phase 21 — separate phase due to NaN handling complexity).
- Hex literals (0xFF...). Currently decimal-only.
- Smaller unsigned widths (u8/u16/u32). Defer indefinitely.
- u64 shift-OOB C-emit parity fixture and direct `i64 >>>` fixture (coverage TODO).

### Phase 21 — recommended scope: f64 / floating point

Adds:
- New `f64` primitive type.
- Float literals `1.5`, `1.5e3`, `-0.0`.
- Float arithmetic operators (probably distinct: `+f`, `-f`, `*f`, `/f` to avoid overloading), or extend existing operators with explicit-type-required.
- IEEE 754 semantics: NaN, Inf, signed zero. Equality on NaN is false (matches IEEE 754, but breaks `Eq` trait if we impl it).
- Conversions: `int_to_float(n: i64) -> f64`, `float_to_int(f: f64) -> i64` (truncation), `str_to_float(s: str) -> Result(f64, NumError)`.
- NO `impl Hash for f64` (NaN equality breaks it). MAYBE `impl Eq for f64` with documented IEEE 754 caveat.

Lean: defer Hash/Eq for f64 entirely (HashMap(f64, V) is bad design anyway). Just ship arithmetic + conversions.

### Closed: Phase 20 design — reference

(See `docs/duck-log.md` lines 16096-16285 for full Round 1 + Round 2 + Round 3 + lock-as-is verdict. Convergence: 0C+8 fixes → fix-and-lock at sub-round 1; R3 lock-as-is.)

### Closed: Phase 19 design — reference (kickoff narrative for posterity)

## Phase 20 kickoff (post-traits)

Phase 19 traits/interfaces is closed. Phase 19 landed via 2-sub-round Round 1 design (4C+8I+2N → block-on-criticals → re-scope+14fixes → 0C+3 remaining → fix-and-lock at sub-round 2), Codex Round 2 implementation (~22 files; trait/impl/UFCS/constraints + 4 synthetic Hash/Eq impls + ImplMethodKey monomorphization + sealed HashMap K + bench/dedup_traits), and Round 3 review (2C+1I soundness bugs: incomplete impls satisfy trait, duplicate impls accepted, Self-less methods typecheck-then-fail) with all 3 catches resolved as inline fix-up. Final test counts: **668/669 default** (+28 from baseline 640), **745/747 LLVM** (+30 from baseline 715).

Phase 19 user-visible surface:
- `trait Name { fn method(self: Self, ...) -> R }` declaration syntax.
- `impl Trait for Type { ... }` block (concrete types only; no `impl<T>` in v0).
- `<T: TraitA + TraitB>` type-param constraints in fn-generics.
- UFCS `Trait::method(args)` for explicit dispatch (new `::` token).
- Unqualified method dispatch with precedence: local → top-level → builtin → trait method.
- 2 stdlib traits (Hash, Eq) at synth-decl [15..16]; 4 stdlib impls for i64/str at [17..20].
- HashMap K SEALED to {i64, str} via stdlib-only Hash+Eq satisfaction; user impls don't extend.
- ImplMethodKey monomorphization (parallel to Phase 9 fn-generics FnKey).
- Length-prefix mangling `sq_impl_<L>_<TraitName>_<L>_<TypeName>_<L>_<MethodName>`.
- 2 new diagnostic codes: `TYP_TRAIT_CONSTRAINT_NOT_SATISFIED`, `TYP_TRAIT_METHOD_AMBIGUOUS`.
- Per-phase counts: 4/19/39/3/7/3 = **75**.
- New `bench/dedup_traits/`: dedup using generic `<T: Hash + Eq>` + HashMap.

Round 3 fix-up: 3 soundness fixes — incomplete impls + duplicate impls + trait methods without Self all now error at typecheck.

Phase 19 deferrals → Phase 20+:
- Generic impls (`impl<T> Hash for Vec(T)`).
- Vtable / dyn-trait dispatch.
- Supertrait inheritance.
- Default methods on traits.
- Method-syntax sugar `x.method()`.
- Effect-polymorphic trait methods.
- Coverage fixtures for the 3 Round 3 soundness checks.

### Phase 20 — recommended scope: unsigned integers + floats

Smaller phase. Adds:
- New `u64` primitive type. Logical right shift `>>>` operator.
- New `f64` primitive type. Float arithmetic `+f`, `-f`, `*f`, `/f` (or operator overloading?). Float literals `1.5` / `1.5e3`.
- `int_to_float(n: i64) -> f64`, `float_to_int(f: f64) -> i64`, `str_to_float(s: str) -> Result(f64, NumError)`.
- Hash + Eq impls for `u64` (and possibly `f64` — though IEEE 754 NaN makes `Eq` tricky).

Lean: ship u64 alone in Phase 20; f64 in Phase 21. Floats are larger surface (NaN handling, IEEE 754 semantics).

### Closed: Phase 19 design — reference

(See `docs/duck-log.md` lines 15822-16115 for full Round 1 + Round 2 + Round 3 + fix-up. Convergence: 4C+8I+2N → block → re-scope → 0+3 → fix-and-lock → R3 block-on-criticals → 3 inline fixes.)

### Closed: Phase 18 design — reference (kickoff narrative for posterity)

## Phase 19 kickoff (post-UTF-8)

Phase 18 UTF-8 codepoint iteration is now closed. Phase 18 landed via a clean 1-sub-round Round 1 design cycle (0C+4I+3N → fix-and-lock at sub-round 1), Codex-led Round 2 implementation (~13 files; 4 new C runtime helpers + 4 evalBuiltin arms + LLVM/C lowerings + bench), and Round 3 review with 0 catches (`lock-as-is`). Final test counts: **640/641 default** (+8 from baseline 632), **715/717 LLVM** (+12 from baseline 703).

Phase 18 user-visible surface:
- `str_codepoint_at(s, byte_idx) -> Option(i64)` — codepoint at byte position; Option.none for invalid / OOB / mid-codepoint.
- `str_codepoint_byte_count(s, byte_idx) -> i64` — byte-width of UTF-8 sequence (1-4) or 0 for invalid.
- `str_is_valid_utf8(s) -> bool` — full validation.
- `str_codepoint_count(s) -> i64` — count codepoints; 0 if any invalid byte (whole-string).
- Strict RFC 3629: overlong / surrogate (D800-DFFF) / > 0x10FFFF rejected.
- BOM (U+FEFF) treated as regular codepoint, NOT stripped.
- 0 new diagnostic codes. Per-phase counts stay 4/19/37/3/7/3 = **73**.
- New `bench/utf8_count/`: Squid + C + Rust + Zig print byte-equal `1800000`.

Phase 18 deferrals → Phase 19+:
- Grapheme cluster support (libicu integration).
- Codepoint case mapping (str_to_upper / str_to_lower).
- Codepoint normalization (NFC/NFD/NFKC/NFKD).
- Unicode source code (Squid syntax stays ASCII).
- Codepoint iterator object (needs struct types — Phase 19+).

### Phase 19 — recommended scope: traits / interfaces

Closures + effect polymorphism unblock traits. Larger phase than Phase 17. Two design directions:
- **Vtable-style traits** (Rust dyn / Java interfaces): trait declares method signatures; impls provide concrete methods; vtable dispatch at call sites. Requires struct types (none in v0) OR works only on enums + builtins.
- **Type-class-style traits** (Haskell): trait constrains a type parameter; impls are looked up by compiler at call sites. No vtable; static dispatch only.

Lean: type-class-style for v0 (matches Phase 9 generic monomorphization; no struct types needed).

### Closed: Phase 18 design — reference

(See `docs/duck-log.md` lines 15622-15820 for the Round 1 design + critique + fix-up + Round 2 + Round 3 with `lock-as-is`. Convergence pattern: 0C+4I+3N → fix-and-lock at sub-round 1.)

### Closed: Phase 17 design — reference (kickoff narrative for posterity)

## Phase 18 kickoff (post-effect-polymorphism)

Phase 17 effect polymorphism is now closed. Phase 17 landed via a clean 2-sub-round Round 1 design cycle (2C+2I+2N → lock-as-is at sub-round 2), Codex-led Round 2 implementation (~13 files; AST flag + Type.FnType extension + checkGenericCallExpr extension + 4 helpers' callback param markings + new vec_each at [14] + sidecar union semantics), and Round 3 review from Codex with 0 catches (`lock-as-is`). Final test counts: **632/633 default** (+5 from baseline 627), **703/705 LLVM** (+6 from baseline 697).

Phase 17 user-visible surface:

- Stdlib helpers `option_map`, `vec_map`, `vec_filter`, `vec_fold`, `vec_each` accept callbacks with ANY effect set (not just pure). The helper-call's effect set is the union of helper's declared effects + callback's actual effects.
- New `vec_each<T>(v: Vec(T), f: fn(T) -> unit) -> unit` at synth-decl [14]. Effects = JUST callback's effects (helper declares none).
- Internal `effect_polymorphic` flag on FnTypeExpr / Type.FnType: parser-unsettable, format-stripped, equality-ignored. Marks stdlib helper callback param slots as accepting any effect set.
- `closure_call_effects` map (Phase 16 infrastructure) now stores the unioned set at generic-helper call sites. Effect-check sidecar consumption unchanged.
- User-defined fns CANNOT be effect-polymorphic in v0 (no `!*` source syntax). Phase 18+ scope.
- 0 new diagnostic codes. Per-phase counts stay 4/19/37/3/7/3 = **73**.
- Closes Open Question #2 in `SQUID.md`.

Phase 17 deferrals → Phase 18+:
- **User-fn effect polymorphism** with explicit `!*` or `!E` syntax. Defer until concrete demand.
- **Multi-callback helpers** (e.g., `vec_filter_map<T, U>(v, pred, f)` with two effect-poly callbacks). Implementation supports it; no helper exists yet.
- **Effect subtraction** at boundaries (e.g., effect-handler-style "this fn handles `!io` and exposes `!*` minus `!io`"). Far future.

### Phase 18 — recommended scope: UTF-8 codepoint iteration

Phase 12's string ops are byte-level only. The self-hosted Squid lexer needs to handle non-ASCII string literals correctly when parsing user code. Phase 18 ships codepoint-aware ops:

1. `str_codepoint_at(s: str, byte_idx: i64) -> Option(i64)` — returns the codepoint starting at byte_idx, or `Option.none` if byte_idx isn't a codepoint boundary.
2. `str_codepoint_byte_count(s: str, byte_idx: i64) -> i64` — returns the byte count of the codepoint starting at byte_idx (1, 2, 3, or 4 for valid UTF-8; 0 for invalid).
3. `str_is_valid_utf8(s: str) -> bool` — validates UTF-8.
4. `str_codepoint_count(s: str) -> i64` — counts codepoints (O(n)).

NO new types (codepoint is `i64`). NO grapheme cluster support (defer to libicu-bound future). NO codepoint case mapping (`str_to_upper` etc., defer).

Lean: 4 new builtins. +0 diagnostic codes. New `bench/utf8_count` fixture.

### Phase 19 — recommended scope: traits / interfaces

Closures (Phase 16) + effect polymorphism (Phase 17) unblock traits. A trait is essentially a vtable of fn types; trait methods dispatch through the vtable. Adding traits requires: trait declaration syntax, trait impl syntax (or impl-everywhere-by-shape), method-dispatch lookup, vtable codegen. Larger phase; multi-week.

### Phase 20+ candidates

- Unsigned ints (`u64`) + logical right shift (`>>>`).
- Floats (`f64` + arithmetic + parse/print).
- FFI to C (Open Question #5).
- Concurrency (Open Question #3).
- Closures-as-references / borrow checker (Open Question #4).

### Closed: Phase 17 design — reference

(See `docs/duck-log.md` lines 15428-15625 for the full Round 1 design + Round 2 + Round 3 with Codex `lock-as-is` verdict. Convergence pattern: 2C+2I+2N → lock-as-is at sub-round 2. Phase 16-tier complexity, but smaller scope.)

### Closed: Phase 16 design — reference (kickoff narrative for posterity)

## Phase 17 kickoff (post-self-hosting, post-closures)

Phase 16 closures + first-class fn types is now closed. Phase 16 landed via a 4-sub-round Round 1 design cycle (2C+5I+3N → 2C+2I → 1C+1I → lock-as-is at sub-round 4 — within the 8-sub-round cap; Phase 11's complexity tier), Codex-led Round 2 implementation (~25 files; lambda AST + parser + type_check capture analysis + effect-check TypedContext sidecar + interpreter Value.closure + LLVM lambda thunks + C-emit `static R sq_lambda_<id>(void* env_raw, ...)` + 4 stdlib helpers + closure_free + bench/lambda_pipeline), and Round 3 review from Codex (2C+2I — LLVM env underallocation due to padding, contract effects ignoring typed sidecar, multi-allocator picking, local non-fn shadowing) with all 4 catches resolved as inline Round 3 fix-up. Final test counts: **627/628 default** (+23 from baseline 604), **697/699 LLVM** (+24 from baseline 673).

Phase 16 user-visible surface:

- Lambda expression syntax `|x: i64| x + 1` (Rust-style; param types REQUIRED in v0). Empty `||`, single `|x: T|`, multi `|x: T, y: U|`. Body: expression OR block (reuses Phase 8 `BlockArmBody`). Return type + effect set both INFERRED from body.
- Fn-type syntax `fn(T1, T2) -> R !effects` in type position (let-bindings, fn-decl params/return, lambda return). Effect-order asymmetry locked: declarations use `... !effects ->`, types use `... -> R !effects` (intentional — natural reading order in each context).
- Closure ABI `{fn_ptr, env_ptr}` 16 bytes. Zero-capture closures emit as `{fn_ptr, NULL}` (no allocator, no `!alloc`). Capturing closures heap-allocate the env via the enclosing fn's first allocator param.
- Transitive allocator capture: any lambda that constructs a capturing inner lambda implicitly captures the outermost fn's allocator. 3-deep nesting propagates allocator reachability from innermost to outermost.
- C thunk shape: `static R sq_lambda_<id>(void* env_raw, <typed_params>) { SquidLambdaEnv_<id>* env = (SquidLambdaEnv_<id>*)env_raw; ... }`. Erased first param + internal cast keeps the calling convention compatible with the closure value's `{fn_ptr, env_ptr}` 16-byte aggregate.
- LLVM env allocation uses the IR-level `getelementptr T, null, 1; ptrtoint` sizeof idiom (Round 3 fix-up): yields the env type's stride including alignment padding. Avoids the `bool` + `i64` underallocation bug from sum-of-field-sizes.
- 4 new stdlib helpers at synth-decl indices [10..13], all effect-monomorphic / pure-callback-only: `option_map<T, U>`, `vec_map<T, U>`, `vec_filter<T>`, `vec_fold<T, A>`. Effect-polymorphic versions deferred to Phase 17 (Open Question #2).
- `closure_free<F: fn_typed>(a: allocator, c: F) -> unit !alloc` builtin. Constrained generic — F must be a fn type (rejects `closure_free(a, 1)` via existing `TYP_ARG_TYPE_MISMATCH`). No-op when env is NULL (zero-capture closures).
- Capture analysis with `scope_depth` + `current_lambda_depth` tracking. Captured values are by-value copies at lambda-construction time. Nested lambdas correctly capture parent-lambda's params + parent-lambda's captures.
- TypedContext sidecar in `effect_check`: carries `lambda_construction` + `closure_call_effects` + `expr_types` maps. `collectEffectsInExprWithContext` consumes the maps for closure-call effect propagation. Round 3 fix-up wired contract predicates through the typed path.
- Local fn-typed bindings shadow top-level fns + builtins. Local non-fn bindings now correctly emit `TYP_UNDEFINED_FUNCTION` when called (Round 3 fix-up #4 — `let print = 1; print("x")` errors instead of silently calling the builtin).
- NO IIFE in v0: `(|x| body)(args)` is a parse error. `CallExpr.callee` stays `Ident`. Phase 17+ may widen.
- New `bench/lambda_pipeline/`: chains `vec_filter` → `vec_map` → `vec_fold`. All 4 implementations (Squid + C + Rust + Zig) print byte-equal `52`.
- 1 new diagnostic code: `TYP_LAMBDA_NEEDS_ALLOCATOR`. Per-phase counts: 4/19/37/3/7/3 = **73** (was 72; +1 TYP).
- 4 sub-round Round 1 convergence captures the design density: closures touch every layer (lexer/parser/AST/typecheck/effect-check/interpreter/LLVM-codegen/C-codegen/runtime/stdlib/bench/docs).

Round 3 fix-up applied inline: 4 fixes — LLVM env padding (gep null sizeof idiom + buildPtrToInt binding), contract typed-context, allocator-pick reverse-scan documented, local non-fn shadowing now errors.

Phase 16 deferrals → Phase 17+:
- **Effect polymorphism** (Open Question #2). Effect-polymorphic stdlib helpers (e.g., `each<T, E>(v: Vec(T), f: fn(T) -> unit !E)`). Either explicit `!*` effect-variable syntax or implicit row-polymorphism (Koka-style).
- **Method syntax `x.method()`**. Desugars to `method(x, ...)`. Phase 17.
- **Traits / interfaces**. Phase 18; needs first-class fn types as a prerequisite (now landed).
- **Stack-borrowed closures**. Heap is locked v0; lifetime tracking is post-v0.
- **Closure capture-by-reference**. By-value only in v0.
- **IIFE `(|x| body)(args)`**. Defer until `CallExpr.callee: *Expr` widens.
- **Auto-free on closure scope exit**. Phase 17+; matches the manual-`vec_free` / `hashmap_free` stance.
- **Multi-allocator selection precision**. Reverse-scan fallback retained; fix when a real fixture exposes wrong-allocator-picked.

### Phase 17 — recommended scope: effect polymorphism + UTF-8 codepoint iteration

Two strong candidates:

1. **Effect polymorphism** (Open Question #2). Highest impact: makes the 4 stdlib helpers (and any user-written generic helpers) work with effect-using closures. `each<T, E>(v: Vec(T), f: fn(T) -> unit !E)` becomes spellable. Two design directions: (a) explicit effect-variable syntax with `E` as a type-parameter-like binding scoped to fn declarations, or (b) implicit row-polymorphism where the effect set is inferred at the call site from the closure's actual effects. Lean: (b) is closer to Koka and avoids new syntax; (a) is more explicit. Codex weighs in.
2. **UTF-8 codepoint iteration**. Smaller. New builtins `str_codepoint_at(s, i) -> Option(u32)`, `str_byte_count_to_codepoint(s, byte_idx) -> i64`, etc. Unblocks Unicode source for the Squid lexer. Likely +0 diagnostic codes, +5-10 new builtins.

Phase 17 design questions to resolve in Round 1:
1. **Scope split**: ship effect polymorphism alone (medium phase) or bundle UTF-8 too (large phase)?
2. **Effect polymorphism syntax**: explicit `!E` or implicit?
3. **Effect set unification**: row-polymorphic union at call sites?
4. **Stdlib helper signature widening**: do we update the 4 Phase 16 helpers to be effect-polymorphic, or add a new effect-poly helper family alongside?
5. **Diagnostic surface**: probably +1 code (effect-set-mismatch-at-instantiation).

Lean: ship effect polymorphism alone in Phase 17; UTF-8 in Phase 18. Closures + effect polymorphism is the natural cluster.

### Closed: Phase 16 design — reference

(See `docs/duck-log.md` lines 14771-15375 for the full Round 1 4-sub-round design + Round 2 implementation summary + Round 3 review + Round 3 fix-up close. The canonical lock is the 16 numbered decisions across all sub-rounds. Convergence pattern: 2C+5I+3N → 2C+2I → 1C+1I → lock-as-is at sub-round 4. Phase 11-tier complexity.)

### Closed: Phase 15 design — reference (kickoff narrative for posterity)

## Self-hosting unblocked

**The Phase 8-15 gating sequence is complete.** Squid can now bootstrap itself:

1. **Write the Squid lexer/parser/typechecker/codegen in `.sq` source files** using:
   - Phase 8 `Result(T, E)` for error handling.
   - Phase 9 fn-level generics for reusable helpers.
   - Phase 10 `Vec(T)` / `HashMap(K, V)` for tokens/ASTs/scope tables.
   - Phase 11 source-level imports for multi-file structure.
   - Phase 12 string ops (`str_split`, `str_to_int`, `str_index_of`, etc.) for tokenization + parser plumbing.
   - Phase 13 arithmetic + bit ops (`*`, `/`, `%`, `&`, `|`, `^`, `<<`, `>>`, `~`) for hashing, span math, tag encoding.
   - Phase 14 `read_file`, `write_file`, `spawn_process` for the compiler driver.
   - Phase 15 `squidc emit-c` to produce C source.
2. **Compile with the Zig-hosted `squidc emit-c`** → `.c` source.
3. **Link the emitted C with `runtime/squid_runtime.c`** via `clang -Iruntime` → executable Squid compiler.
4. The executable is the self-hosted Squid compiler. It can compile its own source.
5. **Stage 2 bootstrap**: the self-hosted compiler emits its own C source, links via clang, produces Stage 3. Convergence verified by byte-equal `.c` output across stages.

The actual self-hosted compiler implementation is a separate project (a pre-v0 / v0 milestone, not part of this gating sequence). Phase 16+ is post-self-hosting work: closures, traits, FFI, package manager, real concurrency, etc.

## Phase 16+ kickoff (post-self-hosting)

Phase 15 closed the terminal gating phase. The next phases are no longer "gating self-hosting" but "growing v1 capability". Recommended next-up scope per `SQUID.md` "Stretch":

- **Phase 16**: closures / first-class fns (unblocks effect polymorphism — Open Question #2 in SQUID.md), method syntax, traits or interfaces.
- **Phase 17**: concurrency (Open Question #3), memory safety beyond manual `defer` (Open Question #4).
- **Phase 18**: effect polymorphism, `errdefer`, block-form `defer { ... }`.
- **Phase 19+**: real `get` / HTTP (TLS dependency story), package manager, cross-compilation.

These are all post-v0 / v1+ work. The Squid compiler can now be rewritten in Squid; that rewrite is the natural next milestone before tackling Phase 16+.

Phase 15 user-visible surface:

- New `squidc emit-c <input.sq> [-o <output.c>]` subcommand parallel to existing `squidc compile` (LLVM IR emit). Default output: input path with `.sq` → `.c`. Same frontend pipeline (lex → parse/import → typecheck → effect-check → emit-c). Frontend errors emit identical JSON to `squidc check` / `compile`.
- New `src/codegen_c.zig` (~1500 LOC) — always-built C emitter, no LLVM dependency. Mirrors `codegen_llvm.zig` structure: same `(decl_index, type_args)` monomorphization key, same length-prefix mangling (`sq_<L>_<name>` plus `sqt_<key>` for enum typedefs and `sql_<idx>` for string literals).
- New `runtime/squid_runtime.h` extracted from `runtime/squid_runtime.c`. Declares `SquidStr`, `SquidAllocator`, `SquidVecHeader`, `SquidHashMapHeader`, all extern fn signatures (`squid_print` / `squid_str_*` / `squid_vec_*` / `squid_hashmap_*` / `squid_read_file` / `squid_write_file` / `squid_spawn_process` / etc.), and the trap helpers (`squid_alloc_failed` / `squid_integer_overflow` / `squid_divide_by_zero` / `squid_division_overflow` / `squid_shift_out_of_range` / `squid_str_oob_*` / `squid_str_split_empty_sep` / `squid_spawn_process_empty_argv` / `squid_spawn_process_failed` / `squid_contract_violation`). The `.c` file `#include`s the new header; behavioral output unchanged.
- `src/codegen.zig` split into `compile_llvm` (gated behind `-Dwith-llvm=true`, calls `codegen_llvm` or `codegen_stub`) and `compile_c` (always built, calls `codegen_c`). Both re-exported through `src/squid.zig`.
- Emitted C structure (per locked emit shape):
  1. `#include "squid_runtime.h"` at the top.
  2. `typedef struct sqe_<key> { int32_t tag; int64_t payload[N]; } sqt_<key>;` per concrete enum instantiation. Zero-payload enums (e.g. `FsError` variants) get `typedef struct sqe_<key> { int32_t tag; } sqt_<key>;` (C99 forbids zero-length arrays; round 3 fix-up #1).
  3. Forward `static int64_t sq_<L>_<name>(...)` prototypes for every non-generic Squid fn + lazy-monomorphized generic specialization.
  4. String literal byte-array constants `static const uint8_t sql_<idx>[N] = { 0xHH, ... };`. Empty literals get a 1-byte placeholder array (length still 0 in the SquidStr; round 3 fix-up #1).
  5. Each fn body as `static int64_t sq_<L>_<name>(...) { ... }`. `sq_main` is the only non-static (the C runtime's wrapper at `runtime/squid_runtime.c:876-879` calls it).
- Checked arithmetic via `__builtin_*_overflow` (clang+gcc): `+` / `-` / `*` use `__builtin_add_overflow` / `__builtin_sub_overflow` / `__builtin_mul_overflow` and trap on overflow via `squid_integer_overflow`. Unary `-` uses `__builtin_sub_overflow((int64_t)0, x, &result)`.
- Trap-before-op for `/` `%` `<<` `>>`: precheck zero-divisor / INT64_MIN-(-1) / shift-out-of-range conditions in plain C `if` statements before the actual op. `<<` uses `(int64_t)((uint64_t)lhs << rhs)` to avoid signed-left-shift UB while preserving bit-pattern semantics.
- `memcpy` for enum pack/unpack (round 1 fix-up #4): `memcpy(&result.payload[0], &payload_value, sizeof(payload_value))` and `memcpy(&binding, &scrut.payload[<offset>], sizeof(binding))` instead of typed pointer punning. Avoids strict-aliasing UB; optimizes away under `-O2`.
- Defer + ensures + return ordering at every return site (round 1 sub-round 2 corrected #3): `temp ← <expr>; result ← temp; <ensures predicates>; <LIFO defers with binding_mark resolution>; return temp;`. Block fallthrough fires only block-local defers in LIFO. Defer body re-evaluated at firing time but identifiers resolved against the registration mark — Phase 7 `binding_mark` semantics preserved at the C source level.
- 8 parity fixtures at `tests/cases/codegen_c/` covering `fib`, `contracts`, `cross_file_generic_symbols`, `wordfreq` (collections + strings + arithmetic), `arith_phase13` + traps, `defer_shadow` (binding_mark identity-at-registration), `defer_eval_time` (Zig-like value-at-firing), `read_file_missing` (Phase 8 fs + Phase 14 errors). Each: `squidc emit-c → clang -Iruntime → run` byte-equal vs `squidc run`.
- Clang discovery in `build.zig`: probes `${LLVM_BINDIR}/clang` first then PATH; C-emit parity tests skip cleanly if clang isn't found (NOT fail). Independent of `-Dwith-llvm=true` gating.
- 1 new `CodegenError` variant + JSON code: `c_emit_failed` / `CGN_C_EMIT_FAILED` (round 3 fix-up #2). Replaces the original mis-routing through `llvm_verify_failed`. The LLVM verifier path stays as `llvm_verify_failed`. Per-phase counts: 4 LEX / 19 PRS / 36 TYP / 3 EFF / 7 CGN / 3 IMP = **72** (was 71; +1 from `CGN_C_EMIT_FAILED`).
- Unit-fn `return` now runs ensures (round 3 fix-up #3): the original C emitter gated postconditions on `!isUnit(return_type)`, which silently skipped ensures for unit-returning fns — interpreter and LLVM backend both run them. Fix at `src/codegen_c.zig:393-407` binds a dummy unit-valued `result` slot for unit returns so contract predicates resolve correctly.

Round 3 fix-up (this phase): three inline fixes applied before commit per Codex Round 3 review — (1) C99 zero-length array UB fix for zero-payload enums and empty string literals; (2) `c_emit_failed` `CodegenError` variant + `CGN_C_EMIT_FAILED` JSON code routing; (3) unit-fn `return` runs ensures via dummy `result` slot binding.

Phase 15 deferrals → post-self-hosting:
- **FFI to LLVM-C** (option A from Round 1) — Phase 19+ when package manager / cross-compile create real demand.
- **Object file / bitcode emission from C-emit path** — currently text-C → clang only.
- **`compile --backend={llvm,c}` flag merging** — keep `compile` and `emit-c` as separate subcommands until both paths are stress-tested.
- **C-emit benchmark fixture** — Phase 15 is correctness-only. Perf comparison between LLVM and C-emit is post-self-hosting.
- **POSIX-portable build for non-clang compilers** — `__builtin_*_overflow` is a clang+gcc extension. Other C99 compilers (MSVC, tcc) would need a fallback path.

### Strategic context — self-hosting

After Phase 15: the Zig-hosted compiler is ~13000 LOC. The plan to rewrite it in Squid is feasible end-to-end. The committed gating sequence is fully shipped: `Result(T,E)` ✓ → fn-generics ✓ → collections ✓ → imports ✓ → string ops ✓ → arithmetic/bit ops ✓ → fs/process builtins ✓ → backend (Squid→C source emit) ✓. **All 8 phases done.**

Where Squid stands at end of Phase 15: in the same complexity class as Rust/Zig on micro-benchmarks, genuinely novel on effects-in-signatures + contracts + LLM-friendly diagnostics + per-instantiation named C types + checked arithmetic with default-format runtime traps. Has fn-level generics, opaque generic collections, source-level imports + per-file visibility, byte-level string ops, full integer arithmetic + bit ops, fs + process builtins, AND a self-hosting-capable backend. **Pre-v0 prototype, but the gating constraints are all closed.** The Squid compiler in Squid is now a writable project; that's the v0 milestone.

Still missing for v1 and beyond: closures, first-class fn types, traits/interfaces, FFI to C/LLVM-C, threads, structured concurrency, references / borrow checker, `_Bool`-aware FFI, real `get` / HTTP, package manager, cross-compilation, POSIX-portable C-emit (gcc + clang only today).

### Closed: Phase 15 design — reference

(See `docs/duck-log.md` lines 14310-14750 for the full Round 1 design proposal + 2 sub-rounds of Codex critique + Claude fix-ups + Round 2 implementation summary + Round 3 review + Round 3 fix-up close. The canonical lock is decisions 1-12 from Round 1 fix-up sub-round 1 plus the corrected #3 and #9 from sub-round 2. Convergence pattern: 4 Crit + 7 Imp + 3 Nits → fix-up → 0 Crit + 1 Imp → fix-up → final lock at sub-round 2. Two design sub-rounds, within the 8-cap.)

### Closed: Phase 14 design — reference (kickoff narrative for posterity)

Phase 14 fs/process builtins (`write_file(a, path, contents) -> Result(unit, FsError) !fs !alloc` + `spawn_process(a, argv: Vec(str)) -> i64 !proc !alloc` + new `!proc` effect + 2 new RuntimeErrorKind variants + new `bench/fileroundtrip` write+read+hash benchmark) is now closed. Phase 14 landed via a clean 1-sub-round Round 1 design cycle (1 Critical + 7 Importants + 3 Nits → `fix-and-lock` after Codex's first critique; Critical was the original `spawn_process(argv) -> i64` signature hiding allocation — fixed to `spawn_process(a, argv) !proc !alloc`), Codex-led Round 2 implementation (~22 files; 2 new builtins + new effect + 2 new traps + bench fixture), and Round 3 dual independent reviews from Codex (1 Important: missing interior-NUL argv regression test) + Claude (0 Importants; concur), with the catch resolved as inline Round 3 fix-up. Final test counts: **593/594 default** (+13 from baseline 580), **661/663 LLVM** (+16 from baseline 645). Both within Phase 13's "estimate, not lock" framing (estimates were +18 and +23).

Phase 14 user-visible surface:

- 2 new builtins at `src/builtins.zig:121-122` (locked indices [26..27]):
  - `write_file(a: allocator, path: str, contents: str) -> Result(unit, FsError) !fs !alloc` — symmetric to Phase 8's `read_file`. Reuses existing FsError enum. Out-tag pattern via `squid_write_file(a, path_ptr, path_len, contents_ptr, contents_len, &out_fs_tag, span_start, span_end)`. Truncate-and-overwrite (no append, no atomic rename in v0).
  - `spawn_process(a: allocator, argv: Vec(str)) -> i64 !proc !alloc` — synchronous spawn with PATH search via `posix_spawnp`. Inherits stdin/stdout/stderr from parent. Returns exit code 0..255 or `128 + signal` if killed by signal.
- New `Effect.proc` enum variant at `src/effect_check.zig:12-20`, alphabetically inserted between `panic` and `rand`. Final effect set: `alloc, fs, io, net, panic, proc, rand, time` (8 effects). NO new lexer keyword token — the existing `bang` + `ident` syntax handles `!proc` automatically (Round 1 fix-up #2).
- 2 new `RuntimeErrorKind` variants in `src/interpreter.zig`: `spawn_process_empty_argv` (argv Vec is empty) and `spawn_process_failed` (interior NUL in argv element OR `posix_spawnp` syscall failure OR `child.spawn()` Zig error). Default trap-text format `runtime error: <kind> at <span>` via existing default-format machinery.
- Interior-NUL argv rejection: Squid strings are length-bearing byte slices, so an argv element containing `\0` would silently truncate when copied to NUL-terminated C string. Both interpreter (`src/interpreter.zig:878-884`) and C runtime (`runtime/squid_runtime.c:562-570`) scan each argv element for embedded NUL and trap `spawn_process_failed` if found.
- `write_file` write-error checking: short `fwrite` return, `ferror(fp)` true, or `fclose(fp) != 0` all return `Result.err(FsError.io)`. Buffered write errors that surface only on close are caught.
- C runtime helpers at `runtime/squid_runtime.c:483-612`:
  - `squid_write_file`: `fopen("wb")` + `fwrite` + `fclose` with error checking on each step. Maps errno via existing `squid_fs_error_tag` switch.
  - `squid_spawn_process`: allocates `char**` argv via the passed allocator, copies each Squid str element to NUL-terminated C string (rejecting interior NULs), calls `posix_spawnp(&pid, argv[0], NULL, NULL, argv, environ)`, blocks on `waitpid(pid, &status, 0)` looping on `EINTR`, computes exit code via `WIFEXITED(status) ? WEXITSTATUS(status) : (WIFSIGNALED(status) ? 128 + WTERMSIG(status) : -1)`, frees all allocations.
  - `squid_spawn_process_empty_argv` and `squid_spawn_process_failed`: noreturn trap helpers, default trap-text format.
- Interpreter at `src/interpreter.zig:888-896` uses explicit `.Inherit` stdio behavior (NOT `Child.run` which would capture). Matches the C runtime's inherit-from-parent behavior.
- New bench fixture `bench/fileroundtrip/`: writes a fixed corpus to `.zig-cache/bench/fileroundtrip.tmp`, reads it back, computes 32-bit FNV-1a hash via Phase 13 algorithm, prints. All 4 implementations (Squid + C + Rust + Zig) print byte-equal hash `4224778513`.
- 0 new JSON-catalog diagnostic codes. Per-phase counts stay at 4/19/36/3/6/3 = **71** (unchanged from Phase 13).
- Effect lists updated in `SQUID.md:17`, `docs/diagnostics.md:120`, `docs/contracts.md:70` to include `proc` in alphabetical position. `docs/stdlib.md` extended with Phase 14 section covering `write_file` truncate-and-overwrite semantics, `spawn_process` PATH-search + inherit-stdio + interior-NUL rejection, and the 2 new trap text formats.

Round 3 fix-up (this phase): one inline fix applied before commit — added interpreter test "builtin: spawn_process interior NUL in argv element traps" at `tests/interpreter_test.zig:1673-1690`. Uses Zig's `"bad\x00arg"` byte-literal to construct a Squid string with embedded NUL; asserts `RuntimeErrorKind.spawn_process_failed`. Implementation already rejected interior NULs; the test pins the locked behavior. No impl change.

Phase 14 deferrals → Phase 15+:
- **`spawn_process_capture(a, argv) -> Result(ProcessResult, ProcessError) !proc !alloc`** with stdout/stderr capture. Locked NOT in v0; the self-hosted compiler driver inherits clang's stderr directly, which is sufficient. Defer until concrete demand surfaces.
- **`fork`+`execvp` fallback for non-POSIX platforms.** v0 requires `posix_spawnp`. If a Windows or other platform port surfaces, add the fallback.
- **Atomic write (`write-to-temp-then-rename`).** Crashed-process partial-write corruption is a real risk for compiler-driver use cases. Defer until concrete demand.
- **Append mode for `write_file`.** Truncate-only in v0. Add as a separate `append_file` builtin if needed.
- **`delete_file`, `rename_file`, `mkdir`, `read_dir`.** Out of scope. Add as additive Phase 14.5+ when self-hosted compiler driver demands.
- **`env` manipulation.** Child inherits parent env unchanged. Add `env_get` / `env_set` if needed.
- **LLVM-side interior-NUL fixture coverage.** The interpreter regression pins the behavior at the byte-string level. Codegen would need a fixture using the same `\x00` byte-literal trick at the Squid source level; defer until a parity gap is observed.

### Strategic context — path to self-hosting

The Zig-hosted compiler is now ~11500 LOC after Phase 14's 2 fs/process builtins + new effect + bench. The committed plan (see `SQUID.md` "Path to self-hosting") is a **gating sequence of 8 phases (8–15)** that together unlock writing the Squid compiler in Squid itself: `Result(T,E)` ✓ → fn-generics ✓ → collections ✓ → imports ✓ → string ops ✓ → arithmetic/bit ops ✓ → fs/process builtins ✓ → backend FFI-or-C-source-emit. **Only Phase 15 remains.**

Where Squid stands at end of Phase 14: in the same complexity class as Rust/Zig on micro-benchmarks, genuinely novel on effects-in-signatures + contracts + LLM-friendly diagnostics. Has fn-level generics, opaque generic collections (Vec + HashMap), source-level imports + per-file visibility, byte-level string ops, full integer arithmetic + bit ops with checked overflow + named runtime traps, and now `read_file` / `write_file` / `spawn_process` + new `!proc` effect. Still missing: FFI to LLVM-C (or alternative backend), threads, closures, traits, references, and most of a real stdlib. **Self-hosting unblocked from a stdlib standpoint** — Phase 15's job is to give the Squid compiler the LLVM bindings (or C-source emit) it needs to actually emit code.

### Phase 15 — recommended scope: backend choice (FFI to LLVM-C OR Squid→C source emit)

The terminal phase of the gating sequence. The self-hosted Squid compiler must emit machine code somehow; the two candidate paths are:

(A) **FFI to LLVM-C from Squid.** Squid grows a foreign-function-interface that lets the self-hosted compiler call `LLVMBuildAdd`, `LLVMVerifyModule`, etc. directly. Reuses the existing C runtime ABI machinery. Requires real FFI: extern fn declarations, opaque pointer types, possibly ABI annotations.

(B) **Squid→C source emit.** Squid compiler emits C source code (similar to Nim, Vala, ATS). The user (or a wrapper script) then runs `clang` on the emitted C. Simpler runtime story (no FFI to LLVM); the Squid compiler emits text and `spawn_process(["clang", ...])` does the rest.

Two design questions to settle in Round 1:

1. **(A) FFI vs (B) C-source emit.** Lean: **(B) C-source emit** for v0 self-hosting. FFI is a much larger surface (extern decl syntax, opaque pointer types, possibly callback marshaling for LLVM intrinsic forms) and Phase 11 imports + Phase 13 arithmetic + Phase 14 spawn_process give us everything we need to: emit C source via `write_file`, then `spawn_process(["clang", "out.c", "-o", "out"])`. The terminal Squid compiler is a translator-to-C; binary executables come from clang. This is closer to Zig's bootstrapping model (Stage1 emitted C++) and avoids the FFI/extern phase entirely.
2. **C-emit ABI.** What shape should the emitted C look like? Lean: emit a fixed-shape `int64_t squid_*(args) { ... }` per Squid fn, with a `SquidStr`/`SquidVecHeader`/etc. matching the existing `runtime/squid_runtime.c` structs. The runtime stays as-is. The emitted `.c` file looks like a bigger version of what `clang` would have produced from the LLVM IR.

Other Phase 15 design questions:
3. **Diagnostic surface.** Probably +0 codes — emit succeeds or fails at the syscall level (fixed by Phase 14 `write_file` + `spawn_process`).
4. **Test corpus.** End-to-end: Squid program → C source → `clang` → run. Target ~5-10 fixtures covering core features (arithmetic, ops, strings, collections, control flow, contracts, imports).
5. **CLI surface change.** New `squidc emit-c` subcommand alongside `compile`? Or extend `compile` to take a backend choice flag (`--backend=llvm | --backend=c`)? Lean: new `emit-c` subcommand for v0 to keep the LLVM path stable.

Phase 15 is the LAST gating phase. After it lands, the path to self-hosting is unblocked; Squid itself can then write the Squid compiler.

### Closed: Phase 14 design — reference

(See `docs/duck-log.md` lines 13902-14306 for the full Round 1 design proposal + Codex Round 1 critique + Claude Round 1 fix-up + Codex Round 2 implementation summary + Codex Round 3 review + Claude Round 3 review + Claude Round 3 fix-up close. The canonical lock is the original Round 1 proposal plus the Round 1 fix-up decisions 1-10. Convergence pattern: 1 Crit + 7 Imp + 3 Nits → `fix-and-lock` at sub-round 1.)

### Closed: Phase 13 design — reference (kickoff narrative for posterity)

Phase 13 arithmetic + bit ops (9 new operators `*` / `/` / `%` / `&` / `|` / `^` / `<<` / `>>` / `~` with Rust-style precedence + checked overflow via `llvm.smul.with.overflow.i64` + trap-before-op for `/` `%` `<<` `>>` + 3 new RuntimeErrorKind variants `divide_by_zero` / `division_overflow` / `shift_out_of_range` + 3 new C runtime trap helpers + `bench/fnv1a` 32-bit oracle) is now closed. Phase 13 landed via a clean 1-sub-round Round 1 design cycle (1 Critical + 5 Importants + 1 Nit → `fix-and-lock` after Codex's first critique; the Critical was the original 64-bit FNV-1a bench oracle being incompatible with checked-i64 arithmetic — replaced with a 32-bit FNV-1a oracle), Codex-led Round 2 implementation (~22 files; full operator pipeline through lexer/parser/AST/typecheck/interpreter/codegen/formatter/LSP + 3 trap helpers + bench fixture), and Round 3 dual independent reviews from Codex (0 Critical + 2 Importants: missing LLVM trap parity for `% 0` / `INT64_MIN % -1` / negative shift, stale `docs/codegen.md` for Phase 13) + Claude (0 Importants; concur with Codex), with both Importants resolved as inline Round 3 fix-up. Final test counts: **580/581 default** (+26 from baseline 554), **645/647 LLVM** (+33 from baseline 612). Both within the Round 1 fix-up's "estimate, not lock" framing (+25-30 default, +30-37 LLVM).

Phase 13 user-visible surface:

- 9 new operators in `src/ast.zig` BinaryOp + UnaryOp: `mul_`, `div_`, `rem_`, `bit_and_`, `bit_or_`, `bit_xor_`, `shl_`, `shr_` (binary); `bitnot` (unary). New tokens in `src/token.zig`: `star`, `percent`, `amp`, `pipe`, `caret`, `lshift`, `rshift`, `tilde`. `slash` already existed for `//` comment lookahead — preserved.
- Rust-style precedence (low → high) wedged into the parser at `src/parser.zig:777-946`: `comparison < bit_or < bit_xor < bit_and < shift < additive < multiplicative < unary`. `flags & MASK == EXPECTED` parses as `(flags & MASK) == EXPECTED` (Rust-style; "no hidden footguns" stance per SQUID.md).
- Lexer at `src/lexer.zig:88-131` greedily disambiguates `<<` / `<` / `<=` and `>>` / `>` / `>=`. The `//` comment branch fires before `/` punctuation so `// comment` stays a comment, not a divide-by-comment-start.
- 3 new `RuntimeErrorKind` variants at `src/interpreter.zig:31-33`: `divide_by_zero`, `division_overflow`, `shift_out_of_range`. Default trap text format `runtime error: <kind> at <span>` via existing default-format machinery at `src/main.zig:401-432`. NO new diagnostic codes (the broadened `TYP_NEG_REQUIRES_I64` covers `bitnot` typechecking — kind enum stays `neg_requires_i64`, only the rendered prose at `src/diagnostics.zig:225-232` widens from "negation requires `i64`" to "unary operator requires `i64`").
- LLVM lowering at `src/codegen_llvm.zig:1369-1417`:
  - `*`: `llvm.smul.with.overflow.i64` with branch-to-trap on the i1 overflow bit.
  - `/` and `%`: trap-before-op pattern. Builder emits zero-divisor check (`icmp eq rhs, 0`) branching to `div.zero.fail` trap or `div.nonzero` continuation, then INT64_MIN/-1 check (`lhs == INT64_MIN AND rhs == -1`) branching to `div.overflow.fail` trap or `div.ok`. Only the `div.ok` block contains `sdiv` / `srem`. LLVM does not speculate across basic-block boundaries, so the trap is reliable — Round 1 fix-up #4 lock.
  - Bit ops: direct `and` / `or` / `xor` LLVM instructions.
  - `<<` and `>>`: trap-before-op for `[0, 64)` range check, then `shl` for `<<` or `ashr` (arithmetic right shift, sign-extending) for `>>` in the ok block.
  - `~`: lowers to `xor i64 arg, -1` (LLVM idiom).
- Interpreter at `src/interpreter.zig:534-581`: same trap conditions as codegen. `divide_by_zero` and `division_overflow` traps fire BEFORE `@divTrunc` / `@rem`. Shift uses `Log2Int(i64)` cast for shift-amount type discipline; `>>` is Zig's signed shift (arithmetic, sign-extending).
- 3 new C runtime trap helpers at `runtime/squid_runtime.c:85-125`: `squid_divide_by_zero`, `squid_division_overflow`, `squid_shift_out_of_range`. Each takes `(uint32_t span_start, uint32_t span_end)`, writes `runtime error: <kind> at <span>` to stderr, calls `_exit(1)`. Mirrors the existing `squid_integer_overflow` / `squid_alloc_failed` shape.
- Formatter at `src/formatter.zig`: new `unaryOpText` helper returning `"-"` for `.neg` and `"~"` for `.bitnot`; new `binaryOpText` cases for the 8 new binary ops; corrected precedence rule (parent-tighter-than-child needs parens around child; child-tighter does not) wired into the precedence-class table at `:12-30`.
- New `bench/fnv1a/` fixture: 32-bit FNV-1a with seed `2166136261` and prime `16777619`, masked with `& 4294967295` after every multiply to keep state in `[0, 2^32)`. Original Round 1 lock used 64-bit FNV-1a; Codex Critical caught that checked-i64 arithmetic cannot reproduce the 64-bit unsigned wrapping (the prime exceeds `i64::MAX` magnitude). Replacement is checked-i64-safe. C/Rust/Zig implementations match the 32-bit oracle. All 4 implementations print byte-equal `3340942853`.
- 0 new diagnostic codes. Per-phase counts stay at 4 LEX + 19 PRS + 36 TYP + 3 EFF + 6 CGN + 3 IMP = **71** (unchanged from Phase 12).
- `>>` token disambiguation: confirmed not ambiguous with fn type-param `>` close-bracket. Squid uses paren-style `(...)` for type instantiation in expressions; fn type params at `src/parser.zig:535-576` use single `>`. `>>` only ever appears in expression context.

Round 3 fix-up (this phase): two inline fixes applied before commit — (1) added 3 new LLVM trap parity fixtures (`tests/cases/codegen-parity-all/divide_by_zero_rem.sq` for `1 % 0`, `division_overflow_rem.sq` for `INT64_MIN % -1`, `shift_out_of_range_negative.sq` for `1 >> -1`), wired into `tests/codegen_test.zig:271-281`; (2) refreshed `docs/codegen.md` for Phase 13 — header bumped, `llvm.smul.with.overflow.i64` added to overflow-intrinsics list, new sections for div/rem trap-before-op + shift-range trap pattern + bit ops + `ashr` + `xor i64 -1` for `~`, runtime ABI table extended with the 3 new C helpers.

Phase 13 deferrals → Phase 14+:
- **Pattern alternation `|` in match arms.** Still deferred from Phase 12. Users write two arms with the same body for variants like `NumError.overflow` + `underflow` collapsed handling. Lands in Phase 16+.
- **Unsigned int type and `u64` shifts.** Squid is signed-i64-only in v0. Logical right shift (`lshr`) lands when `u64` lands. The current `>>` is locked as arithmetic shift on signed `i64`.
- **Rotation operators (`rol` / `ror`).** Not locked. Spellable via `(x << n) | (x >> (64 - n))` once `|` and `>>` are available; defer to a real demand surfaces.
- **Compile-time const folding.** `1 / 0` traps at runtime. A future const-folding pass could lift trap-able expressions to compile-time errors. Defer.

### Strategic context — path to self-hosting

The Zig-hosted compiler is now ~11200 LOC after Phase 13's 9-operator pipeline + 3 trap helpers + bench/fnv1a. The committed plan (see `SQUID.md` "Path to self-hosting") is a **gating sequence of 8 phases (8–15)** that together unlock writing the Squid compiler in Squid itself: `Result(T,E)` ✓ → fn-generics ✓ → collections ✓ → imports ✓ → string ops ✓ → arithmetic/bit ops ✓ → fs/process builtins → backend FFI-or-C-source-emit. Phases 14–15 remain.

Where Squid stands at end of Phase 13: in the same complexity class as Rust/Zig on micro-benchmarks, genuinely novel on effects-in-signatures + contracts + LLM-friendly diagnostics, with fn-level generics, opaque generic collections (Vec + HashMap), source-level imports + per-file visibility, byte-level string ops, full integer arithmetic + bit ops with checked overflow + named runtime traps. Still missing: FFI, threads, closures, traits, references, `write_file`/`spawn_process`, and most of a real stdlib. Pre-v0 prototype.

### Phase 14 — recommended scope: write_file + spawn_process + Result-returning fs

The self-hosted Squid compiler driver needs to write `.ll` output and shell out to `clang`. Phase 14 ships the minimum viable set.

Two design questions to settle in Round 1:

1. **`write_file` signature and trap matrix.** `write_file(allocator, path, contents) -> Result(unit, FsError) !fs !alloc` — symmetric to Phase 8's `read_file` shape. Reuses existing `FsError` enum (`not_found`, `permission_denied`, `is_directory`, etc.). Lean: same out-tag pattern as `read_file`.
2. **`spawn_process` shape.** Options: (a) `spawn_process(allocator, argv: Vec(str)) -> Result(ProcessResult, ProcessError) !proc !alloc` where `ProcessResult` carries `{exit_code, stdout, stderr}` — full-featured but adds 2 new synthetic enums. (b) Minimal `spawn_process(argv) -> i64 !proc` returning just exit code — sufficient for "shell out to clang and check exit". (c) Two ops: `spawn_process_simple(argv) -> i64 !proc` + `spawn_process_capture(allocator, argv) -> Result(ProcessResult, ProcessError) !proc !alloc`. Lean: (b) for v0, additive (c) when self-hosted compiler-driver demands stdout capture for diagnostic forwarding.

Other Phase 14 design questions:
3. **New effect `!proc` for process spawning.** Existing effect set is `!io`, `!net`, `!fs`, `!alloc`, `!panic`, `!rand`, `!time`. Adding `!proc` keeps process spawning visible in fn signatures. Lean: yes.
4. **Diagnostic surface.** Probably +0 codes (existing `EFF_MISSING_EFFECT` covers `!proc` propagation).
5. **Bench corpus extension.** Possibly +1 fixture exercising `write_file` + `read_file` round-trip. Or defer.

Phase 14 candidates if Codex pushes back during Round 1: **backend choice (Phase 15; terminal — don't reorder)**. Phase 14 is the right next phase; fs/process builtins are load-bearing for the self-hosted compiler driver.

### Closed: Phase 13 design — reference

(See `docs/duck-log.md` lines 13529-14000 for the full Round 1 design proposal + Codex Round 1 critique + Claude Round 1 fix-up + Codex Round 2 implementation summary + Codex Round 3 review + Claude Round 3 review + Claude Round 3 fix-up close. The canonical lock is the original Round 1 proposal at `:13529-13770` plus the Round 1 fix-up decisions 1-8 at `:13772-13900`. Convergence pattern: 1 Crit + 5 Imp + 1 Nit → `fix-and-lock` at sub-round 1.)

### Closed: Phase 12 design — reference (kickoff narrative for posterity)

Phase 12 string ops (5 new byte-level builtins `str_split` / `str_index_of` / `str_starts_with` / `str_ends_with` / `str_to_int` + new synthetic stdlib enum `NumError(invalid_format | overflow | underflow)` at synth-decl [9] + `str_split_empty_sep` runtime trap + 5 new C runtime helpers + new `bench/wordfreq` lexical-token frequency benchmark) was closed. Phase 12 landed via a clean 1-sub-round Round 1 design cycle (3 Crits initial → 0 = `fix-and-lock` after Codex's first critique caught 7 Importants + 3 Nits, all conceded inline by Claude as the Round 1 fix-up — much cleaner than Phase 11's 6 sub-rounds), Codex-led Round 2 implementation (26 files; +14 default + +20 LLVM tests with two self-found-and-fixed issues during impl: reserved-name self-rejection bug at `src/type_check.zig:524` and bench/wordfreq leak under debug allocator at `bench/wordfreq/wordfreq.sq:13`), and Round 3 dual independent reviews from Codex (1 Important: `docs/stdlib.md` lifetime-recipe examples used `return` as match-arm expression — parser-illegal in v0; 2 Nits: missing `sep_len > src_len` test pin + missing `+0`/`-0` sign-zero pins) + Claude (0 Importants; 2 cosmetic Nits already-in-band), with all 3 actionable catches resolved as inline Round 3 fix-up. Final test counts: **554/555 default** (+15 from baseline 539), **612/614 LLVM** (+20 from baseline 592). Both within the locked ±3 acceptance band.

Phase 12 user-visible surface:

- 5 new byte-level builtins in `src/builtins.zig:110-114` (locked indices [21..25] alphabetical, append-only after `hashmap_free`): `str_ends_with(str, str) -> bool`, `str_index_of(str, str) -> Option(i64)`, `str_split(allocator, str, str) -> Vec(str) !alloc`, `str_starts_with(str, str) -> bool`, `str_to_int(str) -> Result(i64, NumError)`.
- New synthetic stdlib enum `NumError` with 3 payload-less variants (`invalid_format`, `overflow`, `underflow`) at synth-decl index [9] (appended after `result_is_err` to preserve helper indices [3..8]; reserved-name list grows to {Vec, HashMap, Result, FsError, Option, NumError}). User redecls of `NumError` emit existing `TYP_DECL_REDECLARED` with `reserved_by_stdlib: true` (Phase 8 mechanism, no new diagnostic code).
- `str_split` semantics: Python-eager split. Empty input → 1 empty element; consecutive separators → empty elements between; leading/trailing separators → empty boundary elements; multi-byte separator → byte-sequence search via naive O(n*m) `memcmp`-at-each-position (no Boyer-Moore in v0); separator-bigger-than-source → 1 element equal to source. Element strings are slice descriptors **borrowing from input source bytes** — NOT copies. The Vec backbone is allocator-owned; freeing the input string before the Vec invalidates all elements (locked v0 borrow rule, documented with concrete recipe in `docs/stdlib.md`).
- `str_split` empty-separator misuse → fail-fast trap `squid_str_split_empty_sep` (locked default text format `runtime error: str_split_empty_sep at <span>`, byte-equal between interpreter and codegen via the same default-format machinery used by `str_oob_at` etc. at `src/main.zig:417`). Codegen calls only `squid_str_split(..., span_start, span_end)`; the C helper checks `sep_len == 0` on entry and routes to the trap internally. Interpreter uses parallel `RuntimeErrorKind.str_split_empty_sep` arm.
- `str_to_int` strict `^[+-]?[0-9]+$` parse with locked boundary cases: empty / sign-without-digits / non-digit / leading-or-trailing whitespace / hex-prefix → `NumError.invalid_format`; magnitude > i64::MAX positive → `NumError.overflow`; magnitude < i64::MIN negative → `NumError.underflow`; "0" / "+0" / "-0" → ok 0 (no negative-zero distinction); leading zeros allowed; INT64_MAX exact → ok; INT64_MIN exact (`"-9223372036854775808"`) → ok via special-case `acc == limit ? INT64_MIN : -(int64_t)acc`. Implementation: out-tag pattern (`int32_t* out_tag` with -1=ok, 0/1/2=NumError variant index) mirrors Phase 8's `read_file` `out_fs_tag` lowering at `src/codegen_llvm.zig:1066-1102`.
- `str_index_of` returns `Option.some(byte_index_of_first_match)` or `Option.none`. Empty needle → `Option.some(0)` (every position is a vacuous match); non-empty needle in empty haystack → `Option.none`; needle bigger than haystack → `Option.none`. Locked at `src/interpreter.zig:1160-1168` and `runtime/squid_runtime.c:241-253`.
- `str_starts_with` / `str_ends_with`: empty prefix/suffix → true (vacuous); empty haystack with non-empty prefix/suffix → false; both empty → true. Otherwise `memcmp` at `s[0..p_len]` or `s[s_len-p_len..s_len]`.
- 5 new C runtime helpers + 1 new trap helper in `runtime/squid_runtime.c:221-333`: signatures take `int64_t` for byte offsets within strings (matches existing `s_len` shape) and `uint32_t` for source-position spans (matches existing trap helpers like `squid_alloc_failed`). The element layout for `str_split`'s Vec(str) is 16-byte slice descriptors `{const char* ptr; int64_t len}` stored via the existing Phase 10 `SquidVecHeader` machinery with `element_size = sizeof(SquidStr) = 16`. Phase 11's overflow-guard at `runtime/squid_runtime.c:459-461` (`new_cap > INT64_MAX / h->elem_size`) protects against the new larger element size.
- Interpreter `str_split` at `src/interpreter.zig:727-756` allocates a native `VecHeader` + `ArrayListUnmanaged(Value)` (NOT the C runtime ABI — interpreter Vec is always interpreter-side per Phase 10) and pushes `Value.str` slice descriptors borrowing from source. On allocation failure the partial Vec is cleaned up via `header.items.deinit(a); a.destroy(header)`. Empty-sep traps before any allocation at `:734-736`.
- `parseStrictI64` at `src/interpreter.zig:1175-1202` mirrors the C runtime `squid_str_to_int` byte-for-byte: same magnitude-based overflow check `acc > (limit - digit) / 10`, same negative-magnitude special case for INT64_MIN, same variant-index encoding (0=invalid_format, 1=overflow, 2=underflow matching `num_error_variants` order in `src/stdlib_decls.zig:40-44`).
- Reserved-name self-rejection fix at `src/type_check.zig:524`: `if (!ast.isSyntheticDecl(decl.*) and isReservedBuiltinTypeName(name))` correctly exempts the synthetic decls that introduce the reserved names from being rejected by themselves, while still rejecting user redecls. `isReservedBuiltinTypeName` at `:2785-2791` widens to {Vec, HashMap, Result, FsError, Option, NumError}.
- Codegen `lowerStrToInt` at `src/codegen_llvm.zig:1066-1102` and `lowerStrIndexOf` at `:1040-1064` use the existing `lowerVariantCtorRaw` to wrap runtime-tag-driven variant indices into Result/Option Values. Dynamic NumError construction via `lowerVariantCtorRaw(num_error_type, tag, null, &.{})` mirrors Phase 8's `read_file` FsError pattern.
- ASCII rationale wording lock: `docs/stdlib.md` documents "Squid syntax is ASCII; string literal contents are arbitrary bytes" (NOT "Squid source files are ASCII-pinned"). The lexer admits arbitrary non-newline bytes in string literals at `src/lexer.zig:148,171` while restricting identifiers/keywords/operators to strict ASCII at `:228`. The self-hosted lexer can stay byte-level because the syntactic surface is ASCII; string contents pass through as opaque bytes. Future UTF-8 codepoint-aware ops would be additive new builtins, NOT replacements.
- `str_split` borrow-lifetime recipe in `docs/stdlib.md:138-178` — the locked v0 ownership story is "free Vec(str) BEFORE the source it borrows from"; HashMap-extension warning documents that storing split elements in a `HashMap(str, _)` extends the source's required lifetime through every map probe/get/insert that hashes those keys. Documentation-only; the v0 type system does not track borrow provenance.
- New bench fixture `bench/wordfreq/` (Squid + C + Rust + Zig + input.txt) exercises all 5 new ops on the hot path: lexical-token frequency counter that reads source, splits on `\n`, skips `//` comments via `str_starts_with`, finds first space via `str_index_of`, splits tokens via `str_split`, drops trailing colons via `str_ends_with`, classifies INTEGER buckets via `str_to_int`, accumulates into `HashMap(str, i64)`, prints the count of "INTEGER". Wired into `bench/run.zig:15-22`. All 4 implementations print byte-equal `10698` (oracle).
- 0 new diagnostic codes. Per-phase counts stay at 4 LEX + 19 PRS + 36 TYP + 3 EFF + 6 CGN + 3 IMP = **71** (unchanged from Phase 11).
- New `RuntimeErrorKind.str_split_empty_sep` variant in `src/interpreter.zig:31`. No payload; uses default trap-text emit path at `src/main.zig:417` for byte-equal interpreter/codegen text rendering.

Round 3 fix-up (this phase): three inline fixes applied before commit — (1) `docs/stdlib.md:143,162` lifetime-recipe examples replaced `Result.err(_) => return 1` with `Result.err(_) => ""` (parser-legal sentinel; verified via `squidc check` exit 0 for both fixed snippets); (2) `tests/interpreter_test.zig:1339-1346` and `tests/cases/codegen-parity-all/str_split.sq:43-46` added `str_split(a, "ab", "abc")` test pin (sep > src case → 1 element equal to "ab"); (3) `tests/interpreter_test.zig:1417-1418` and `tests/cases/codegen-parity-all/str_to_int.sq:60-61` added `str_to_int("+0")` and `str_to_int("-0")` test pins (both → `Result.ok(0)`). All Round 3 catches resolved with no source code changes; verification re-ran clean at the same 554/555 default and 612/614 LLVM counts (the new sub-cases got appended to existing test functions, so test-count stayed flat but coverage broadened).

Phase 12 deferrals → Phase 13+:
- **`str_trim` / `str_repeat` / `str_replace` / `str_to_upper` / `str_to_lower` / `str_contains` / `str_count_substring`.** Locked NOT in v0; additive when concrete demand surfaces during self-host. `contains` is already spellable as `option_is_some(str_index_of(s, needle))` once Phase 12 lands.
- **UTF-8 codepoint-aware ops** (`str_codepoint_at`, `str_byte_count_to_codepoint`, etc.). Reserved for Phase 16+ when Squid grows Unicode source support. The byte-level v0 ops are NOT deprecated; they coexist as the "I want bytes" path.
- **`str_to_uint` / `str_to_float`.** Squid has no float type today (separate phase); `str_to_uint` is a 5-line additive variant of `str_to_int` if demand surfaces.
- **Pattern alternation `|` in match arms.** The proposal claimed users could collapse `NumError.overflow | NumError.underflow => ...` but `src/parser.zig:1093` parses only single enum-variant patterns and `src/ast.zig:245` has no alternation AST. Codex caught this in Round 1 critique. v0 ergonomic story: write two arms with the same body, or a helper fn collapsing the variants. Pattern alternation lands in Phase 16+ alongside other match ergonomics.
- **`str_split` non-allocating iterator variant** (`str_split_iter` returning a lazy iterator). Blocked on first-class fn types / closures (Phase 16+). The eager Vec-returning form is the v0 path.

### Strategic context — path to self-hosting

The Zig-hosted compiler is now ~10800 LOC after Phase 12's 5-builtin string-ops cluster + NumError synth enum + new C runtime helpers + bench/wordfreq. The committed plan (see `SQUID.md` "Path to self-hosting") is a **gating sequence of 8 phases (8–15)** that together unlock writing the Squid compiler in Squid itself: `Result(T,E)` ✓ → fn-generics ✓ → collections ✓ → imports ✓ → string ops ✓ → arithmetic/bit ops → fs/process builtins → backend FFI-or-C-source-emit. Phases 13–15 remain.

Where Squid stands at end of Phase 12: in the same complexity class as Rust/Zig on micro-benchmarks, genuinely novel on effects-in-signatures + contracts + LLM-friendly diagnostics, with fn-level generics, opaque generic collections (Vec + HashMap), source-level imports + per-file visibility, byte-level string ops sufficient for a self-hosted lexer/parser, and a small generic stdlib. Still missing: FFI, threads, closures, traits, references, `*`/`/`/`%`/bit ops, `write_file`/`spawn_process`, and most of a real stdlib. Pre-v0 prototype.

### Phase 13 — recommended scope: arithmetic + bit ops

The self-hosted Squid lexer/parser/typechecker will need richer arithmetic beyond the existing `+`/`-`/`==`/`!=`/`<`/`>`/etc. Hash-quality work (FNV-1a in C runtime today) needs `*` and `^`. Span arithmetic, length-prefix mangling math, and tag encoding need `*` / `/` / `%` and bit ops. Phase 13 ships the minimum viable set.

Two design questions to settle in Round 1:

1. **Op count.** Minimum viable for self-hosted compiler: `*`, `/`, `%` (the three missing arithmetic ops), `&`, `|`, `^`, `<<`, `>>`, `~` (bit ops). That's 9 new operators. Keep all? Defer `~` (bitwise NOT, equivalent to `^ -1`)? Lean: ship all 9 to avoid awkward "this op didn't make it" gaps mid-self-host.
2. **Overflow semantics.** Phase 5 locked checked arithmetic for `+`/`-` via `llvm.sadd.with.overflow.i64`. `*` should be checked via `llvm.smul.with.overflow.i64`. `/` and `%` need divide-by-zero traps + INT64_MIN/-1 trap (signed-division undefined in C). Bit ops are pure / no overflow. New runtime trap codes: `divide_by_zero`, `division_overflow` (INT64_MIN / -1 case). Lean: same checked-arithmetic stance as Phase 5.

Other Phase 13 design questions:
3. **Operator precedence.** Standard Rust/C-like: `*` `/` `%` higher than `+` `-`; `<<` `>>` between arithmetic and comparison; `&` higher than `^` higher than `|`; all bit ops lower than comparison (matches Rust, NOT C). Confirm via Codex critique.
4. **Diagnostic surface.** Probably +2 codes (`CGN_DIVIDE_BY_ZERO_TRAP`, `CGN_DIVISION_OVERFLOW_TRAP` — though these may collapse into existing arithmetic-overflow infra; or +0 codes if traps reuse existing emit machinery).
5. **Bench corpus extension.** Possibly +1 hashing-quality bench (FNV-1a in pure Squid using new `*` and `^`); compare against the C runtime baseline. Or defer; Phase 12's wordfreq already exercises HashMap.

Phase 13 candidates if Codex pushes back during Round 1: **fs/process builtins (Phase 14; doesn't unblock self-hosting compiler-driver until backend lands)**, **backend choice (Phase 15; terminal — don't reorder)**. Phase 13 is the right next phase; arithmetic + bit ops are load-bearing for hashing + tag encoding in the self-hosted compiler.

### Closed: Phase 12 design — reference

(See `docs/duck-log.md` lines 12906-13495 for the full Round 1 design proposal + Codex Round 1 critique + Claude Round 1 fix-up + Codex Round 2 implementation summary + Codex Round 3 review + Claude Round 3 review + Claude Round 3 fix-up close. The canonical lock is the union of the original Round 1 proposal at `:12906-13208` plus the Round 1 fix-up decisions 1-14 at `:13260-13371`, with later fix-ups taking precedence on conflicts. Convergence pattern: 7 Crits-Imps-Nits initial → `fix-and-lock` at sub-round 1, much cleaner than Phase 11's 6 sub-rounds.)

### Closed: Phase 11 design — reference

(See `docs/duck-log.md` lines 11240-12905 for the full Round 1 design lock + 5 fix-up rounds, Round 2 implementation summary, Round 3 dual independent reviews, and Round 3 fix-up entries. The canonical Round 1 lock is the union of all "Locked decisions (final, supersedes ...)" sections, with later fix-ups taking precedence on conflicts. Convergence pattern: 3 Crits → 2 → 1 → 1 → 0+2 Imp → 0+0+0 = accept-as-final-lock at sub-round 6.)

### Closed: Phase 10 design — reference

Phase 10 collections (Vec(T) + HashMap(K, V) as opaque heap handles + 10 generic builtins + SquidAllocator realloc ABI extension + HashMap K-constraint fixpoint pass + FNV-1a hash + 2 new diagnostics + new `docs/collections.md`) closed via a 4-round Round 1 design cycle (7 Crits → 3 → 1 → 0 → accept-as-final-lock), Codex-led Round 2 implementation (~3478 LOC across 25+7 files), and Round 3 independent reviews from both Claude and Codex with 1 Critical (interpreter substitution ordering bug at `src/interpreter.zig:553-559`) + 5 Importants + 1 coverage Nit applied as inline fix-up. Final test counts: 481/482 default (+56 from baseline 425), 530/532 LLVM (+62 from baseline 468). Both within the locked ±3 acceptance band.

Phase 10 user-visible surface:

- `Vec(T)` and `HashMap(K, V)` as opaque builtin generic types (third generic kind after Phase 8 stdlib enums and Phase 9 fn-generics). LLVM lowering: single `ptr` word per handle (so they fit cleanly in enum payloads). Interpreter representation: pointer to a heap-allocated header struct holding boxed `Value` storage (NOT byte buffers — codegen-byte-equality argument was retracted in Round 1 fix-up #1 per Codex).
- 10 new generic builtins: `vec_new`/`vec_push`/`vec_get`/`vec_len`/`vec_free` and `hashmap_new`/`hashmap_insert`/`hashmap_get`/`hashmap_len`/`hashmap_free`. Push/insert return `unit`, NOT the collection — handles share state by design (Java/Python list-reference model). Aliasing UB documented but not type-system-enforced (same stance as Phase 6's `str_free` ownership rule).
- New generic-builtin first-class mechanism: `Builtin.type_params: []const []const u8` (display names like `&.{"T"}` for Vec ops, `&.{"K", "V"}` for HashMap ops); `BuiltinTypeRef.type_param: u32`; `Type.type_param.owner` widened to `enum { fn_, enum_, builtin_ }` (third owner variant); new `checkGenericBuiltinCallExpr` mirroring `checkVariantCtorExpr` deferred/recheck pattern; new `StaticCheckResult.builtin_call_instantiations: AutoArrayHashMapUnmanaged(*const ast.Expr, BuiltinCallInstantiation)` keyed at call site (parallel to fn_call_instantiations).
- `caller_owner: DeferredHashMapKeyOwner` field on both `FnCallInstantiation` and `BuiltinCallInstantiation` for transitive HashMap K-constraint propagation. `DeferredHashMapKeyOwner = union(enum) { fn_: u32, enum_: u32, none }`.
- `StaticCheckResult.enum_instantiation_sites: ArrayListUnmanaged(EnumInstantiationSite)` recorded once per materialized enum instantiation (deduped), parallel to fn-call and builtin-call instantiation maps. Catches the `enum Box(K) { Wrap(HashMap(K, i64)) } + Box(bool)` rejection.
- New end-of-typecheck `validateDeferredHashMapKeys` fixpoint pass with depth-64 cycle guard (mirrors Phase 9 `CGN_INFINITE_INSTANTIATION` reuse). Walks fn-call + builtin-call + enum-instantiation sites; substitutes type args; classifies each substituted K as concrete-supported / concrete-unsupported / propagated-to-caller-owner; emits `TYP_HASHMAP_UNSUPPORTED_KEY` on rejection.
- `containsCollectionCycleSafe` recursive collection-equality rejection with EnumKey visited stack (mirrors `src/codegen_llvm.zig:1438-1455` Phase 8 pattern). Catches `Option(Vec(i64)) == Option(Vec(i64))` even on recursive enums like `enum Tree(T) { leaf, node(Tree(T)) }`.
- `evalCall(frame, call_expr_ptr, node)` and `evalBuiltin(..., call_expr_ptr)` interpreter signatures so collection-builtin arms can read `check_result.builtin_call_instantiations.get(call_expr_ptr)` for type-arg metadata. The `*const ast.Expr` is the stable map key (cannot be recovered from the by-value `ast.CallExpr`). Round 3 Critical caught a substitution-ordering bug in this path: outer's active context must be used for substitution BEFORE switching `active_fn_decl_index` to callee.
- `runWithIo(io, gpa, module, check_result)` and `run(gpa, module, check_result)` API change. All callers in `src/main.zig` and tests threaded.
- SquidAllocator C ABI extended with `realloc(ptr, old_size, new_size)` field. Phase 6's "alloc + free only" lock retracted as planned; bundled `c_allocator()` singleton wires libc realloc. Internal-only break, all v0 callers use the bundled singleton.
- `runtime/squid_runtime.c`: new `SquidVecHeader` and `SquidHashMapHeader` structs; FNV-1a string hash (`0xcbf29ce484222325ULL` offset basis, `0x100000001b3ULL` prime); open-addressing linear probing with 75% load factor and double-cap rehash; overflow checks before every `cap * elem_size` and `cap * key/value_size` multiplication (Round 3 Codex Important catch).
- Reserved names `Vec` and `HashMap`: redeclaration emits existing `TYP_DECL_REDECLARED` with `reserved_by_stdlib: true` (Phase 8 mechanism).
- 2 new diagnostic codes: `TYP_HASHMAP_UNSUPPORTED_KEY`, `TYP_EQ_UNSUPPORTED_COLLECTION`. Per-phase counts: 4/18/35/3/6 = **66** (was 64).
- `lookupIndex(name) ?u32` helper added to `src/builtins.zig` for stable index keying of builtin generics.
- New `docs/collections.md` source-of-truth: surface, handle semantics + shared-state aliasing, double-free / use-after-free / use-after-handle-free UB callout, runtime ABI, FNV-1a hash spec, allocator-realloc breaking change vs Phase 6, str-key non-ownership rule (descriptors stored, NOT byte copies — Round 3 Codex Important catch corrected the original "copy" wording), zero-sized-type behavior (`Vec(unit)`, `HashMap(_, unit)` skip data buffer alloc), future Result-returning additive variants (`vec_try_push`, `hashmap_try_insert` — NOT replacements per Round 1 fix-up #2 decision #11).

Round 3 fix-up (Phase 10): seven inline fixes applied before commit — (1) interpreter substitution-ordering bug at `src/interpreter.zig:553-566` (substitute against outer context BEFORE switching to callee), (2) docs string-key ownership wording in `docs/collections.md`, (3) C runtime overflow guards in `squid_vec_push` + `squid_hashmap_grow`, (4) `recordHashMapKeyCheck` sig-vs-body context dispatch via new `is_body_context: bool` parameter threaded through `resolveTypeExprIn`, (5) explicit depth-64 cycle guard in `validateDeferredHashMapKeys`, (6) C ABI signature docs corrected with span args, (7) FNV-1a constant docs corrected (`14695981039346656037` not `1469598103934665603`); plus +1 nested-generic HashMap interpreter fixture pinning the Critical fix.

### Closed: Phase 9 design — reference (Phase 10 closure narrative for posterity)

Phase 9 function-level generics (monomorphization) + `Option(T)` synth + 6 stdlib helpers + length-prefix mangling migration is now closed (Round 1 design with Codex `fix-and-lock` twice — original critique then fix-up critique, Round 2 Codex implementation, Round 3 Claude+Codex independent reviews + Claude fix-up applying 3 of 4 coverage gaps inline). Phase 9 landed the Round 1 final lock with the following user-visible surface:

- `fn name<T, U>(args)` declaration syntax. Empty `<>` → `PRS_EXPECTED_IDENT`; trailing comma `<T,>` allowed; missing `>` → new `PRS_EXPECTED_RANGLE`.
- NO turbofish at call sites. Type-arg inference via `expected_hint` + deferred/recheck pass mirroring `checkVariantCtorExpr`. Inference failure → `TYP_CANNOT_INFER_FN_TYPE_ARGS`. User resolves via `let x: T = ...` annotation.
- `Type.type_param` is now tagged with `owner: { fn_, enum_ }`. Mass-edit migration of every `.type_param` site: `formatType`, `equal`, `inferTypeArgs`, `templateSlotsComplete`, `instantiate`, all walkers.
- `StaticCheckResult.fn_call_instantiations: AutoArrayHashMapUnmanaged(*const ast.Expr, FnCallInstantiation)` keyed at call site.
- Lazy codegen monomorphization with `FnKey = (decl_index, type_args)`. `instantiateFn` saves+restores 12 fn-scoped fields plus builder positions via Zig defer. `active_fn_decl_index`/`active_type_args` substitution context. `substitute(...)` wraps every `check_result.typeOf(expr)` read in codegen.
- Recorded `fn_call_instantiations.type_args` substituted through active outer context BEFORE `instantiateFn` lookup (handles `outer<T>` calling `inner<Option<T>>`).
- Length-prefix mangling `sq_<L>_<base>[_<L>_<arg>]*` for both fn names and enum types. Special case: `name == "main" && type_params.len == 0` returns literal `sq_main` (preserves `runtime/squid_runtime.c:8,290` ABI). Phase 5 deferred concern about `_` delimiter resolved.
- Depth-64 unbounded-instantiation guard at `in_flight_fns.items.len >= 64` → new `CGN_INFINITE_INSTANTIATION`. Interpreter relies on `max_recursion_depth` (`src/interpreter.zig:47`) — backend divergence documented in `docs/generics.md`.
- Equality on substituted type-param values: deferred to instantiation; if substituted T doesn't support equality, codegen emits new `CGN_EQ_UNSUPPORTED_AT_INSTANTIATION` (payload uses formatted type strings for lifetime safety).
- Synthetic stdlib enums extended from 2 to 3: Result(T, E) [0], FsError [1], Option(T) [2]. `Option` joins reserved-name list. `examples/option.sq`, `tests/type_check_test.zig`, `tests/interpreter_test.zig`, `bench/matchopt/matchopt.sq` migrated to consume synthetic Option (deleted local decls; mirrors Phase 8 MyResult rename pattern).
- 6 synthetic stdlib generic helpers built as hand-rolled AST in `src/stdlib_decls.zig` (no parser-bootstrap mode): option_unwrap_or<T> [3], option_is_some<T> [4], option_is_none<T> [5], result_unwrap_or<T, E> [6], result_is_ok<T, E> [7], result_is_err<T, E> [8].
- `checkMain` rejects generic `main` via `main_signature_invalid` with new `reason: enum { has_value_params, wrong_return_type, has_type_params }` field.
- LSP hover: new `HoverTarget.type_param_use` walks TypeExpr in params/return/contracts and `LetStmt.type_ann`. Hover on instantiated calls returns substituted signature.
- `ast.isSyntheticDecl` widened to handle both `Decl.fn_` and `Decl.enum_`.
- 4 new diagnostic codes: `PRS_EXPECTED_RANGLE`, `TYP_CANNOT_INFER_FN_TYPE_ARGS`, `CGN_INFINITE_INSTANTIATION`, `CGN_EQ_UNSUPPORTED_AT_INSTANTIATION`. Per-phase counts: 4/18/33/3/6 = **64** (was 60).
- New `docs/generics.md` source-of-truth (language mechanics: declaration syntax, inference algorithm, monomorphization model, mangling scheme, recursion-limit divergence, allowed-operations rule). `docs/stdlib.md` extended with prelude reference (Result, FsError, Option + 6 helpers). `docs/codegen.md` extended with mangling-migration section + `sq_main` exception + substitute-everywhere note.

Round 3 fix-up (this phase): three coverage gaps applied inline before commit — (1) `tests/codegen_test.zig` new "generic mangling emits distinct length-prefixed symbols" test reads emitted `out.ll` and asserts presence of `@sq_9_unwrap_or_3_i64`, `@sq_13_unwrap_or_i64`, and `@sq_main`; (2) `tests/parser_test.zig` new "rejects malformed type parameter punctuation" pins `<T,,U>` → `expected_ident`, `<T U>` → `unexpected_token`, `<T, U)` → `expected_rangle`; (3) `tests/codegen_test.zig` `eq_unsupported` test pinned with `"instantiated_type":"unit"` and `"type_args":["unit"]` JSON field assertions. One Codex Nit deferred to Phase 9.5 (positive nested-substitution fixture; existing infinite-instantiation test exercises the failing path, no observed bug in the success path).

### Strategic context — path to self-hosting

The Zig-hosted compiler is now ~6500 LOC after Phase 9's tagged type-param migration + monomorphization codegen + 6 synthetic generic helpers. The committed plan (see `SQUID.md` "Path to self-hosting") is a **gating sequence of 8 phases (8–15)** that together unlock writing the Squid compiler in Squid itself: `Result(T,E)` ✓ → fn-generics ✓ → collections → imports → string ops → arithmetic/bit ops → fs/process builtins → backend FFI-or-C-source-emit. Phases must land roughly in this order: each unblocks the next.

Where Squid stands at end of Phase 9: in the same complexity class as Rust/Zig on micro-benchmarks, genuinely novel on effects-in-signatures + contracts + LLM-friendly diagnostics, with fn-level generics and a small generic stdlib. Still missing: collections (`Vec(T)` / `HashMap(K, V)`), source-level imports, FFI, threads, closures, traits, references, `*`/`/`/`%`/bit ops, string ops, and most of a real stdlib. Pre-v0 prototype.

### Phase 10 — recommended scope: collections (`Vec(T)` and `HashMap(K, V)`)

Phase 9 unblocked this. With fn-level generics shipping, `Vec.push<T>(self, x)`, `Vec.get<T>(self, i) -> Option(T)`, `HashMap.lookup<K, V>(self, k) -> Option(V)` etc. become writable. The compiler self-hosting path needs token lists, AST node arenas, scope tables, type tables, error lists — all of which want `Vec(T)` and `HashMap(K, V)`. Phase 10 ships the minimum viable set.

Two design questions to settle in Round 1:

1. **Allocator-realloc ABI.** Phase 6 locked the allocator C ABI as alloc + free only (no realloc). `Vec(T).push` needs amortized-realloc semantics. Either widen the `SquidAllocator` C struct to include a `realloc` fn pointer (breaking Phase 6 ABI) or implement push as alloc-new + memcpy + free-old (correct but quadratic without amortized doubling). Lean: extend the C ABI; Phase 6's lock was "minimal v0 ABI," not "permanent."
2. **Equality and hashing for `HashMap(K, V)`.** Squid has no traits / interfaces in v0. Either ship `HashMap` with K constrained to a hardcoded set (`i64`, `str`, certain enum types) at compile time (typecheck-rejects on bad K), or defer `HashMap` to Phase 10.5 / post-traits. Lean: hardcoded K set with a `TYP_HASHMAP_UNSUPPORTED_KEY` diagnostic. Vec is unconstrained; the type-param issue is hash-only.

Other Phase 10 design questions:
3. **C-array vs heap-pointer layout for Vec.** Phase 8 `Result(T, E)` is byte-bag; Vec(T) needs heap-allocated growable array. New runtime ABI for `squid_vec_push` / `squid_vec_get` etc. Or pure-Squid impl using primitive ptr type — but Squid has no ptr type today.
4. **Iteration syntax.** `for x in vec { ... }` would need a new keyword + AST node. Or v0 ships explicit `let i = 0; while i < vec_len(v) { let x = vec_get(v, i); ...; i = i + 1 }` patterns. Lean: explicit while loops in v0; for-loops in Phase 16+ when method syntax lands.
5. **`Vec.push` returning `Result(unit, AllocError)` vs trapping on OOM.** Phase 8's Result + Phase 9's generics mean we can finally express the recoverable-OOM path. But the compiler self-hosting use case wants ergonomic push. Lean: trap on OOM in v0; revisit when fault-injection harness lands.

Phase 10 candidates if Codex pushes back during Round 1: **source-level imports (Phase 11; doesn't unblock collections)**, **string ops (Phase 12; cheap individually)**, or **arithmetic/bit ops (Phase 13)**. Phase 10 is the right next phase; collections are the load-bearing self-hosting unblock.

### Closed: Phase 9 design — reference

Phase 9 closed with fn-level generics (monomorphization) + Option(T) + 6 stdlib helpers + length-prefix mangling. Round 1 design questions resolved:

1. **Declaration syntax** → `<T, U>` between fn name and `(`. Empty `<>` rejected; trailing comma allowed.
2. **Call-site syntax** → NO turbofish. Inference via `expected_hint` + deferred/recheck. User annotates the binding when inference fails.
3. **`Type.type_param` namespace** → tagged with `owner: { fn_, enum_ }` (NOT unified decl_index — Codex Critical caught the `formatType` crash). Verbose but correct.
4. **Mangling** → length-prefix migration `sq_<L>_<base>[_<L>_<arg>]*`. `sq_main` exception preserved for C entrypoint ABI. Phase 5 deferred concern resolved.
5. **Stdlib helper count** → 6 (not 4). Squid lacks unary `!` so `result_is_err(r) := !result_is_ok(r)` is unspellable; ship explicit helpers.
6. **Effect polymorphism** → NO. Open Question #2 in `SQUID.md` stays deferred. Falls out of language scope (Squid has no first-class fn types in v0).

Specific Phase 9 deferrals that Phase 10 should pick up:
- **Positive nested-substitution fixture.** Phase 9 Round 3 deferred this Codex Nit. The infinite-instantiation fixture exercises the failing path of nested generic-fn-calls-generic-fn substitution; the success path is implicitly covered by user-corpus generic fns (`generic_id`, `generic_let_binding`) but no single fixture explicitly demonstrates `outer<T>` calling `inner<Option<T>>` and continuing. Cheap to add when Phase 10 ships its first generic collection method that calls another generic fn.
- **Turbofish call-site syntax.** Phase 9 locked NO turbofish. If Phase 10's collection methods surface real ergonomic pain (e.g., `let x = Vec.empty<i64>()` is awkward without explicit type args), revisit. Possible syntaxes: `::<T>` (Rust), `[T]` (Scala), or parens-after-name `name(T)(args)` (matches enum ctor instantiation). Lean: stay no-turbofish unless Phase 10 forces the issue.
- **`result_unwrap_err<T, E>(r) -> E` stdlib helper.** Not shipped in Phase 9's 6-helper set. Add when concrete demand surfaces (probably when self-hosting parser/typecheck needs to extract error variants).
- **Recursive-enum equality codegen path.** Phase 9 noted in Round 2 implementation that recursive enums fail earlier with `CGN_RECURSIVE_ENUM` before generic equality lowering can run. The eq_unsupported fixture uses `T = unit` instead. If recursive enum support lands (heap-pointer-based representation, see Phase 5 deferrals), revisit whether the equality path is reachable.
- **`option_map<T, U>(opt: Option(T), f: fn(T) -> U) -> Option(U)`.** Blocked on first-class fn types (Phase 16+). Phase 9 deliberately skipped any callback-taking generic helpers because effect polymorphism stays Open Question #2.

### Closed: Phase 8 design — reference

Phase 8 closed with `Result(T, E)` + `FsError` + `read_file -> Result(str, FsError)` + block-form match-arm bodies. Round 1 design questions resolved:

1. **`Result` as stdlib enum vs. compiler-built-in** → synthetic stdlib enum decls auto-prepended at parse-time with `EnumDecl.synthetic` flag. Pre-import-machinery solution; user-spellable as `Result.ok(...)` / `FsError.not_found` without imports.
2. **Error variant shape** → 15 errno-mapped variants + payload-less `other`. Loses strerror text for unmapped errnos (locked v0 regression vs. Phase 6 stderr); future `other(str)` needs an ownership story.

Phase 8 Round 3 fix-up: `src/interpreter.zig:843-844` swapped `error.SystemFdQuotaExceeded` (= ENFILE per Zig 0.16 stdlib) and `error.ProcessFdQuotaExceeded` (= EMFILE) tag mappings to match the FsError variant order. Latent since Phase 6's `fsErrorMessage`. Verified against `/opt/homebrew/Cellar/zig/0.16.0_1/lib/zig/std/posix.zig`.

### Strategic context — path to self-hosting

The Zig-hosted compiler is now ~5500 LOC. The committed plan (see `SQUID.md` "Path to self-hosting") is a **gating sequence of 8 phases (8–15)** that together unlock writing the Squid compiler in Squid itself: `Result(T,E)` → fn-generics → collections → imports → string ops → arithmetic/bit ops → fs/process builtins → backend FFI-or-C-source-emit. Phases must land roughly in this order: each unblocks the next.

Where Squid stands vs Rust/Zig at end of Phase 7: in the same complexity class on micro-benchmarks (latest `zig build bench` numbers in `bench/results.tsv`), genuinely novel on effects-in-signatures + contracts + LLM-friendly diagnostics, but missing fn-generics, collections, FFI, threads, closures, traits, references, `*`/`/`/`%`/bit ops, and most of a stdlib. Pre-v0 prototype.

### Phase 9 — recommended scope: function-level generics (monomorphization)

The single biggest stdlib-ergonomics unlock and a hard prerequisite for Phase 10 collections (`Vec(T)` / `HashMap(K, V)`). Phase 8 shipped `Result(T, E)` as a real generic enum, but every helper a user might want — `unwrap_or<T>`, `is_ok<T, E>`, `map<T, U>`, future `Vec.push<T>` — has to be hand-monomorphized today. Phase 9 fixes that.

Concrete deliverable: a Squid program can declare `fn unwrap_or<T>(opt: Option(T), default: T) -> T { match opt { Option.some(x) => x, Option.none => default } }` and call it with any T. Compiler monomorphizes at call sites and emits one specialized LLVM function per `(fn_decl_index, type_args)` tuple — same machinery the existing enum-decl-level generics already use (`src/type_check.zig:1594-1614` `inferTypeArgs` / `instantiateType`; `src/codegen_llvm.zig:1030+` `EnumKey` instantiation cache).

What Phase 9 leverages from existing code:
- `Type.type_param` already exists at `src/type_check.zig:30+` (keyed by `decl_index` + `param_index`). The "decl_index" today means enum-decl-index; Phase 9 widens to mean either-fn-or-enum. Likely a tagged-union key or a separate `fn_type_param` variant.
- `inferTypeArgs` (`src/type_check.zig:1598+`) already walks template/actual pairs and fills slots. Already generic-shaped; reuse with the fn-decl-index keying.
- `materializeKnownSlots` and `instantiateType` already do the substitution.
- Codegen `EnumKey = (decl_index, type_args)` instantiation pattern (`src/codegen_llvm.zig:1030+`) maps directly to `FnKey = (fn_decl_index, type_args)` for monomorphization.
- Existing recursion detection (`src/codegen_llvm.zig` in-flight stack + structural key) handles mutually-recursive generic instantiations.

Two design questions to settle in Round 1:

1. **Syntax.** `fn unwrap_or<T>(opt: Option(T), default: T) -> T` (angle brackets) or `fn unwrap_or(T)(opt: Option(T), default: T) -> T` (parens like enum decls)? Squid uses parens for enum type params (`enum Option(T)`), so parens-after-name has consistency. But `fn name(T)(args)` reads as two parameter lists and is harder to scan; `<>` is conventional and lexer-distinguishable. Lean: `<>`.
2. **Effect polymorphism.** A generic fn taking a callback `fn each<T>(xs: Vec(T), f: fn(T) -> unit !?) -> unit !?` would need to express "the effects of `each` are the effects of `f`." That's effect polymorphism — Open Question #2 in `SQUID.md`. Lock for Phase 9: **NO effect polymorphism in v0 fn-generics.** Every fn declares its own effect set; effects do not vary with type args. This restricts which generic fns are writable (`unwrap_or` works because it has no callbacks; `each` doesn't) but keeps the typecheck change tractable. Effect polymorphism stays the SQUID.md Open Question #2 for post-v0.

Other Phase 9 design questions:
3. **Type-arg inference vs. explicit.** Should `unwrap_or(some_opt, 0)` infer T from the args, or require `unwrap_or<i64>(some_opt, 0)`? The existing variant-ctor inference already handles this for enum ctors (`src/type_check.zig:1143-1189`). Reuse the same inference pass for fn calls; allow explicit `<T>` syntax as override / disambiguation. The existing `cannot_infer_variant_type` diagnostic generalizes to `cannot_infer_type_args`.
4. **Where do generic fns live?** User-declared in `.sq` files (file-level generic fns). For stdlib, options:
   - (a) Built-in compiler-known names (like `c_allocator`, `print`) — but those are non-generic.
   - (b) Synthetic stdlib `.sq` source prepended like Phase 8's synthetic enums. `src/stdlib_decls.zig` would gain synthetic FnDecls for `unwrap_or<T>`, `is_ok<T, E>`, `is_err<T, E>`, etc.
   - (c) Wait for Phase 11 imports and ship `std/option.sq`, `std/result.sq`.
   Lean: (b). Synthetic FnDecls compose with Phase 8's synthetic-decl pattern, get the same `synthetic: bool` flag, hide from formatter / S-expr output via the visible-decls helper. First v0 stdlib fns: `unwrap_or<T>` (Option), `result_unwrap_or<T, E>` (Result), `is_ok<T, E>`, `is_err<T, E>`. Maybe also `option_is_some<T>` / `option_is_none<T>`.
5. **Generic interaction with contracts** (Phase 4.6). A generic fn can have `requires` and `ensures` clauses that reference type params. The contract evaluator already runs against value-typed args; type substitution at instantiation time should make this transparent. Verify: `fn unwrap_or<T>(opt: Option(T), default: T) -> T requires <something>`.
6. **Generic interaction with defer** (Phase 7). Generic fns with `defer` — straightforward; defer fires per instantiation as today.
7. **Mangled fn names in LLVM.** `unwrap_or<i64>` vs `unwrap_or<str>` vs `unwrap_or<Option(i64)>` need distinct LLVM symbols. Reuse the enum-mangling scheme (`Foo_i64`, `Foo_str`, etc.) from Phase 5 (`docs/codegen.md`). Already noted as a deferral: "Mangled type names with safer delimiter than `_`" — Phase 9 might want to switch to `@` or length-prefix preemptively if generic fns expose collision risk faster than enums did.
8. **Recursion across instantiations.** `fn foo<T>(x: T) -> T { return foo<T>(x) }` is direct recursion in the same instantiation; cache-then-emit (existing pattern) handles it. `fn foo<T>(x: T) -> T { return foo<Option(T)>(...) }` produces unbounded instantiation; reject as `CGN_INFINITE_INSTANTIATION` or similar.
9. **Test corpus expansion.** Need at least: parse fn-generic decl, typecheck instantiation, type inference, explicit type args, generic call inside generic fn, generic-to-generic call cycle, generic fn with `match`, generic fn with `defer`, generic fn with contracts, codegen monomorphization parity.

Specific Phase 9 candidates if Codex pushes back during Round 1: **collections (Phase 10 candidate, blocked on fn-generics so really Phase 10+)**, **source-level imports (Phase 11; bigger)**, or **the small `*`/`/`/`%`/bit-ops expansion (Phase 13; doesn't unblock self-hosting)**. Phase 9 is the right next phase; Codex confirm or push back.

### Closed: Phase 8 design — reference

Phase 8 closed with `Result(T, E)` + `FsError` + `read_file -> Result(str, FsError)` + block-form match-arm bodies. Round 1 design questions resolved:

1. **`Result` as stdlib enum vs. compiler-built-in** → synthetic stdlib enum decls auto-prepended at parse-time with `EnumDecl.synthetic` flag. Pre-import-machinery solution; user-spellable as `Result.ok(...)` / `FsError.not_found` without imports.
2. **Error variant shape** → 15 errno-mapped variants + payload-less `other`. Loses strerror text for unmapped errnos (locked v0 regression vs. Phase 6 stderr); future `other(str)` needs an ownership story.

Specific Phase 4 deferrals that the next phase should pick up:
- **`cannot_infer_variant_type` JSON still borrows source slices** — Claude Round 4 review flagged this. Other kinds were widened to arena-owned snapshots; this one was missed. Cheap follow-up.
- **`pattern_arity_mismatch` text emitter has a tiny redundancy** — message uses arena-owned `x.enum_name`/`x.variant_name`, but secondary block slices source for the same variant. Functionally fine; cosmetic.
- **No JSON-validity test in the suite** — `tests/cli_test.zig` uses substring matches. Adding `std.json.parseFromSliceLeaky` smoke for one canonical case would catch malformed JSON regressions.

Specific Phase 4.5 deferrals that a future phase should pick up:
- **Generic parenthesized-expression comments** — formatter only recovers the statement-level binary case (`return (a + // c\nb)`). Comments in other parenthesized positions get demoted to the next valid binder slot. Clean fix is a `ParenExpr` AST node so grouping spans survive parsing. See `docs/fmt.md` "Limitations".
- **Multi-file fmt mode** — `squidc fmt src/` not supported in v0; one file per invocation.
- **Block comments `/* */`** — not lexed; deferred until there's a real need.
- **Width-aware formatting** — rule-based v0 may want a Wadler/Leijen-style document IR if generics make argument lists unreadable. Migration cost discussed in `docs/fmt.md`.
- **`runSquidcStdin` sequential pipe drain** — fine for current outputs; switch to concurrent pipe draining if a future test exercises large stderr.

Specific Phase 4.6 deferrals that a future phase should pick up:
- **Static verification via SMT** — runtime-only in v0. A future static prover (Dafny/Spark-style) would consume the same `ContractClause` AST.
- **Quantifiers (∀ / ∃)** — predicates are scalar boolean expressions only. Adding quantifiers needs a constraint-solver-grade backend.
- **`&&` / `||` boolean operators** — multi-clause implicit-AND covers conjunction; disjunction needs the operators (defer until real demand surfaces).
- **`old()` for two-state postconditions** — Squid is value-semantics-only across calls today; nothing mutates that needs `old()`. Revisit if/when reference semantics arrive.
- **Contracts on closures / traits / classes** — Squid has none of those constructs.
- **Release-mode contract elision** — always-on at runtime by design. A `--no-contracts` flag would be a footgun without strong static-prover backing.
- **Predicate failure span below clause level** — multi-clause provides user-controllable grain; sub-expression blame would need a richer evaluation outcome shape.
- **`evalContracts` ensures-skip on body fall-through** — `interpreter.zig:182` returns `.value = .unit` when body completes without `return`, silently skipping ensures. Reachable only for unit-returning fns; structurally fine; worth a one-line clarifying comment in a future cleanup.
- **`collectEffectsInExpr` rebuilds fn_table per call** — O(decls × clauses) work. Lift the table to the typechecker arena for O(decls + clauses).

Specific Phase 4.7 deferrals that a future phase should pick up:
- **Declaration-site hover for params, let-bindings, and type names** — locked v0 scope skips these. Use sites are covered through Expr hover. Adding them needs a small AST walk extension (see `docs/lsp.md` "Hover scope").
- **Notifications-with-id null response** — current `didOpen` / `didChange` / `didClose` / `initialized` handlers send a null result if the client supplies an id (LSP spec says these are notifications and shouldn't carry one). Spec-compliant clients are unaffected; demote to no-op for spec-purist polish.
- **`logMessage` JSONL `ts` field** — currently always `0`. A 5-line patch to call `std.time.milliTimestamp()` would materially improve debug signal.
- **`MarkupContent` hover** — plaintext only in v0. Markdown hover with code fences would be a small future addition.
- **Incremental document sync** — Full sync only in v0. Acceptable for current file sizes.
- **`textDocument/definition`, `textDocument/references`, `textDocument/rename`, `textDocument/completion`, `textDocument/semanticTokens`** — none in v0. See `docs/lsp.md` "Limitations" for the full list.
- **Variant ctor hover non-instantiated case** — when the ctor has no inferred type at the position (rare; happens if the surrounding context is itself errored), hover falls back to the variant signature. Could expose better info if `StaticCheckResult` retained partial inference results on errored expressions.

Specific Phase 5 deferrals that Phase 6 should pick up:
- **HTTP prototype / `read_file` implementations** — historical note: the old bare HTTP prototype was quarantined in Phase 25 R2a, while `read_file` later became the Result-returning filesystem builtin. `CGN_BUILTIN_NOT_SUPPORTED` remains only as an internal codegen fallback.
- **Codegen parity for `while`/assignment, multi-payload enum layout, `str` payload byte-bag offsets, `now`-as-callable.** Round 1 IR-shape lock covers all of these; Round 4 corpus pins fib/option/print/contracts/overflow/shadow. Future fixtures with deterministic stdout would close the gap.
- **Multi-clause contract span selection at codegen.** Codegen iterates clauses in source order and fires on the first violation, matching the interpreter; a fixture that pins second-clause-failure span at codegen would harden the parity.
- **Args-snapshot `ensures result == n` after param mutation.** Squid has assignment; codegen reads ensures predicates from immutable `%args.<name>` allocas. Already correct (`src/codegen_llvm.zig:308-325, 388-399`); a parity fixture would lock it explicitly.
- **Byte-equality `squidc compile` vs `squidc check` JSON.** Both subsystems share `diagnostics_json.writeAllJson`, so output is identical today. A regression would surface as substring mismatch in current tests; full byte equality is a stricter pin.
- **Object-file emission via `LLVMTargetMachineEmitToFile`.** v0 emits text IR (`.ll`); user / harness shells out to `clang`. Object-file emission would skip the link-tool dependency.
- **JIT execution.** Future iteration speed for benchmarks if the AOT compile→link→run loop becomes the bottleneck.
- **Multi-file linking.** File = module per `SQUID.md`; multi-file `import` machinery isn't in v0. Phase 6+ when imports arrive.
- **Recursive enum support.** Currently rejected at codegen with `CGN_RECURSIVE_ENUM`. A heap-pointer-based representation (Box(Self)) is the standard fix; needs a stable allocator story first.
- **Mangled type names with safer delimiter than `_`.** Theoretical collision risk if a user names an enum `Foo_Bar`. ASCII identifiers + no `Foo_Bar`-style names in current corpus, so no observed bug; switch to `@` or length-prefix in Phase 6.
- **`lowerCall` defensive `unreachable` → diagnostic.** Currently `unreachable` if neither user-fn nor builtin lookup matches at codegen. Frontend guarantees it's unreachable, but a future typecheck regression would silently abort instead of producing a clean diagnostic. Cheap one-line change.
- **Static contract verification (SMT).** Already deferred from Phase 4.6; flagged again here because Phase 5's runtime asserts are the executable spec, not a substitute for proof.

Specific Phase 6 deferrals that Phase 7+ should pick up (✓ = closed in Phase 7):
- ✓ **`defer` keyword.** Closed in Phase 7. Frame-owned defer stack with per-defer `binding_mark` capture for lexical-scope-correct firing under shadowing; LIFO across nested scopes; AFTER successful ensures; ALL traps skip defers.
- **`Result(T, E)` and builtins-returning-enums.** `read_file` is fail-fast in v0 (locked as **temporary trap model**). The structural fix requires builtins to be able to return user/stdlib enum types; today `BuiltinTypeRef` is primitives-only (`src/builtins.zig:4-9`). Until then, `read_file` exits-on-error (matched byte-for-byte across interpreter/codegen via libc `strerror`).
- **Function-level generics.** Required for `unwrap_or<T>`, `Vec(T)`, `Map(K,V)`. Phase 6 stdlib is monomorphic-only (every alloc-returning builtin is fixed at `str`).
- **Collections.** `Vec(T)` / `Map(K,V)` blocked on fn-generics + an allocator-realloc ABI (Phase 6 ABI is alloc/free only).
- **HTTP stdlib.** Bare HTTP is not in the v0 stdlib surface; the old prototype was removed in Phase 25 R2a. TLS dependency story remains the gating cost for any future namespaced HTTP module.
- **Source-level `import`.** `file = module, explicit imports, no globs` (`SQUID.md:23`) is locked but unimplemented. Phase 6 stdlib lives as builtins (compiler-known names in `src/builtins.zig`), not as `.sq` files in a `std/` directory.
- **POSIX-direct interpreter `read_file`.** Today the interpreter calls `std.Io.Dir.cwd().readFileAlloc` and maps Zig errors to errno via a hardcoded `fsErrorMessage` table (`src/interpreter.zig:701-732`); the C runtime calls `fopen`+`fread`+`strerror(errno)`. Errors not in the mapping table fall back to `@errorName(err)` with no errno → silent parity divergence. The Round 3 fix-up covered the common cases (ENOENT, EISDIR, EACCES, ENOTDIR, ENAMETOOLONG, ENOMEM, EIO, EMFILE, ENFILE, ELOOP, ENOSPC, EBUSY, EFBIG, ENODEV, EEXIST). Bypassing Zig's high-level fs API and calling POSIX `open`/`read` directly would let interpreter capture the real errno.
- **MaxRSS: 9G in interpreter test summary.** New since Phase 6. Likely Debug GeneralPurposeAllocator overhead × `readFileAlloc(.limited(maxInt(usize)))` upper bound (`src/interpreter.zig:570`). Not a leak; tightening the limit to a fixture-sized constant should drop it. Cosmetic but worth investigating.
- **Bench oracle.** `bench/run.zig` uses Squid's stdout as the de-facto oracle for cross-language byte-equality. Adding `bench/<name>/expected.txt` would be more honest. Defer; bench is manual / CI-skipped.
- **`alloc_failed` codegen parity fixture.** Triggering ENOMEM-on-malloc in a test is platform-dependent. Defer until a fault-injection allocator is wired.
- **Drop unused `span_start`/`span_end` from trap C ABI.** OOB and alloc-failed traps accept span fields but discard them. Cosmetic; touches both codegen call sites and runtime signatures.
- **`__attribute__((noreturn))` on trap helpers.** Codegen quality only.
- **`docs/benchmarks.md` exact-flag documentation.** Should mention `clang -O2`, `cc -O2`, `rustc -O`, `zig -OReleaseFast`. One-line change.
- **`bench/results.tsv` placeholder.** Currently committed empty/schema-only; first manual `zig build bench` run will populate it. Adding a `# placeholder; run zig build bench` header would help newcomers.
- **`squid_fs_error` `int` cast on `pathlen` for `%.*s`.** Risky only for `pathlen > INT_MAX`. Real exposure is zero; cosmetic.

Specific Phase 7 deferrals that Phase 8 should pick up:
- **Ensures-skip on unit-fn fall-through (Phase 4.6 errata, surfaced again in Phase 7 Round 3).** `callFunction` runs ensures only on the `.returning` outcome (`src/interpreter.zig:189-201`). A unit-returning fn that falls off the end with `ensures false` silently passes ensures and fires its defers. Same in codegen — `lowerFn`'s tail at `src/codegen_llvm.zig:380-385` emits `ret void` without ensures checks. Fix needs a definition of `result` for fall-through (presumably `.unit`) and a callFunction reorder that runs ensures on both paths. Out of Phase 7 scope; documented in `docs/contracts.md` and `docs/defer.md` as the v0 trap model.
- **Block-form `defer { ... }`.** Phase 7 ships single-expression form only. Block form would let users group multiple cleanups under one defer; not blocking the v0 stdlib pattern. Defer until concrete demand.
- **`errdefer` / error-conditional cleanup.** Blocked on `Result(T, E)` (no error union type yet). Revisit post-Result.
- **Codegen IR consolidation (shared exit block).** Phase 7 duplicates defer IR per return site (`src/codegen_llvm.zig:481-495`). A single function-exit block with a shared defer-firing sequence would shrink IR for fns with many returns. No measured perf impact in the v0 corpus; defer until IR size becomes a concern.
- **Defer + while + early return + defer + nested if-else with mixed paths fixtures.** Codex Round 3 Important #4. Existing six fixtures cover the dominant shapes; combinatorial coverage is incrementally valuable but not load-bearing. Phase 8 cleanup.
- **Hover for the `defer` keyword itself in LSP.** Phase 7 only adds hover to expressions inside the deferred body, matching the rest of the language (no hover for `let`/`return`/`if`/`while`/`match` keywords). Defer until hover-on-keyword lands generally.

Specific Phase 8 deferrals that Phase 9 should pick up:
- **Fn-level generics.** `Result(T, E)` is now a real type but generic helpers like `unwrap_or<T>` / `map<T, U>` cannot be written. Every error-handling pattern still requires per-T helper fns. The biggest stdlib-ergonomics unlock; needed before `Vec(T)` / `HashMap(K,V)` (Phase 10). Round 1 of Phase 9 design proposal in next session.
- **`errdefer` / error-conditional cleanup.** Now unblocked by Phase 8 (Result exists). Bundle-or-defer-decide in Phase 8.5 vs. Phase 9 design. The block-form match arm partially substitutes (`Result.err(_) => { defer cleanup; ... }`).
- **Block expressions outside match arms.** `let x = { let y = ...; y + 1 }` is still illegal; only match-arm bodies got block form in Phase 8. Phase 9+ if user demand surfaces; locked v0 limitation.
- **`other(str)` payload on `FsError`.** v0's payload-less `other` drops the `strerror` text for unmapped errnos. Real ergonomic regression vs. Phase 6's `runtime error: fs_error: <path>: <strerror>` line; locked because of ownership/lifetime ambiguity for the str (next-strerror-call-overwrites vs. allocator-allocated). Future fix needs a clear ownership story tied to fn-generics or owned-string semantics.
- **fd-quota-exhaustion fault-injection fixtures.** Round 3 caught (and fixed) the `SystemFdQuotaExceeded` ↔ `ProcessFdQuotaExceeded` swap that was latent since Phase 6's `fsErrorMessage`. The corrected mapping is tested only by-construction (variant order pinned in `tests/stdlib_test.zig`); a true regression test requires fault-injection (fork-and-rlimit) which is platform-flaky. Add when a fault-injection harness lands.
- **Block-arm coverage nits (Codex Round 3).** `enum FsError { ... }` reserved-name JSON test (generic with Result; cosmetic add); LSP no-relatedInformation case for reserved-redeclaration; zero-statement block-arm body `{ 1 }` edge case (currently `.block`, not `.expr`); explicit pin of arm.span being whole-arm for trailing-expression mismatch. All polish.
- **`squid_fs_error` runtime helper deletion.** `runtime/squid_runtime.c`'s `squid_fs_error` was removed in Phase 8 since `read_file` no longer traps for fs errors. Document in `docs/codegen.md` as part of the runtime ABI cleanup. Trivial; verify no other call sites.
- **`docs/result.md` "Phase 8 breaking changes" cross-link.** Add a one-line cross-link in the new `docs/result.md` to the BuiltinTypeRef shape change (closed enum → tagged union). Cosmetic.

## Phase 4 acceptance criteria — closed

All ten acceptance criteria from the Phase 4 Round 1 lock are covered by `tests/cli_test.zig` (16 cases), `tests/type_check_test.zig` (52 cases — added 2 payload-sensitive tests), and the new `tests/diagnostics_codes_test.zig` (5 cases pinning all 53 stable codes). See `### Claude (Round 4 — fix-up in response to Codex review)` in `docs/duck-log.md` for the final test-count table and which Codex Round 4 callouts were resolved.

## Phase 4.5 acceptance criteria — closed

All locked Phase 4.5 acceptance criteria covered:
- Lexer side-channel `LexResult.comments` populated, parser tests unchanged (4 new lexer cases).
- `squidc fmt` four modes (stdout/--check/--write/--stdin) with locked exit codes (8 new CLI cases).
- 17 corpus fixtures under `tests/cases/fmt-valid/` (12 comment-preservation positions + 1 unformatted_fib + 4 added Round 4: leading-before-stmt, leading-between-decls, comment_in_call_arg_list, comment_in_type_arg_list, comment_in_pattern_binding_list).
- 17 per-construct unit tests + 17 byte-asserted comment-preservation tests + 4 acceptance-shape tests + 2 idempotency walking property tests over `examples/` and `tests/cases/fmt-valid/`.
- `docs/fmt.md` source-of-truth reference for the formatter.
- `examples/option.sq` reformatted to canonical vertical enum (still produces 49 at runtime).

Test count delta: 175 → 230 (+55 across Phase 4.5: +4 lexer, +8 cli, +43 formatter).

## Phase 4.7 acceptance criteria — closed

All locked Phase 4.7 acceptance criteria covered:
- Shared structured-diagnostic layer (`src/diagnostics.zig`) with per-kind builders consumed by both `src/diagnostics_json.zig` (CLI) and `src/lsp.zig` (LSP). Phase 3 text renderer unchanged.
- New `src/source_map.zig` helper: `LineStarts.build`, `byteToPosition`, `positionToByte` with utf-8 / utf-16 / utf-32 encodings, surrogate-pair-aware. Formatter migrated to consume this; LSP uses utf-16.
- `StaticCheckResult.expr_types: AutoArrayHashMapUnmanaged(*const Expr, *const Type)` + `typeOf` accessor. Arena-backed; replace-on-write semantics for variant inference re-types.
- `src/lsp.zig` LSP server (~1170 LOC): JSON-RPC 2.0 framing, lifecycle (initialize / initialized / shutdown / exit) with -32002 / -32099 gates, Full document sync, push diagnostics on every didOpen/didChange/didClose, hover with HoverTarget tagged union (Expr / fn_name / enum_name / variant_ctor) and CallExpr.callee + VariantCtorExpr.enum_name/variant_name special cases, formatting via `src/formatter.zig:format` with refusal-on-lex-or-parse-errors.
- `squidc lsp [--log <path>]` CLI subcommand; usage updated to per-mode listing for `fmt` flags too.
- 26 LSP test cases in `tests/lsp_test.zig`: subprocess end-to-end (initialize, lifecycle, diagnostics for lex/parse/type/effect, didChange re-publish, didClose clear, hover for int_lit/fn-name/no-typed-node/variant-ctor, formatting canonical and parse-error, EOF-with-and-without-shutdown, post-shutdown -32099, decl_redeclared with relatedInformation, non-ASCII UTF-16 surrogate-aware position) + 4 direct-unit `findHoverTarget` tests.
- `docs/lsp.md` source-of-truth reference (CLI, transport, lifecycle, capabilities, doc state, diagnostic shape, hover scope, formatting refusal contract, position encoding rationale, protocol error catalogue, minimal Neovim/VS Code config snippets, debug log format, locked v0 limitations).

Test count delta: 230 → 256 (+26 LSP cases).

## Phase 5 acceptance criteria — closed

All locked Phase 5 acceptance criteria covered (per the Round 1 design lock + Codex's Round 1 fix-and-lock + Round 4 fix-up):
- LLVM-C bindings via `@cImport` (LLVM 18+, opaque-pointer APIs only — `LLVMBuildLoad2`/`Call2`/`StructGEP2`/`GEP2`/`InBoundsGEP2`).
- `src/codegen_llvm.zig` (1083 LOC) lowers fns, enums (byte-bag layout `{ i32 tag, [N x i64] payload }`), match (alloca + StructGEP2 + GEP2 + bitcast + Load2), contracts (entry-block `%args.<name>` snapshots + `requires`/`ensures` flip `use_arg_snapshots`), checked arithmetic (`llvm.sadd.with.overflow.i64` etc → `squid_integer_overflow`), strings (private constant globals + `squid_str_eq` runtime call), builtin lowering (`print` / `now` real; the old HTTP prototype / `read_file` → `CGN_BUILTIN_NOT_SUPPORTED` at the time), recursion detection (in-flight stack + structural `(decl_index, type_args)` key).
- `src/codegen.zig` comptime-gates between `codegen_llvm.zig` (real) and `codegen_stub.zig` (stub returning `error.LlvmBackendDisabled`) based on `build_options.with_llvm`.
- `runtime/squid_runtime.c` (54 LOC): `squid_print`, `squid_print_i64`, `squid_now`, `squid_contract_violation`, `squid_integer_overflow`, `squid_str_eq`, real C `int main()` wrapper calling `extern int64_t sq_main(void)` — preserves exit-0-with-i64-stdout parity vs `squidc run`.
- 4 new diagnostic codes: `CGN_BACKEND_DISABLED`, `CGN_BUILTIN_NOT_SUPPORTED`, `CGN_RECURSIVE_ENUM`, `CGN_LLVM_VERIFY_FAILED` — pinned by `tests/diagnostics_codes_test.zig` + count assertion.
- Interpreter parity at the time: `print` writes to stdout via threaded `Io`, `now` returns monotonic ns, and unsupported stdlib prototypes used a runtime unsupported-builtin fallback that was removed in Phase 25 R2a with the old HTTP prototype.
- `squidc compile [--format=json|text] <file.sq> [-o <output.ll>]` registered. Frontend errors emit identical JSON to `squidc check`. Default output path = input path with `.sq` → `.ll`.
- `build.zig` LLVM discovery via `llvm-config` (`--includedir`, `--libdir`, `--libnames core analysis bitwriter`, `--bindir`, `--ldflags`); honors `LLVM_CONFIG` env var. Module aliasing was infeasible under Zig 0.16 (Codex Round 2 deviation: same-module comptime branch in `src/codegen.zig` instead).
- Separate `squidc-codegen-tests` artifact at `test_optimize` so `zig build -Dwith-llvm=true test` doesn't cliff on Debug interpreter.
- `tests/codegen_test.zig` (gated): 11 cases (fib/option/print/3 contract+overflow + builtin_shadowed parity + 2 codegen-error rejection + frontend-error pipeline parity), per-fixture `squidc compile` → `clang … runtime/squid_runtime.c` → byte-equal stdout/stderr/exit vs `squidc run`.
- `docs/codegen.md` (355 LOC) source-of-truth: IR shape, type-lowering table, contract emit, runtime ABI, build instructions, opaque-pointer notes, locked v0 limitations.

Test count delta: 295 → 309 default / 318 LLVM (+14 / +25 — 2 of the LLVM cases are explicit `-Dwith-llvm=false` skip-tests).

## Phase 6 acceptance criteria — closed

All locked Phase 6 acceptance criteria covered (per the Round 1 design lock + Codex's Round 1 fix-and-lock + Round 3 cross-review fix-up):
- New primitive type `allocator` (lowercase). `Type.allocator_` variant, `BuiltinTypeRef.allocator_` variant. Resolved as a primitive type-name alongside `i64`/`bool`/`str`/`unit`. LLVM lowering: opaque `ptr`, pass-by-value (single register copy).
- 8 stdlib builtins in `src/builtins.zig`: `c_allocator() -> allocator` (zero-arg constructor; pure), `str_len(s)`, `str_at(s, i)` (byte at index), `int_to_str(a, n) !alloc`, `str_concat(a, x, y) !alloc`, `str_slice(a, s, start, end) !alloc` (half-open `[start, end)`), `str_free(a, s) !alloc`, `read_file(a, path) -> str !fs !alloc` (signature change vs Phase 5).
- The old HTTP prototype was removed from `src/builtins.zig` during the Phase 25 v0 quarantine. `!net` remains a reserved effect with no v0 stdlib builtin.
- C runtime `runtime/squid_runtime.c` (260 LOC): `SquidAllocator` struct (alloc/free fn pointers, no realloc), `squid_c_allocator()` returns address of static singleton wrapping libc malloc/free, 7 string/file helpers, fail-fast trap helpers (`squid_str_oob_at`, `squid_str_oob_slice`, `squid_alloc_failed`, `squid_fs_error`).
- Locked stderr trap formats (byte-equal interpreter ↔ codegen): `runtime error: str_at oob: index <i> len <n>`, `runtime error: str_slice oob: start <s> end <e> len <n>`, `runtime error: alloc_failed`, `runtime error: fs_error: <path>: <strerror>`.
- Interpreter `fsErrorMessage` (`src/interpreter.zig:701-732`) routes Zig fs errors through POSIX errno values + libc `strerror`, guaranteeing byte-equality with the C runtime's `strerror(errno)` for the mapped error set (ENOENT, EACCES, EISDIR, ENOTDIR, ENAMETOOLONG, ENOMEM, EIO, EMFILE, ENFILE, ELOOP, ENOSPC, EBUSY, EFBIG, ENODEV, EEXIST). Errors outside the mapping fall back to `@errorName(err)` (parity gap; logged as Phase 7 errata).
- Ownership precondition documented (`docs/stdlib.md`): `str_free` is valid only on allocator-returned strings, NOT type-system-enforced.
- No new diagnostic codes (counts stay 4/17/32/3/4 = 60). Allocator-arg requirements fall out of standard parameter checking; effect-check already enforces `!alloc` propagation.
- Benchmark corpus: `bench/{fib,sum,matchopt,wordcount,scan}/` × 4 implementations (Squid + C + Rust + Zig) + `bench/run.zig` harness (compiles each, runs N=5, picks min wall-clock + peak RSS, asserts stdout byte-equality across all 4 impls, writes `bench/results.tsv`). Wired as `zig build bench` step gated on `-Dwith-llvm=true`; NOT run by `zig build test`. `bench/results.tsv` is schema-only until a manual run populates it.
- New docs: `docs/stdlib.md` (signatures, ownership preconditions, runtime-error catalog, temporary-trap-model rationale, char-literal absence note); `docs/benchmarks.md` (methodology + results table + narrative); `docs/codegen.md` extended with "Phase 6 stdlib runtime ABI" section.
- New corpus fixtures: `tests/cases/codegen-parity-all/{stdlib_int_to_str,stdlib_str_concat,read_file_success,read_file_missing,read_file_isdir,str_at_oob,str_slice_oob,allocator_passthrough}.sq` + `read_file_fixture.txt`.
- New `tests/stdlib_test.zig` with 6 cases (builtin table shape, allocator type formatting, pure str ops, alloc roundtrip-and-free, read_file success, read_file ENOENT).

Test count delta: 309 default → 335 default (+26: 0 lex + 0 parse + 9 interp + 0 cgn-codes + 2 effect + 4 type + 5 cli + 6 stdlib + 0 fmt + 0 lsp); 318 → 354 LLVM (+36: same +26 default plus +10 codegen cases — read_file success/missing/isdir, str_at_oob, str_slice_oob, allocator_passthrough, str_concat, int_to_str, scan benchmark, and the new isdir + OOBs + passthrough added in Round 3 fix-up).

## Phase 4.6 acceptance criteria — closed

All locked Phase 4.6 acceptance criteria covered:
- New keywords `requires`, `ensures`, `result` reserved in lexer + token. Parser produces `Expr.result_ref` for `kw_result` in expression position.
- AST: `FnDecl.contracts: []const ContractClause` (single tagged slice, source order preserved). `ContractKind { requires_, ensures_ }`. `ContractClause { kind, expr, span }`.
- Parser: contracts between return type and body's `{`. Single-line constraint enforced (newline between keyword and predicate is a parse error). Trailing comments after a clause work via the existing comment side-channel.
- Type-check: predicate must be `bool` (`TYP_CONTRACT_NOT_BOOL`), predicate must be pure (`TYP_CONTRACT_HAS_EFFECTS`), `result` only in ensures (`TYP_RESULT_OUTSIDE_ENSURES`).
- Effect collector (`effect_check.collectEffectsInExpr`) used for purity check.
- Interpreter: args snapshot on entry → `requires` against snapshot → body → `ensures` against snapshot+`result` (frozen-args postcondition semantics). New runtime-error kind `contract_violation` with `contract_kind` tag.
- Formatter: contract clauses on their own lines at fn-indent + 4; `{` pushed to fn-indent line when contracts present.
- LSP: `fnSignature` includes contract clauses in plaintext hover. Hover on `result` returns fn return type. Hover on contract predicate expression returns its inferred type. New TYP codes flow through `src/diagnostics.zig` with no new LSP diagnostic code.
- CLI: `squidc check` JSON for the 3 new codes (with `clause_kind`, `actual`/`effects` fields). `squidc run` text-renders `contract_violation` with `requires`/`ensures` distinction. `squidc parse` output includes `(contracts (requires <expr>) (ensures <expr>) ...)` after `(effects ...)`.
- Corpus fixtures: `tests/cases/fmt-valid/contracts_basic.sq`, `contracts_multi_clause.sq`, `contracts_with_leading_comment.sq`, `contracts_with_trailing_comment.sq` — all canonical, picked up by the formatter idempotency walk.

Test count delta: 256 → 295 (+39 across Phase 4.6: +1 lexer + +7 parser + +6 interpreter + +7 type-check + +5 cli + +6 lsp + +7 formatter).

## Phase 7 acceptance criteria — closed

All locked Phase 7 acceptance criteria covered (per the Round 1 design lock + Codex's Round 1 fix-and-lock + Round 3 cross-review fix-up):
- New keyword `defer` reserved in lexer + token. AST `Stmt.defer_: DeferStmt` variant; `DeferStmt = struct { expr: *const Expr, span: Span }`. Re-exported from `src/squid.zig`.
- Parser: `parseDeferStmt` consumes `kw_defer` then one expression via `parseExpression`. `defer return X` produces the locked two-error shape (`PRS_EXPECTED_EXPRESSION` + `PRS_EXPECTED_STATEMENT_TERMINATOR` at the same `return` token); no defer-specific recovery.
- Type-check: `walkStmt` `.defer_` arm checks the deferred expression as an expression-statement; value discarded. No new TYP code.
- Effect-check: `walkStmt` `.defer_` arm propagates the deferred expression's effects to the enclosing fn's effect-set. No new EFF code.
- Interpreter: **frame-owned** defer stack (`Frame.defers: ArrayListUnmanaged(DeferEntry)`); `DeferEntry` carries `expr` + `binding_mark` (Round 3 fix). `evalFnBody` split from `evalBlock` keeps body bindings live through ensures. `callFunction` order: requires → body → ensures → defers (LIFO across all enclosing scopes) → return. `Outcome.err` skips defer firing entirely (trap-skips-defer). `fireDefers` restores `frame.bindings.items.len` to each defer's `binding_mark` before evaluation (lexical-scope-correct under let-shadowing).
- Codegen: function-level `defer_stack: ArrayListUnmanaged(DeferEntry)` cleared at `lowerFn` start. `lowerBlock` saves mark + fires `[mark..end]` in reverse on non-terminated exit + always shrinks to mark. `lowerReturn` calls `lowerDefersFrom(0)` to fire entire stack from end down to 0 in reverse BEFORE the `ret` instruction. `lowerDefersFrom` restores `self.bindings.items.len = entry.binding_mark` before lowering each deferred expression.
- Formatter: `formatStmt` `.defer_` arm renders `<indent>defer <expr>` with trailing-comment support. `stmtSpan` + `stmtStart` arms added. New corpus fixtures: `defer_basic.sq`, `defer_in_nested_block.sq`, `defer_with_leading_comment.sq`, `defer_with_trailing_comment.sq`.
- S-expression printer: `printStmt` `.defer_` arm emits `(defer <expr>)`. CLI test pins the canonical shape.
- LSP: `findHoverTargetInBlock` and `findDeepestExprInBlock` recurse into `node.expr` for `.defer_`. Hovering inside a deferred expression returns the same target as anywhere else.
- Trap-skips-defer rule: ALL runtime traps (str OOB, alloc_failed, fs_error, contract_violation, integer_overflow, and the historical unsupported-builtin trap before Phase 25 R2a) skip pending defers. Verified via interpreter trapping-defer-as-signal tests AND a CLI test asserting `defer print("cleanup")` produces no "cleanup" on stdout when the body traps.
- Zig-like evaluation-time semantics: deferred expression is re-evaluated against current bindings at firing time (NOT a Go-style snapshot at defer-time). Pinned via interpreter + codegen parity fixtures (`defer_eval_time.sq`).
- Lexical-scope-under-shadowing correctness (Round 3 critical fix): outer-scope `defer print(s)` resolves to the OUTER `s` even when an inner-scope `let s = ...` shadow is still alive at firing time (because early `return` propagated through without shrinking inner bindings). Pinned via interpreter test "defer captures outer binding when shadowed by inner returning block" + codegen parity fixture `defer_shadow.sq`.
- No new C runtime helpers (`runtime/squid_runtime.c` LOC delta = 0). No new diagnostic codes (count stays 4/17/32/3/4 = 60). No effect-system changes.
- New `docs/defer.md` source-of-truth (semantics, ordering, trap interaction, ensures interaction, Zig-like evaluation-time semantics, shadowing example, two-error parser-recovery note). `docs/contracts.md` annotated with the ensures-then-defers ordering note.

Test count delta: 335 → 365 default (+30: +1 lex + +6 parse + +9 interp + +0 cgn-codes + +2 effect + +2 type + +3 cli + +0 stdlib + +4 fmt + +1 lsp + 1 deferred-traps interp + 1 shadow-regression interp + 1 cleanup-suppression CLI added in Round 3 fix-up); 354 → 391 LLVM (+37: same +30 default plus +7 codegen cases — defer_basic, defer_lifo, defer_after_ensures, defer_early_return_cross_scope, defer_while_iteration, defer_eval_time, and shadow-regression `defer_shadow.sq` added in Round 3 fix-up).

## Phase 8 acceptance criteria — closed

All locked Phase 8 acceptance criteria covered (per the Round 1 design lock + Codex's Round 1 fix-and-recirculate + fix-and-lock + Round 3 cross-review fix-up):
- Synthetic stdlib enums `Result(T, E)` and `FsError` auto-prepended to every parsed module via new `src/stdlib_decls.zig:synthesizeStdlibDecls`. Decls have `synthetic = true`, zero-width spans, locked indices [0, 1].
- `EnumDecl.synthetic: bool` field at `src/ast.zig:29`; `isSyntheticDecl(decl)` helper at `src/ast.zig:261`. Formatter and S-expression printer skip synthetic decls via visible-decl helpers (`firstVisibleDeclIndex`, `nextVisibleDeclStart`); BOF comment anchor and empty-module compact-output preserved.
- `BuiltinTypeRef` widened to tagged union with `.stdlib_enum: StdlibEnumRef` recursive variant (`src/builtins.zig:4-13`). `StdlibEnumRef` re-exported in `src/squid.zig:84`. `liftBuiltinType` recurses through stdlib_enum.args resolving names to synthetic decl indices.
- `read_file` migrated to `(allocator, str) -> Result(str, FsError) !fs !alloc`. Filesystem errors return `Result.err(FsError.<variant>)` — NO trap, NO stderr emit. Process-level allocator OOM during read_file still traps via `squid_alloc_failed` (locked asymmetry).
- Block-form match-arm bodies via `MatchArm.body: ArmBody = union { expr: *Expr, block: BlockArmBody }` at `src/ast.zig:215-230`. `BlockArmBody = struct { stmts, value, span }` — final expression mandatory. Parser uses dedicated `parseBlockArmBody` (does NOT reuse `parseBlock`).
- Reserved names `Result` and `FsError`: redeclaration emits stable code `TYP_DECL_REDECLARED` with new JSON field `reserved_by_stdlib: bool`. Text renderer (`src/main.zig:854-876`) and structured renderer (`src/diagnostics.zig:246-258`) suppress the fake first-decl secondary when flag is true.
- Codegen runtime ABI: out-pointer `int32_t* out_fs_tag` pattern. `squid_read_file` writes -1 for ok, 0..15 for FsError variant index. New `lowerVariantCtorRaw(enum_type, variant_index_value, static_variant_index?, payloads)` helper at `src/codegen_llvm.zig:743-769`; existing `lowerVariantCtor` is now a thin wrapper.
- `RuntimeErrorKind.fs_error` and its `path`/`fs_error_message` payload removed from interpreter. `squid_fs_error` runtime helper deleted from `runtime/squid_runtime.c`. `fsErrorMessage` replaced by `fsErrorTag(err) -> u32` returning the FsError variant index.
- User-corpus migration: `tests/parser_test.zig:548` renamed local `Result(T, E)` → `MyResult(T, E)`; `tests/parser_test.zig:559` uses `visibleDecl` helper. `tests/type_check_test.zig:644+` rewritten to use stdlib `Result` directly (deleted local enum decl).
- Bench-corpus migration: `bench/scan/scan.sq:43-48` and `bench/wordcount/wordcount.sq:36-41` adopt `match read_file(...) { Result.ok(s) => s, Result.err(_) => "" }` pattern. Benchmark kernel unchanged; one-time Result tag/match overhead negligible.
- Round 3 fix-up: `src/interpreter.zig:843-844` swapped `error.SystemFdQuotaExceeded` (= ENFILE per Zig 0.16 stdlib) → 8 and `error.ProcessFdQuotaExceeded` (= EMFILE) → 7 to match the FsError variant order. Latent since Phase 6's `fsErrorMessage` (which was tested for byte-equality on ENOENT/EACCES/EISDIR but not fd-exhaustion). Verified against `/opt/homebrew/Cellar/zig/0.16.0_1/lib/zig/std/posix.zig`.
- No new diagnostic codes (count stays 4/17/32/3/4 = 60 per `tests/diagnostics_codes_test.zig:103-107`).
- New `docs/result.md` source-of-truth (Result(T,E) shape, FsError variant list, read_file migration, reserved-names note, lost-strerror caveat for `FsError.other`, alloc-failed asymmetry, BuiltinTypeRef breaking-change note). `docs/diagnostics.md` annotated with `reserved_by_stdlib` field. `docs/codegen.md` extended with "Phase 8 Result lowering" section. `docs/stdlib.md` updated with new `read_file` signature.

Test count delta: 365 → 389 default (+24: +0 lex + +2 parse + +10 interp + +0 cgn-codes + +1 effect + +6 type + +3 cli + +1 stdlib + +2 fmt + +1 lsp); 391 → 420 LLVM (+29: same +24 default plus +6 codegen cases — result_basic, result_err_match, nested_match_fserror, match_arm_block_basic, match_arm_block_with_defer, plus migrations of the 3 existing read_file_*.sq fixtures).

## State of the repo right now

After Phase 23 close:
- `git log --oneline` shows Phase 0–10 commits plus Phase 11+12, 13–22, and Phase 23 close commits.
- Working tree clean.
- `zig build` and `zig build test` are green (**734/735 passed, 1 skipped** in default). With `-Dwith-llvm=true`: **819/821 passed, 2 skipped**.
- `LLVM_CONFIG=/path/to/llvm-config zig build -Dwith-llvm=true` (LLVM 18+ required; tested on macOS arm64 with LLVM 20.1.8 / 21.1.8 via Homebrew).
- `./zig-out/bin/squidc lex examples/hello.sq` works (Phase 0); now also prints `comment <start>..<end> "<text>"` lines after EOF token (Phase 4.5).
- `./zig-out/bin/squidc parse examples/fib.sq` works (Phase 1).
- `./zig-out/bin/squidc check examples/fib.sq` → exit 0 silent (full pipeline clean, default JSON format).
- `./zig-out/bin/squidc check examples/hello.sq` → exit 1, NDJSON line on stderr with `EFF_MISSING_EFFECT` (Phase 4 default JSON).
- `./zig-out/bin/squidc check --format=text examples/hello.sq` → exit 1, Phase 3 text diagnostic on stderr (text opt-out).
- `./zig-out/bin/squidc check examples/option.sq` → exit 0 silent.
- `./zig-out/bin/squidc fmt examples/fib.sq` → exit 0, canonical fib on stdout (Phase 4.5).
- `./zig-out/bin/squidc fmt --check examples/fib.sq` → exit 0 silent (already canonical).
- `./zig-out/bin/squidc fmt --check examples/option.sq` → exit 0 silent (reformatted to vertical enum in Phase 4.5).
- `./zig-out/bin/squidc fmt --check tests/cases/fmt-valid/unformatted_fib.sq` → exit 1 silent (would change).
- `printf 'fn main()->i64{return 0}\n' | ./zig-out/bin/squidc fmt --stdin` → canonical form on stdout, exit 0.
- `./zig-out/bin/squidc fmt --check --write file.sq` → exit 2 (mode conflict).
- `./zig-out/bin/squidc run examples/hello.sq` → exit 1 with the Phase 3 text diagnostic (run does NOT accept `--format` in Phase 4).
- `./zig-out/bin/squidc run --format=json examples/hello.sq` → exit 2 (usage rejection).
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/fib.sq` → `832040`.
- `zig build -Doptimize=ReleaseSafe && ./zig-out/bin/squidc run examples/option.sq` → `49`.
- `./zig-out/bin/squidc lsp` reads JSON-RPC from stdin (Phase 4.7). The full session `initialize → initialized → didOpen(<broken hello.sq>) → shutdown → exit` produces `EFF_MISSING_EFFECT` diagnostic with `relatedInformation` and exits 0.
- `./zig-out/bin/squidc check` on a fn with `requires n + 1` (predicate type i64) emits JSON `TYP_CONTRACT_NOT_BOOL` with `clause_kind: "requires"` and `actual: "i64"` (Phase 4.6).
- `./zig-out/bin/squidc run` on a fn whose `requires n >= 0` is violated by negative input prints `runtime error: contract_violation requires at <span>` to stderr and exits 1 (Phase 4.6).
- `./zig-out/bin/squidc fmt` renders contract clauses canonically (each on its own indented line, `{` pushed to fn-indent line when contracts are present).
- `./zig-out/bin/squidc compile examples/fib.sq -o /tmp/fib.ll` (LLVM build) produces a `.ll` that `LLVMVerifyModule` accepts; `clang /tmp/fib.ll runtime/squid_runtime.c -o /tmp/fib && /tmp/fib` prints `832040\n` and exits 0 (byte-equal to `squidc run examples/fib.sq`).
- `./zig-out/bin/squidc compile examples/fib.sq -o /tmp/fib.ll` (default build) emits NDJSON `phase:"codegen"` + `code:"CGN_BACKEND_DISABLED"` + `primary:null` and exits 1.
- The old bare HTTP prototype fixture was deleted in Phase 25 R2a; there is no release-surface case for it.
- `./zig-out/bin/squidc emit-c tests/cases/codegen-error/recursive_enum_rejected.sq` emits `code:"CGN_RECURSIVE_ENUM"` + `enum_name:"Tree"` and exits 1.
- `./zig-out/bin/squidc run examples/print_hello.sq` prints `hello, world\n0\n` (interpreter `print` parity, Phase 5).
- Bare HTTP calls are no longer parseable as a builtin surface; `!net` remains reserved but has no v0 stdlib builtin.
- A program calling `read_file(c_allocator(), "no.txt")` (with `!fs !alloc`) receives `Result.err(FsError.not_found)` and exits normally if the program handles that arm; filesystem errors no longer render `runtime error: fs_error` (Phase 8).
- `LLVM_CONFIG=... zig build -Dwith-llvm=true bench` builds the bench harness; running it (manual) populates `bench/results.tsv` with min wall-clock + peak RSS for fib/sum/matchopt/wordcount/scan × {squid, c, rust, zig}.
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/defer_basic.sq` prints `hi\n0\n` (Phase 7 defer keyword: deferred `print("hi")` fires before main's i64 result).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/defer_lifo.sq` prints `second\nfirst\n0\n` (LIFO firing within one scope).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/defer_early_return_cross_scope.sq` prints `inner\nouter\n7\n` (cross-scope LIFO on early return).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/defer_after_ensures.sq` prints `after-ensures\n0\n` (defer fires AFTER ensures completes).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/defer_eval_time.sq` prints `second\n0\n` (Zig-like evaluation-time semantics: re-reads `s` after assignment).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/defer_shadow.sq` prints `outer\n0\n` (Round 3 critical fix: outer-scope defer captures outer binding even when shadowed by inner-scope `let`).
- `./zig-out/bin/squidc compile tests/cases/codegen-parity-all/defer_*.sq -o /tmp/x.ll && clang /tmp/x.ll runtime/squid_runtime.c -o /tmp/x && /tmp/x` produces byte-equal stdout to `squidc run` for all 7 defer fixtures.
- `./zig-out/bin/squidc parse <fn-with-defer>` emits `(defer (call <name> <args>...))` in the canonical S-expression body.
- `./zig-out/bin/squidc fmt` renders `defer <expr>` as `<indent>defer <expr>` on its own line; trailing comments preserved via the comment side-channel.

- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/result_basic.sq` prints `33\n` (Phase 8: direct Result.ok construction).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/result_err_match.sq` prints `5\n` (Phase 8: nested match Result.err → FsError variant).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/match_arm_block_basic.sq` prints `9\n` (Phase 8: block-form match arm body with stmts + final expr).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/match_arm_block_with_defer.sq` prints `read_file fixture\n18\n` (Phase 8: defer fires inside arm block, before str_len return).
- `./zig-out/bin/squidc run tests/cases/codegen-parity-all/read_file_missing.sq` exits 0 silently (Phase 8: NO trap; missing file returns Result.err(FsError.not_found); user-handled).
- `./zig-out/bin/squidc compile tests/cases/codegen-parity-all/match_arm_block_with_defer.sq -o /tmp/x.ll && clang /tmp/x.ll runtime/squid_runtime.c -o /tmp/x && /tmp/x` produces byte-equal `read_file fixture\n18\n` to `squidc run` (Phase 8 codegen parity).
- `./zig-out/bin/squidc check --format=text /tmp/redecl.sq` (with `enum Result(T) { ... }`) prints `type error: decl_redeclared: name `Result` is reserved by stdlib at <span>` and exits 1 (Phase 8 reserved-name diagnostic; no fake first-decl secondary).
- `./zig-out/bin/squidc parse <user-only-program>.sq` does NOT emit `(enum Result ...)` or `(enum FsError ...)` prefixes (Phase 8: synthetic decls hidden from S-expression output via visible-decl filter).

- `./zig-out/bin/squidc check src/main.sq` walks the import graph from `main.sq` (Phase 11). Every transitively-imported file is parsed + typechecked; cross-file diagnostics carry `"file":<n>` JSON annotations.
- `./zig-out/bin/squidc check missing.sq` (where `import "./missing"` resolves to a nonexistent file) emits NDJSON `phase:"import"` + `code:"IMP_NOT_FOUND"` and exits 1 (Phase 11).
- `./zig-out/bin/squidc check a.sq` where `a` imports `b` and `b` imports `a` emits `code:"IMP_CIRCULAR"` with `cycle_files:[...]` (Phase 11).
- `./zig-out/bin/squidc check escape.sq` (with `import "../../etc/passwd"`) emits `code:"IMP_PATH_ESCAPES_ROOT"` with the resolved canonical path and root_dir for clarity (Phase 11).
- `./zig-out/bin/squidc check lib.sq` where lib declares `fn main() -> i64` and root does not declare `main` emits ONLY `TYP_MAIN_IN_NON_ROOT_FILE` (Phase 11; Round 3 fix-up suppresses the redundant `TYP_MAIN_MISSING`).
- `./zig-out/bin/squidc compile src/main.sq -o out.ll` (LLVM build) lowers the merged multi-file module into a single `.ll`. Length-prefix mangling stays consistent across files; cross-file generic instantiation lowers correctly.
- `./zig-out/bin/squidc fmt src/parser.sq` formats ONE file in isolation (does NOT walk imports). `import "./<path>"` renders at file top before fn/enum decls, with one blank line after the last import. Roundtrip-stable.
- `./zig-out/bin/squidc parse src/main.sq` emits `(import "./parser")` lines as-is in S-expression output; synthetic stdlib decls stay hidden via the visible-decl filter.
- `./zig-out/bin/squidc lsp` (Phase 11) resolves imports per-open-document on `didOpen`/`didChange` via `parseGraphWithOverlay`. Cross-file diagnostics published per-URI; `DiagnosticRelatedInformation` entries for cross-file secondary spans include the foreign file's URI + foreign line/col. Hover at imported-name positions returns the merged-module signature; hover filters by FileId for overlapping byte offsets across files.
- A Phase 11 multi-file program where lib's generic fn returns `HashMap(K, _)` and root instantiates it with an unsupported K (e.g., `Vec(i64)`) emits `TYP_HASHMAP_UNSUPPORTED_KEY` with the primary span carrying lib's FileId (lift site) and `"site_span"` carrying root's FileId (terminal call site).

- `./zig-out/bin/squidc run` on a fixture `match str_to_int("abc") { Result.err(NumError.invalid_format) => 0, _ => 1 }` exits 0 (Phase 12: strict-decimal parser rejects non-digit input).
- `./zig-out/bin/squidc run` on a fixture `let _ = str_split(c_allocator(), "x", "")` produces `runtime error: str_split_empty_sep at <span>` on stderr and exits 1 (Phase 12: empty-separator trap routed via C runtime, byte-equal to interpreter).
- `./zig-out/bin/squidc parse` on a fixture using all 5 new builtins emits `(call str_split ...)`, `(call str_index_of ...)`, `(call str_starts_with ...)`, `(call str_ends_with ...)`, `(call str_to_int ...)` in S-expression form (Phase 12).
- `./zig-out/bin/squidc check` on a user fn `enum NumError { ... }` emits `TYP_DECL_REDECLARED` with `reserved_by_stdlib: true` (Phase 12: NumError joins the reserved-name list at synth-decl [9]).
- `LLVM_CONFIG=... zig build -Dwith-llvm=true && bench/wordfreq/wordfreq.{sq,c,rs,zig}` all print byte-equal `10698` (Phase 12 bench oracle).
- `./zig-out/bin/squidc compile tests/cases/codegen-parity-all/str_*.sq -o /tmp/x.ll && clang /tmp/x.ll runtime/squid_runtime.c -o /tmp/x && /tmp/x` produces byte-equal stdout to `squidc run` for all 5 Phase 12 codegen fixtures.

- `./zig-out/bin/squidc run` on `fn main() -> i64 { return 6 * 7 }` prints `42` (Phase 13: `*` operator).
- `./zig-out/bin/squidc run` on a fixture using `1 / 0` produces `runtime error: divide_by_zero at <span>` on stderr and exits 1 (Phase 13).
- `./zig-out/bin/squidc run` on a fixture using `INT64_MIN / -1` produces `runtime error: division_overflow at <span>` and exits 1 (Phase 13).
- `./zig-out/bin/squidc run` on a fixture using `1 << 64` produces `runtime error: shift_out_of_range at <span>` and exits 1 (Phase 13).
- `./zig-out/bin/squidc run` on a fixture using `~0` returns `-1` (Phase 13: bitwise NOT lowers to `xor i64 -1`).
- `LLVM_CONFIG=... zig build -Dwith-llvm=true && bench/fnv1a/fnv1a.{sq,c,rs,zig}` all print byte-equal `3340942853` (Phase 13 bench oracle).
- `./zig-out/bin/squidc compile tests/cases/codegen-parity-all/divide_by_zero_rem.sq -o /tmp/x.ll && clang /tmp/x.ll runtime/squid_runtime.c -o /tmp/x && /tmp/x` produces byte-equal stderr to `squidc run` for all 6 Phase 13 trap parity fixtures.

- `./zig-out/bin/squidc run` on a fixture using `write_file(c_allocator(), "/tmp/squid_phase14_test.txt", "hello")` followed by `read_file(...)` returns the written contents (Phase 14: write_file + read_file round-trip).
- `./zig-out/bin/squidc run` on a fixture calling `spawn_process(c_allocator(), argv)` with argv = empty Vec produces `runtime error: spawn_process_empty_argv at <span>` and exits 1 (Phase 14).
- `./zig-out/bin/squidc run` on a fixture spawning `true` returns `0`; spawning `false` returns `1` (Phase 14: PATH-search via `posix_spawnp`, exit code propagates).
- `./zig-out/bin/squidc run` on a fixture pushing `"bad\x00arg"` to argv produces `runtime error: spawn_process_failed at <span>` (Phase 14: interior-NUL rejection).
- `LLVM_CONFIG=... zig build -Dwith-llvm=true && bench/fileroundtrip/fileroundtrip.{sq,c,rs,zig}` all print byte-equal `4224778513` (Phase 14 bench oracle).

- `./zig-out/bin/squidc emit-c examples/fib.sq -o /tmp/fib.c && clang /tmp/fib.c runtime/squid_runtime.c -Iruntime -o /tmp/fib && /tmp/fib` prints `832040` (Phase 15: Squid→C source emit + clang link + run = byte-equal to `squidc run examples/fib.sq`).
- `./zig-out/bin/squidc emit-c examples/option.sq -o /tmp/option.c && clang /tmp/option.c runtime/squid_runtime.c -Iruntime -o /tmp/option && /tmp/option` prints `49`.
- `./zig-out/bin/squidc emit-c <broken>.sq` exits 1 with the same JSON diagnostic as `squidc check <broken>.sq` (Phase 15: same frontend pipeline).
- `./zig-out/bin/squidc emit-c -o /readonly/path.c <fixture>.sq` produces JSON `code:"CGN_C_EMIT_FAILED"` and exits 1 (Phase 15 Round 3 fix-up: dedicated emit-failure CGN code).
- All 8 fixtures under `tests/cases/codegen_c/` produce byte-equal stdout/stderr/exit when run via `squidc run` vs `squidc emit-c → clang -Iruntime → run` (Phase 15).

The Phase 8-15 self-hosting gating sequence is complete. The next milestone is "rewrite the Squid compiler in Squid", which uses every shipped phase (Result, fn-generics, collections, imports, string ops, arithmetic + bit ops, fs/process, C-emit) but is not itself a phase — it's a pre-v0 self-hosting project.

- `./zig-out/bin/squidc run` on `let f: fn(i64) -> i64 = |x: i64| x + 1; f(42)` returns `43` (Phase 16: lambda + closure call).
- `./zig-out/bin/squidc run` on `option_map(Option.some(3), |x: i64| x * 2)` returns `Option.some(6)` (Phase 16: pure-callback stdlib helper).
- `./zig-out/bin/squidc run` on the 3-deep nested `|a| { |b| { |c| a + b + c } }` returns the sum (Phase 16: transitive allocator capture).
- `./zig-out/bin/squidc run` on `let print = 1; print("x")` errors with `TYP_UNDEFINED_FUNCTION` (Phase 16 Round 3 fix-up: local non-fn shadows callable).
- `LLVM_CONFIG=... zig build -Dwith-llvm=true && bench/lambda_pipeline/lambda_pipeline.{sq,c,rs,zig}` all print byte-equal `52` (Phase 16 bench oracle: vec_filter → vec_map → vec_fold).

- `./zig-out/bin/squidc run` on `vec_each(v, |x: i64| print(int_to_str(a, x)))` prints each element (Phase 17: effect-polymorphic callback propagates `!io !alloc`).
- `./zig-out/bin/squidc check` on a `!alloc`-only fn calling `vec_map(a, v, |x: i64| print(...))` emits `EFF_MISSING_EFFECT` for `io` (Phase 17: caller missing the propagated effect).

- `./zig-out/bin/squidc run` on a fixture iterating "Hello, 世界! 🌍" via `str_codepoint_at` + `str_codepoint_byte_count` prints all 12 codepoints (Phase 18: UTF-8 iteration).
- `LLVM_CONFIG=... zig build -Dwith-llvm=true && bench/utf8_count/utf8_count.{sq,c,rs,zig}` all print byte-equal `1800000` (Phase 18 bench).

- `./zig-out/bin/squidc check` on a generic fn `<T: Hash + Eq>` with concrete T = i64 typechecks; with T = bool fails `TYP_TRAIT_CONSTRAINT_NOT_SATISFIED` (Phase 19).
- `./zig-out/bin/squidc check` on `HashMap(bool, V)` still fails `TYP_HASHMAP_UNSUPPORTED_KEY` (Phase 19: K sealed to {i64, str}).
- `./zig-out/bin/squidc run` on a fixture using `Hash::hash(42)` returns `42` (Phase 19: stdlib Hash impl for i64).
- `./zig-out/bin/squidc run bench/dedup_traits/dedup_traits.sq` prints `5` (Phase 19: trait-constrained dedup).

- `./zig-out/bin/squidc check` on `let x: u64 = 5u; let y: i64 = x + 1` errors with `TYP_ARITH_TYPE_MISMATCH` (Phase 20: mixed types rejected).
- `./zig-out/bin/squidc run` on `i64_to_u64(0 - 1)` returns `18446744073709551615` (Phase 20: bit reinterpret).
- `./zig-out/bin/squidc run` on `let x: u64 = 1u; x >>> 0` returns `1u` typed result.
- `./zig-out/bin/squidc check` on `HashMap(u64, str)` typechecks (Phase 20: K extends with u64).

- `./zig-out/bin/squidc run` on `let x: f64 = 1.0 / 0.0` returns `+Inf` (Phase 21: IEEE 754, no trap).
- `./zig-out/bin/squidc run` on `let n = f64_nan(); n != n` returns `true` (Phase 21: unordered `!=`).
- `./zig-out/bin/squidc check` on `let x: f64 = 1.5 & 2` errors `TYP_BIT_OP_REQUIRES_INTEGER` (Phase 21: bit ops rejected).
- `./zig-out/bin/squidc run` on `float_to_int(f64_nan())` returns `Result.err(NumError.invalid_format)`.

- `./zig-out/bin/squidc check` on `let x = 1; let x = 2` (same block) errors `TYP_SHADOWED_BINDING` (Phase 22).
- `./zig-out/bin/squidc check` on `{ let x = 1; { let x = 2; ... } }` (cross-block) typechecks (Phase 22: lexical shadowing preserved).
- `./zig-out/bin/squidc check` on `let unused = 5; return 0` errors `TYP_UNUSED_BINDING`. `let _ = ...` and `let _x = ...` are exempt.
- `./zig-out/bin/squidc check` on a file with unused `import "./foo"` errors `IMP_UNUSED_IMPORT`.
- `./zig-out/bin/squidc llm-bench --metric=ssc <corpus>` emits per-fn SSC scores via the 8-fact rubric.

- `./zig-out/bin/squidc llm-bench --metric=drr` enumerates 30 cases and aggregates 1.000 on synthetic baseline (Phase 23).
- `./zig-out/bin/squidc llm-bench --metric=hrs` enumerates 10 cases and aggregates 1.000 on synthetic baseline.
- `./zig-out/bin/squidc llm-bench --metric=str` runs fuzz on `fn(i64)->i64`-shape fns; flags signature mismatches.
- `./zig-out/bin/squidc llm-bench --metric=drr --lang=rust` emits `aggregate not_run` (foreign DRR not automated).
- DRR run replay with corrupted response_sha256 errors `ResponseHashMismatch` (Phase 23 fix-up #3).

If any of those aren't true, fix that before starting Phase 24 (FFI to C).

## Phase 2 errata (for posterity)

- The Round 1 lock listed test #15 as an old HTTP-prototype wrong-arity call expecting `arity_mismatch` at runtime. This was wrong: builtins had no Phase 2 runtime implementation, so the interpreter fired `undefined_function` first. Round 4 fixed the test to use a user-defined callee. Future wrong-arity assertions need a user-defined fn.
- `Effect` enum order is alphabetical (`alloc, fs, io, net, panic, rand, time`) so `EnumSet` iteration is also alphabetical. Adding new effects in future phases must preserve alphabetical insertion.
- `unknown_callee` is silently skipped by the effect checker — Phase 2 sanctioned unsoundness, closed by Phase 3's typechecker (`undefined_function` is now a compile-time error before effect-check runs).
- Subprocess CLI tests for `cmdCheck`/`cmdRun` are deferred to Phase 4 (LLM ergonomics / JSON diagnostics) where the format will change anyway. The current text format is internally consistent and verified manually but not regression-tested at byte level.

## Phase 3 errata (for posterity)

- `tests/effect_check_test.zig` calls `squid.checkEffects` (the renamed Phase 2 narrow API), NOT `squid.check` (the new full-pipeline entry). The narrow API skips typecheck, which is why those 24 cases still accept `print(1)` etc. — `print`'s real Phase 3 builtin signature is `(str) -> unit`, but effect-check doesn't care about types. If a future test wants to exercise both passes, use `squid.check` and prepare for typecheck rejecting wrong-typed builtin calls.
- `print` / `read_file` / `get` / `now` builtins now have `BuiltinTypeRef` signatures; updating one means touching `src/builtins.zig` and (likely) any `tests/effect_check_test.zig` source that exercises it, since those sources still need to type-check under any future test that switches to `squid.check`.
- The Round-3 renderer in `src/main.zig` (`writeTypeError`) is hand-rolled per-kind text. Phase 4 should not extend this any further — replace with the structured-diagnostic emit path instead. (Closed in Phase 4 — JSON path is the new structured surface; text renderer is preserved for `--format=text` and is no longer extended.)
- Renderer convention: redeclaration-family kinds (`decl_redeclared`, `enum_variant_redeclared`, `duplicate_param`) headline the OFFENDING (second) span and reference the original on the `first declared at:` detail line. Per Codex's Round 4 callout. Locked by `decl_redeclared payload spans` test in `tests/type_check_test.zig`.

## Phase 4 errata (for posterity)

- **Default `--format` is `json`** for `squidc check` (per `SQUID.md:22`). Humans pass `--format=text`. CI/tooling consumers get NDJSON without flag-flipping. This is a breaking change relative to Phase 3 (which output text by default).
- **`squidc run` does NOT accept `--format`**. Runtime-error JSON is a separate contract, deferred to a later phase. `run` continues to use Phase 3 text output for diagnostics (effect / type errors caught before invoking the interpreter).
- **All diagnostics are on stderr**, JSON or text. Stdout is the success channel only (lex tokens, parse tree, run result).
- **`tests/cli_test.zig` is subprocess-based** and depends on the installed `zig-out/bin/squidc` binary. `build.zig` injects `SQUIDC_BIN=<absolute path>` via `setEnvironmentVariable`; tests fall back to `zig-out/bin/squidc` for ad-hoc `zig test` runs from repo root. The CLI test suite WRITES to a per-test `std.testing.tmpDir()` and resolves the absolute path via `tmp.dir.realPathFile`.
- **Stable code strings** (`LEX_*`, `PRS_*`, `TYP_*`, `EFF_*`) are pinned by `tests/diagnostics_codes_test.zig`. A regression that renames `TYP_RETURN_TYPE_MISMATCH` (or any of the other 52 codes) fails this test. The hand-curated mapping lives in `src/diagnostics_json.zig`'s four `pub fn codeFor*ErrorKind` switches, which are exhaustive (no `else` arm).
- **JSON `unknown_effect.fields.effect` strips the leading `!`** for consistency with `missing_effect`/`duplicate_effect` which use `@tagName(x.effect)`. Caught in Round 4; see `Bonus: emitter inconsistency surfaced and fixed` in the duck log.
- **`docs/diagnostics.md`** is the source-of-truth schema reference. Tooling joins on `code`. The doc must stay in sync with `src/diagnostics_json.zig` per-kind `fields` content; Codex's Round 4 critical caught a drift in the lex/parse/effect tables — fixed.
- **CLI test path resolution.** `tmp.dir.realPathFile` is used to get an absolute path of the per-test source. Without it, the test depends on Zig's tmpDir layout (`.zig-cache/tmp/<sub>/`). Don't reintroduce the layout-dependent reconstruction.

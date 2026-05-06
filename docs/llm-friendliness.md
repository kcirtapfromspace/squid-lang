# LLM-Friendliness Foundation

Squid's LLM-facing thesis is that a model should not need distant source context to know what a function can do. Effects live in signatures, diagnostics are stable JSON, and formatting has one canonical form, so generated code has fewer hidden assumptions and fewer ambiguous repair targets.

## Metrics

Phase 23 keeps this as a pilot measurement suite, not statistical proof. The
30-case DRR corpus is large enough to exercise the methodology and scorer
infrastructure; a 100+ case expansion is required before making strong claims.

Phase 23 defines six metrics. Five now have offline scaffolding or automated
Squid scorers; RCI still requires a live model loop.

| Metric | Name | Definition | v1 |
|---|---|---|---|
| SSC | Signature Surface Coverage | Mean per-function coverage of the 8 signature-visible facts below. | yes |
| CER | Context Efficiency Ratio | LOC required to edit a function safely: function body + signatures of direct callees + imported public declarations + referenced trait impls. | yes |
| STR | Signature Truthfulness Rate | For facts a function declares, the fraction that match static checking and observed behavior. | yes |
| DRR | Diagnostic Repair Rate | Fraction of cached diagnostic-repair cases where a model patch removes the target diagnostic with no new diagnostics, plus oracle behavior for behavioral cases. | yes |
| HRS | Hallucination Resistance Score | Fraction of edits that preserve explicitly declared untargeted invariants. | yes, synthetic scaffold |
| RCI | Repair Convergence Iterations | Mean live LLM round trips needed to land a non-trivial change. | v2 |

## SSC Rubric

Each function gets one boolean bit for each fact. Vacuous truth counts.

| Fact | Boolean semantics |
|---|---|
| F1 return type | True when the return type is explicit, including `unit`. |
| F2 parameter types | True when every parameter has an explicit type. |
| F3 effects | True when the effect set is declared and contains all transitive body effects. |
| F4 contracts | True when signature-visible `requires` / `ensures` clauses are compiler-enforced, or no contract obligation exists. |
| F5 trait constraints | True when needed type-param trait constraints are explicit, or no constraint is needed. |
| F6 allocator argument | True when every `!alloc` operation has an allocator parameter, or the function does not allocate. |
| F7 Result on fallible ops | True when fallible operations are surfaced as `Result`, or no fallible primitive op is used. |
| F8 exhaustive match | True when every enum match is exhaustive, or no match exists. |

SSC = `sum(true facts) / 8`, averaged across the corpus.

## CER, STR, DRR

CER is intentionally static. For Squid, the required context for a function is its body, direct callee signatures, direct imported public declarations, and referenced trait impl declarations. It does not include transitive callee bodies.

STR uses declared facts as the denominator. The Phase 23 v2 scorer fuzzes
`fn(i64) -> i64` functions with 64 deterministic inputs (`0xC0FFEE` plus edge
cases). If a fuzzable function traps, crashes, or fails to return an `i64`, its
truthfulness fact is false. Functions with unverifiable `requires` clauses are
skipped in this v1 fuzz scope.

DRR cases live under `bench/llm/drr/cases/<id>/`. `compile_only` cases require
`squidc check` success, the target diagnostic gone, and no new diagnostics.
`behavioral` cases compare `stdout`, `stderr`, and exit code byte-for-byte
against `oracle.sq`.

HRS cases live under `bench/llm/hrs/cases/<id>/`. Each case declares
`allowed_deltas` in `case.json`; the scorer never infers allowed changes from
the prompt text.

## Phase 23 Results

These are methodology baselines from scorer fixtures and a hand-curated pilot
corpus. The synthetic baseline is a positive control / oracle ceiling: 100% on
synthetic patches does not imply 100% on real LLM responses.

| Metric | Scorer type | Squid | Rust | Zig | Python |
|---|---|---:|---:|---:|---:|
| SSC | automated Squid / manual foreign rubric | 0.89 | 0.75 | 0.81 | 0.50 |
| CER | automated Squid | 18.5 | tbd | tbd | tbd |
| STR typecheck-validated v1 | automated Squid | 1.00 | tbd | tbd | tbd |
| STR fuzz v2 | automated Squid | corpus-dependent | tbd | tbd | tbd |
| DRR synthetic baseline | automated Squid | 1.00 | n/a | n/a | n/a |
| DRR live LLM | not run | tbd | tbd | tbd | tbd |
| HRS synthetic baseline | automated Squid | 1.00 | n/a | n/a | n/a |
| HRS live LLM | not run | tbd | tbd | tbd | tbd |
| RCI | not run | tbd | tbd | tbd | tbd |

Cross-language DRR parity is documented in
`bench/llm/cross_lang_scorecard.tsv`. Non-Squid DRR scores are not automated in
Phase 23.

## Lock Table

| Feature | Metric pressure |
|---|---|
| Effects in signatures | Raises SSC F3 and STR F3; lowers CER by avoiding callee-body reads. |
| Explicit parameter and return types | Raises SSC F1/F2 and STR F1/F2. |
| Contracts | Raises SSC F4 and STR F4 when present. |
| Trait constraints | Raises SSC F5 and reduces generic-call ambiguity. |
| Allocator arguments | Raises SSC F6 and prevents hidden allocation context. |
| `Result` for fallible primitives | Raises SSC F7 and makes failure visible at the call site. |
| Exhaustive enum matches | Raises SSC F8 and reduces repair ambiguity. |
| JSON diagnostics with stable codes | Raises DRR by giving repair tools stable targets. |
| Same-block shadow rejection | Reduces local name ambiguity for CER and DRR. |
| Unused binding/import rejection | Keeps required context smaller and prevents stale generated code. |

## Limits

These metrics do not measure real-world LLM task success by themselves. SSC measures signature surface, not whether a model can complete an arbitrary product task.

They do not measure ecosystem maturity, library availability, package quality, or runtime performance. Performance remains a separate benchmark track.

DRR run metadata is split from static corpus metadata. `bench/llm/manifest.json`
describes the corpus; `bench/llm/runs/*.json` describes model/run outputs.
When models improve, live responses must be regenerated and replayed through
the scorer.

The cross-language frame is a methodology disclosure. It is not a marketing claim that one language is universally better for all LLM workflows.

## v2 Scope

Next scope adds RCI, a live-LLM harness, regenerated multi-model DRR caches, a
larger DRR corpus, and a public cross-language results site.

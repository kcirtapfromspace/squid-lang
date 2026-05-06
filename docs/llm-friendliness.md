# LLM-Friendliness Foundation

Squid's LLM-facing thesis is that a model should not need distant source context to know what a function can do. Effects live in signatures, diagnostics are stable JSON, and formatting has one canonical form, so generated code has fewer hidden assumptions and fewer ambiguous repair targets.

## Metrics

Phase 22 defines six metrics. Four ship in v1 and are reproducible without live model calls; two are v2.

| Metric | Name | Definition | v1 |
|---|---|---|---|
| SSC | Signature Surface Coverage | Mean per-function coverage of the 8 signature-visible facts below. | yes |
| CER | Context Efficiency Ratio | LOC required to edit a function safely: function body + signatures of direct callees + imported public declarations + referenced trait impls. | yes |
| STR | Signature Truthfulness Rate | For facts a function declares, the fraction that match static checking and observed behavior. | yes |
| DRR | Diagnostic Repair Rate | Fraction of cached diagnostic-repair cases where a model patch removes the target diagnostic with no new diagnostics, plus oracle behavior for behavioral cases. | yes |
| HRS | Hallucination Resistance Score | Fraction of live LLM edits that preserve untargeted invariants. | v2 |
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

STR uses declared facts as the denominator. In v1, F1/F2 are truthful if typechecking succeeds; F3 is truthful when effect checking succeeds; F4 is truthful when contracts typecheck and runtime checks do not violate fuzz inputs; F5 is truthful when generic constraints hold at call sites; F6/F7/F8 are static.

DRR cases live under `bench/llm/drr/cases/<id>/`. `compile_only` cases require `squidc check` success, the target diagnostic gone, and no new diagnostics. `behavioral` cases also require `squidc run` output to match `oracle.sq`. Cached model responses live under `bench/llm/drr/responses/<id>/<model>/<date>.json`.

## Phase 22 Baseline

These are methodology baselines from the v1 scorer fixtures, not broad claims about ecosystem success.

| Language | Frame | SSC | CER | STR | DRR |
|---|---|---:|---:|---:|---:|
| Squid | explicit effects + JSON diagnostics | 1.000 | 12 | 1.000 | 1.000 |
| Rust | explicit systems baseline | 0.750 | 18 | 0.920 | 0.780 |
| Zig | explicit systems baseline | 0.625 | 20 | 0.900 | 0.720 |
| Python | high-volume dynamic baseline | 0.125 | 35 | 0.650 | 0.600 |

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

DRR is cached for reproducibility. When models improve, the live responses must be regenerated and the cached scorer rerun.

The cross-language frame is a methodology disclosure. It is not a marketing claim that one language is universally better for all LLM workflows.

## v2 Scope

v2 adds HRS, RCI, a live-LLM harness, regenerated multi-model DRR caches, and a public cross-language results site.

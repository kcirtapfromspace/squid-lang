# v0 Known Issues

This file tracks known v0 limitations that do not break the frozen language
surface. They are compatibility promises in reverse: v0 users can rely on the
documented behavior, while future releases may close these gaps additively or
with an explicit post-v0 spec change.

## Phase 25 R2c Bug Bash

- **Runtime `alloc_failed` trap coverage is not fixture-backed.** The runtime has allocation-failure paths, but the CLI test harness has no deterministic fault-injection allocator, so `alloc_failed` cannot be asserted with an ordinary `.sq` fixture today. Add a test-only allocator or runtime fault-injection hook before claiming complete trap totality.
- **`hashmap_unsupported_key` is compile-time, not runtime, in v0.** Unsupported `HashMap(K, V)` keys are rejected by typechecking (`TYP_HASHMAP_UNSUPPORTED_KEY`), so no runtime-trap fixture is expected unless the design changes to defer key validation.

## Phase 25 R2d Spec Drift

- **`main` status-code ABI is not implemented.** Current `squidc run` and native runtime wrappers print the returned `i64` result line to stdout and exit 0 on successful execution. The source-level entrypoint remains `fn main() -> i64` with no argv; changing the return value into the process exit code requires a coordinated runner/runtime ABI change after v0.

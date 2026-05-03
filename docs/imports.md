# Squid Imports

Phase 11 adds source-level imports. The model is intentionally small:
one file is one module, and a program is discovered from a single root file.

## Surface Syntax

Imports appear only at the top of a file, before any `fn` or `enum`
declaration:

```squid
import "./math"
import "../shared/types.sq"

fn main() -> i64 {
    return add(1, 2)
}
```

The path must be a string literal. A non-string import path is
`PRS_EXPECTED_IMPORT_PATH`; an `import` after a function or enum is
`PRS_EXPECTED_TOP_LEVEL_DECL`.

## Paths

Only relative paths are accepted in v0. A path must start with `./` or `../`.
Bare paths such as `import "math"` are rejected as `IMP_NOT_FOUND`.

The `.sq` extension is optional. `import "./math"` resolves as
`./math.sq`; `import "./math.sq"` resolves as written.

Imports are resolved relative to the importing file's directory. The resolved
path must stay inside the root file's directory subtree. Escapes are rejected
as `IMP_PATH_ESCAPES_ROOT`.

There are no glob imports, namespaces, renaming, or selective imports in v0.

## Graph Loading

`check`, `compile`, and `run` load the full graph from the root file. `lex`,
`parse`, `fmt`, and LSP formatting remain single-file operations.

The import loader keeps two separate data structures:

- A loaded-set cache deduplicates files already parsed.
- An active load-stack detects cycles during recursive loading.

Cycles are rejected at parse-graph time as `IMP_CIRCULAR`.

## Visibility

All declarations are public by default; there is no `pub` keyword in v0.

Visibility is direct only. A file can see:

- its own declarations
- synthetic stdlib declarations
- declarations in files it directly imports

It cannot see declarations imported only by one of its imports. The compiler
still uses one global namespace for all reachable declarations, so duplicate
reachable names are rejected even when scopes are otherwise disjoint.

## Main

`main` must be declared in the root file. A `main` in an imported file emits
`TYP_MAIN_IN_NON_ROOT_FILE`. If an imported file declares `main` and the root
file lacks one, `TYP_MAIN_MISSING` is suppressed.

## Parser Entrypoints

`parse` is the root parser entrypoint and injects synthetic stdlib declarations.
`parseFile` parses an imported file and does not prepend stdlib declarations.
The graph merge keeps the root synthetic declarations once, then appends
reachable user declarations.

## Diagnostics

Spans may include a `file` field in JSON. FileId `0` is the root file and omits
`file` for backward compatibility. Non-root spans include `"file": N`.

Text diagnostics may qualify cross-file locations with paths. LSP diagnostics
publish related information using the URI for the file that owns each span.

## LSP

The LSP rebuilds the graph per opened or changed document and uses opened
buffers as an overlay over disk reads. This is deliberately simple for v0; graph
caching and dependency-aware incremental rebuilds are deferred.

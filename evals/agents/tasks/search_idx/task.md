# Full-text search index

Implement a command-line full-text search index that persists its state in the current working directory. It starts empty in a fresh directory. Choose your own on-disk format and update it atomically so each command commits completely before printing output. Read no stdin.

## Commands

* `add ID TEXT`: add a new document with identifier `ID` and UTF-8 body `TEXT` (may be empty). `ID` must be 1 to 64 ASCII characters from `A-Z`, `a-z`, `0-9`, `_`, `-` (case-sensitive). If `ID` already exists, fail. Print `OK`.
* `put ID TEXT`: add document `ID`, or replace its body if `ID` already exists (removing all postings from its previous body). Print `OK`.
* `del ID`: remove document `ID`. If `ID` does not exist, fail. Print `OK`.
* `count`: print the number of currently indexed documents as a decimal integer.
* `search QUERY [LIMIT]`: evaluate `QUERY` over all indexed documents and print up to `LIMIT` matching document IDs, one per line, ranked best-first. `LIMIT` defaults to `10` and must be an ASCII decimal integer from `1` through `1000` with no sign and no redundant leading zeros. If no documents match, print nothing.

## Tokenization

Extract tokens from text (used identically for document bodies and query words/phrases) as maximal contiguous runs of Unicode letters (General Category `L*`) and Unicode decimal digits (General Category `Nd`), splitting on all other characters. Lowercase each token with Unicode simple lowercasing (for example `CAFÉ` -> `café`, `ПРИВЕТ` -> `привет`, `ΑΛΦΑ` -> `αλφα`).

## Query syntax and semantics

Lex `QUERY` into:
* Parentheses `(` and `)`.
* Quoted phrases `"..."` (no escape sequences; unclosed quotes are invalid). Tokenize the text inside quotes with the document tokenizer; a phrase must yield at least one token.
* Unquoted words: maximal contiguous sequences of characters other than whitespace, `(`, `)`, and `"`. Exact uppercase `AND`, `OR`, and `NOT` are boolean operators. Every other unquoted word is tokenized with the document tokenizer and must produce exactly one token (otherwise invalid).

Grammar (highest precedence to lowest: unary `NOT` right-associative, binary `AND` left-associative, binary `OR` left-associative; adjacent terms without an operator are invalid):
* `expr := or_expr EOF`
* `or_expr := and_expr ( "OR" and_expr )*`
* `and_expr := not_expr ( "AND" not_expr )*`
* `not_expr := "NOT" not_expr | primary`
* `primary := WORD | PHRASE | "(" or_expr ")"`

Matching over all indexed documents:
* `WORD(t)` matches documents containing token `t`.
* `PHRASE([t1, ..., tk])` matches documents containing `[t1, ..., tk]` as a contiguous subsequence of tokens.
* `NOT e` matches every indexed document that does not match `e` (including empty documents).
* `a AND b` and `a OR b` are boolean intersection and union.

## Deterministic BM25 ranking

Rank all matching documents using Okapi BM25 with `k1 = 1.2` and `b = 0.75`:
* Collect all positive leaf clauses (`WORD` or `PHRASE` nodes reachable in the query AST without passing under any `NOT` node) and deduplicate them by leaf value (distinct word or distinct phrase token sequence).
* Let `N` be the total number of indexed documents and `avgdl` be the mean token count across all `N` indexed documents.
* For each unique positive leaf `L`:
  * `df(L)` is the number of indexed documents matching `L`.
  * `idf(L) = ln((N - df(L) + 0.5) / (df(L) + 0.5) + 1.0)`.
  * For a matching document `d` with token count `dl`, `tf(d, L)` is the number of occurrences of `L` in `d` (for a phrase of length `k`, the number of starting indices `i` where `tokens[i..i+k] == phrase`, counting overlapping occurrences).
  * If `tf(d, L) > 0` and `avgdl > 0`, `L` contributes `idf(L) * (tf * (k1 + 1.0)) / (tf + k1 * (1.0 - b + b * dl / avgdl))`; otherwise `0.0`.
* A document's score is the sum of contributions across the unique positive leaves (sorted canonically before summing).
* Order matching documents by descending score, treating scores within `1e-9` as equal, and break ties by ascending UTF-8 byte order of `ID`.

## Errors and output

On any invalid command, wrong argument count, invalid `ID`, duplicate `ID` on `add`, missing `ID` on `del`, invalid `LIMIT`, or malformed `QUERY`, print `ERR` followed by LF to stdout and leave state unchanged. Write UTF-8 ending in LF on stdout, leave stderr empty, and exit `0`.

## Example 1

Calls in one directory
```
add d1 "The quick brown fox"
add d2 "Quick FOX jumps over the lazy fox"
search "quick AND fox"
search "\"quick brown\""
```
Combined output
```
OK
OK
d2
d1
d1
```

## Example 2

Continuing there
```
put d2 "Only lazy dogs"
search "NOT fox"
count
```
Combined output
```
OK
d2
2
```

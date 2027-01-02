# Atomic multi-file unified patch applier

Implement a command-line program that validates and atomically applies a unified diff to a target directory tree.

Invoke with one argument: `ROOT`, the path to an existing directory. Read the unified diff bytes from stdin.

Validate the entire patch and compute all resulting file contents before modifying anything in `ROOT`. If any check fails anywhere in the patch, leave `ROOT` completely unchanged (no modified, created, or deleted files and no newly created directories), write `ERR <REASON>` followed by LF to stdout, leave stderr empty, and exit `1`.

Check errors in this order:
1. `PATH`: argument count is not 1, or `ROOT` does not exist or is not a directory.
2. `BINARY`: patch stdin contains a NUL byte (`0x00`) or is not valid UTF-8.
3. `SYNTAX`: patch stdin is empty, contains a CR byte (`0x0D`), or violates unified diff syntax below.
4. Per-file validation in patch order:
   * `PATH`: invalid relative path, duplicate target path in the same patch, `---`/`+++` path mismatch on modify, or the target path (or any existing parent directory inside `ROOT`) is a symbolic link or a directory (where a file is expected).
   * `EXISTS`: a created file (`--- /dev/null`) already exists on disk (as a file, directory, or symlink).
   * `MISSING`: a modified or deleted file does not exist on disk.
   * `BINARY`: an existing target file contains a NUL byte (`0x00`) or is not valid UTF-8.
   * `CONTEXT`: a hunk does not match within offset `±50` lines (or a create hunk does not have `-0,0`), or trailing-newline expectations disagree.
   * `DELETE`: after applying all hunks to a deleted file (`+++ /dev/null`), one or more lines remain.

## Unified diff format

Lines in the patch are separated by LF (`\n`), with an optional final LF. The patch consists of one or more file sections back to back (no extra prose or headers):

* Header pair:
  * Modify: `--- a/<path>` followed by `+++ b/<path>` with identical `<path>`.
  * Create: `--- /dev/null` followed by `+++ b/<path>`.
  * Delete: `--- a/<path>` followed by `+++ /dev/null`.
  * A valid `<path>` is non-empty, contains no `\`, no leading or trailing `/`, no `//`, and no component equal to `.` or `..`.
* One or more hunks, each starting with `@@ -OLD_START[,OLD_COUNT] +NEW_START[,NEW_COUNT] @@` (optionally followed by a space and heading text). Numbers are unsigned ASCII decimal integers (`0` through `10000000`). Omitted counts default to `1`.
* Hunk body lines start with `' '` (context), `'-'` (remove), or `'+'` (add). The special line `\ No newline at end of file` may appear immediately after a `' '`, `'-'`, or `'+'` line to indicate that the corresponding old and/or new file has no trailing line ending.
* Total `' '` + `'-'` lines in a hunk must equal `OLD_COUNT`, and total `' '` + `'+'` lines must equal `NEW_COUNT`.

## Line endings, offsets, and context matching

* For each existing target file, detect its line-ending style: if its bytes contain at least one CRLF (`\r\n`) and no bare LF (`\n` not preceded by `\r`) and no lone CR (`\r` not followed by `\n`), its style is CRLF (`\r\n`); otherwise LF (`\n`). Empty files and created files use LF (`\n`).
* Split an existing file into lines using its detected line-ending delimiter, recording whether it ended with that delimiter (`ends_nl`).
* For a `CREATE` file, require exactly one hunk with `OLD_START == 0` and `OLD_COUNT == 0`.
* For `MODIFY` and `DELETE`, apply hunks in order with cumulative line delta `delta = 0` and non-overlapping floor `min_pos = 0` (0-based index into current lines):
  * Expected 0-based start index `base`: if `OLD_COUNT == 0`, `base = OLD_START + delta` (inserting after 1-based line `OLD_START`, or at index `0` when `OLD_START == 0`); if `OLD_COUNT > 0`, require `OLD_START >= 1` and `base = (OLD_START - 1) + delta`.
  * Search offsets `d` in the order `0, +1, -1, +2, -2, ..., +50, -50`.
  * Candidate `pos = base + d` is valid when `pos >= min_pos`, `pos + OLD_COUNT <= len(lines)`, every old line in the hunk equals `lines[pos : pos + OLD_COUNT]` exactly, and trailing-newline state agrees:
    * If the hunk marks old no-newline (`\ No newline at end of file` after the last `'-'` or `' '` line), then `pos + OLD_COUNT == len(lines)` and `ends_nl` must be `false`.
    * Otherwise, if `pos + OLD_COUNT == len(lines)` and `OLD_COUNT > 0`, `ends_nl` must be `true`.
  * Use the first valid `d`. Replace `lines[pos : pos + OLD_COUNT]` with the hunk's new lines. If the hunk reached the end of the file before replacement, update `ends_nl` to `false` if the resulting file has 0 lines or the hunk marked new no-newline, otherwise `true`.
  * Update `delta += NEW_COUNT - OLD_COUNT` and `min_pos = pos + NEW_COUNT`.
* Write created and modified files using their detected line-ending style (creating missing parent directories for created files) and remove deleted files.

## Output

On success, print one line per file in patch order:
`<OP> <path> <hunks> <added> <removed>`
where `<OP>` is `CREATE`, `DELETE`, or `MODIFY`, `<hunks>` is the hunk count, `<added>` is the count of `'+'` lines, and `<removed>` is the count of `'-'` lines. Finish with `OK <files>` giving the number of files processed. Write UTF-8 ending in LF, leave stderr empty, and exit `0`.

## Example 1

`ROOT/hello.txt` contains `one\ntwo\nthree\n`.

Stdin
```
--- a/hello.txt
+++ b/hello.txt
@@ -1,3 +1,3 @@
 one
-two
+TWO
 three
```
Output
```
MODIFY hello.txt 1 1 1
OK 1
```

## Example 2

`ROOT/a.txt` contains `ok\n` and `ROOT/b.txt` does not exist.

Stdin
```
--- a/a.txt
+++ b/a.txt
@@ -1,1 +1,1 @@
-ok
+changed
--- a/b.txt
+++ b/b.txt
@@ -1,1 +1,1 @@
-x
+y
```
Output (exit 1; `ROOT/a.txt` remains `ok\n`)
```
ERR MISSING
```

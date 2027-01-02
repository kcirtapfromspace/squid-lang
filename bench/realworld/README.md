# Local Squid comparisons

Use two trusted, self-hosted compiler executables on macOS or Linux with Python 3.9+ and the same local C toolchain. The runner uses two jobs, separate temporary caches and no downloads. The optional apps and their inputs stay local. Start at the repository root. Set BASE and NEXT to executable paths.

```sh
python3 tests/realworld.py
python3 bench/realworld/run.py "$BASE" "$NEXT" --quick --skip-self --skip-profile --json tmp/edit.json
```

For the full comparison, pack the checkout once with the reference compiler. Supply local paths to enable optional service and renderer workloads. Omit either group of flags to record a skip. A missing requested input fails the comparison.

```sh
zig-out/bin/squidc run self/pack.sq
python3 bench/realworld/run.py "$BASE" "$NEXT" --json tmp/comparison.json \
  --spotter "$SPOTTER" --svg "$SVG" --renderers "$BEFORE" "$AFTER"
```

For a source comparison replace `--renderers "$BEFORE" "$AFTER"` with
`--renderer-source "$RENDERER_ENTRY"`. Supply an intact, locally resolved source tree compatible with both compilers. The runner builds this entry with `--unconfined` and fingerprints the entry file. Record dependency revisions separately. Use trusted local input only. The renderer must accept `file.svg frame_count last.png [pixels]`, print frame number and SHA-256 as `frame N HASH` in pixels mode and report `each of N: going on X ms, drawing Y ms`.

## Reading the run

A separate warmup precedes five measured pairs in AB, BA, AB, BA, AB order. Use `--pairs N` to change the count. Quick mode uses one pair and smaller inputs. Printing compiler hashes lets you check for an identical-binary control before drawing conclusions. Run under low load and repeat noisy comparisons. Inspect the raw samples even when the median looks good.

* **Self** builds the packed compiler from the same checkout on each side. Each resulting compiler runs the Markdown inline test. The warmup includes a cold release build. Measured builds use the populated cache and write a new executable. This checks a working compiler on a small program, without claiming bootstrap parity.
* **Edit cycle** starts with a working Markdown package in a temporary copy. Each pair introduces a new incorrect HTML tag, builds a release executable, requires failure of the inline assertion with that tag, restores the source, rebuilds and requires a passing rerun. The repaired build can reuse the original cache. The cycle includes writes and both build and test commands. Each test time includes compilation and execution with the same fixed filter. There is no dynamic selection step. Separate process runs verify the exact HTML from both binaries outside the cycle. Each newly linked broken program runs twice. Compare `broken.first` and `broken.run` to see launch-order effects.
* **Document** converts 512 copies of the full Markdown fixture separated by blank lines (32 in quick mode). The expected bytes come from the checked-in HTML. One separate `profile --json` per side checks that output again. Inspect the allocation and copy rows in the JSON. Empty samples do not prove zero activity. Use `--skip-profile` for compilers without profiling. Other workloads lack these counters here.
* **Spotter** takes the Squid package directory from the spotter-experiment base fixture. The runner copies it, updates environment effect annotations, disables the network collector, inserts a fixed page shell and binds two HTTP workers to IPv4 loopback. Each run opens a fresh empty SQLite database and checks health before timing. The client performs 100 sequential pairs of index and missing-flight requests (four in quick mode), checking status and comparing bodies. Timing includes the local Python HTTP client and fresh connections. This exercises routing, cached HTML and database misses. It omits ingestion and populated flight histories.
* **External renderer** checks all raw frame hashes separately and compares the final PNG digest on every run. Default 36 frames, quick three, or `--frames N`. Process time includes startup and PNG encoding. The renderer supplies average advance and drawing time per frame. Prebuilt pairs check the harness only. Their differences cannot be attributed to the supplied compilers. Neither mode measures interactive FPS.

JSON schema 1 stores options, identities, input and output SHA-256 values, system details, load at each pair, warmup, measured pairs, medians and profiles. Rows always use baseline then candidate indexing regardless of execution order. Wall times use milliseconds. Peak resident bytes come from wait4 for each command (for Spotter, the server lifetime). RSS is a high-water mark, not summed concurrent memory. The cycle reports the largest command peak. Timed command output goes to temporary files. Failed comparisons exit nonzero and preserve partial results with failed status. Keep the JSON local since it includes paths and diagnostics.

To check the recorded pair order, medians, outputs and sample structure in addition to the focused failure tests, run

```sh
REALWORLD_REPORT=tmp/comparison.json python3 tests/realworld.py
```

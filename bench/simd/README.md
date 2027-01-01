# ARM64 loop checks

Run on an Apple silicon Mac from the repository root. Set BASE and CAND to
the paths of the scalar reference and edited squidc-self binaries.

```sh
mkdir -p tmp
python3 tests/simd.py "$BASE" "$CAND"
python3 bench/simd/disassemble.py "$CAND" --verify >tmp/arm64.txt
python3 bench/simd/time_scan.py "$BASE" "$CAND"
python3 bench/simd/run.py "$BASE" "$CAND"
```

Check the captured native code for umaxv in Distinct.load, first_high,
high and first_trap, uminv in low and below, and neither in rejected_scan. The
original scalar loop follows the prefix and handles the first possible
match and the last 1 to 16 bytes. Use a baseline from before the scan
optimization to compare with scalar code. Round 2 sums and masks are
controls when the baseline already has those optimizations.

time_scan.py runs a real std/sketch Distinct snapshot restore and save
in a loop, two isolated late-hit byte scans and the earlier reduction
controls. Each pair uses matching inputs, one warmup then five alternating
pairs. It checks output and records milliseconds. The first field of each
native sample times launching and waiting for the original runner, including
image loading and program setup. The second includes squidc run, selection
and the Python timing wrapper. Only temporary caches get a wrapper.
Release builds use the C path. Build time is printed separately and both
fields give the elapsed time for the executable. For instruction counts
on the earlier reductions and a scalar series, use run.py.

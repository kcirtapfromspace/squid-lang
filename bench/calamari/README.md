# Squid loops in Calamari

From the Squid root, point the baseline at a second checkout built from 7ff9cb5. Use the same toolchain for both. With a macOS baseline the limit below fails if the new build takes over half as many instructions. Without a baseline this checks output and reports the current counts. On other platforms it checks the output only.

```sh
python3 bench/calamari/run.py zig-out/bin/squidc-self --baseline /path/to/old/squidc-self --max-ratio 0.5
```

Adapted from Calamari 1fece23. The runner generates 400 functions in a temporary directory to exercise the same C build split as a large program. It builds the source independently with each compiler, alternates the run order five times, checks the output every time and takes medians. No emitted C is edited. The loop shifts bytes and words. The second program checks four different byte access patterns with the new compiler only. The printed ratios measure the loop program on this machine. They do not measure browser frame rates.

## Reproduce the other checks

```sh
zig build --release=fast
zig build test
python3 tests/self.py stage1
cp tmp/self/stage1 zig-out/bin/squidc-self
python3 tests/local_tool.py
python3 tests/cache.py
python3 tests/threads.py
python3 tests/all.py 120 1
python3 tests/self.py compare -j3
python3 tests/native.py 100 1
```

## Work locally

From the root of your own project, use an absolute path to the binary and wrapper. The pin is optional. It records version and SHA-256 in the current directory and refuses to overwrite an existing pin. A pin is specific to the exact executable, including the platform.

```sh
export SQUIDC=/path/to/squidc-self
tool=/path/to/tools/squid-local
"$tool" pin
"$tool" check .
"$tool" --json test . --filter ink
"$tool" --json profile .
```

The JSON report includes the command, working directory, compiler identity and exit status. Check previews byte edits without applying them. Profile separates program output from copy samples. A possible alias points to a nearby direct assignment. Treat that line as a lead. The profiler cannot identify the live owner in general.

Set `SQUID_CACHE_GB` to an integer number of decimal GB. The default target is 10. The compiler leaves recent and in-use objects alone, so space can temporarily exceed the target. The cache test runs under temporary homes.

# Ownership of vector iterators

From the repository root on macOS, with Zig and self compilers built and the library packed, run

```sh
mkdir -p tmp
export SQUID_TEST_JOBS=2 SQUID_JOBS=2
python3 -B bench/ownership/model.py zig-out/bin/squidc zig-out/bin/squidc-self
python3 bench/ownership/run.py /path/to/base/squidc-self zig-out/bin/squidc-self
```

Set TIMING_SLOT to the path of the optional round 3 time_slot.py coordinator to serialize each timed comparison. The optional third argument to run.py replaces self with a previously packed compiler source tree. Both compilers must emit the same C for that control.

The driver copies six unchanged site modules into a temporary directory and calls pictures.hero four times. A second case calls picture.moving with a longer 90-second timeline and seven keyframes. That input increases the share of time spent simulating ink motion. It is a stress case for the unchanged renderer. It compares every byte of stdout across both release builds, profiles and separately instrumented C builds. The instrumented build replaces just the three SQ_COPY notifications with exact counters in temporary C. This assumes a single-threaded application and the current runtime. It measures shared-buffer copies, excluding growth, output and ordinary memory transfers. The model exercises three loops per length against Python. It checks both emitters, sanitizers, forced native execution and exact copies for a unique owner, a live container and a different index.

Release execution and compiler C emission each get one warmup and five alternating pairs. The driver uses /usr/bin/time -l for peak RSS and retired instructions. Wall time includes launching time and the child and reading stdout. The self control includes parsing, checking, code generation and writing the C file. It excludes compiling and linking C. No application sources or generated SVGs are retained.

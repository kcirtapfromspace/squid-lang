# Build Matrix

Use `scripts/build-matrix.sh` for the local release smoke matrix.

It runs the default no-LLVM test suite, runs the LLVM-enabled suite when `llvm-config` is available, checks C emission through `clang`, verifies FFI sidecar determinism, and exercises the import graph cycle/diamond/escape-root fixtures.

The C emission smoke uses `examples/print_hello.sq`; the README hello-world path uses `examples/hello.sq`.

The Zig build option is `-Dwith-llvm=true`; the script prints an explicit skip when `llvm-config` is unavailable.

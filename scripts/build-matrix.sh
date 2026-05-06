#!/usr/bin/env sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$ROOT"

ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-$ROOT/.zig-cache/global}"
export ZIG_GLOBAL_CACHE_DIR

echo "[matrix] default no-LLVM tests"
zig build test

if command -v llvm-config >/dev/null 2>&1; then
  echo "[matrix] LLVM-enabled tests"
  zig build -Dwith-llvm=true test
else
  echo "[matrix] skip LLVM-enabled tests: llvm-config unavailable"
fi

if command -v clang >/dev/null 2>&1; then
  echo "[matrix] C emit + clang link smoke"
  zig-out/bin/squidc emit-c examples/print_hello.sq -o /tmp/squid-hello.c
  clang /tmp/squid-hello.c runtime/squid_runtime.c -Iruntime -o /tmp/squid-hello
  /tmp/squid-hello

  echo "[matrix] FFI sidecar determinism"
  zig-out/bin/squidc emit-c tests/cases/codegen-parity-native/extern_link_sidecar.sq -o /tmp/squid-sidecar-a.c
  zig-out/bin/squidc emit-c tests/cases/codegen-parity-native/extern_link_sidecar.sq -o /tmp/squid-sidecar-b.c
  cmp /tmp/squid-sidecar-a.c.link.txt /tmp/squid-sidecar-b.c.link.txt
else
  echo "[matrix] skip C emit clang smoke and sidecar link check: clang unavailable"
fi

echo "[matrix] import graph end-to-end"
zig-out/bin/squidc check tests/cases/imports/diamond_main.sq
if zig-out/bin/squidc check tests/cases/imports/cycle_a.sq 2>/tmp/squid-cycle.err; then
  echo "expected cycle_a.sq to fail" >&2
  exit 1
fi
grep -q '"code":"IMP_CIRCULAR"' /tmp/squid-cycle.err
if zig-out/bin/squidc check tests/cases/imports/escapes_main.sq 2>/tmp/squid-escape.err; then
  echo "expected escapes_main.sq to fail" >&2
  exit 1
fi
grep -q '"code":"IMP_PATH_ESCAPES_ROOT"' /tmp/squid-escape.err

echo "[matrix] done"

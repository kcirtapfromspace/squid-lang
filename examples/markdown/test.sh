#!/usr/bin/env sh
set -eu

cd "$(dirname "$0")/../.."

"${SQUIDC:-zig-out/bin/squidc}" run examples/markdown/main.sq >/dev/null
diff -u examples/markdown/fixtures/hello.html examples/markdown/fixtures/hello.actual.html
diff -u examples/markdown/fixtures/full.html examples/markdown/fixtures/full.actual.html
diff -u examples/markdown/fixtures/edge.html examples/markdown/fixtures/edge.actual.html

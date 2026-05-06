#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
INPUT="$ROOT/examples/markdown/fixtures/full.md"
OUTPUT="$ROOT/examples/markdown/fixtures/big.md"

: >"$OUTPUT"
for i in $(seq 1 100); do
    if [ "$i" -gt 1 ]; then
        printf '\n' >>"$OUTPUT"
    fi
    cat "$INPUT" >>"$OUTPUT"
done

printf 'wrote %s from %s repeated 100 times\n' "$OUTPUT" "$INPUT"

#!/bin/sh
# Uses an installed squidc for the first five minutes: tools/try.sh PATH-TO-SQUIDC
set -eu
squidc=$1
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
"$squidc" version
"$squidc" new hello
cd hello
"$squidc" run
"$squidc" test
"$squidc" check
cat > args.sq <<'S'
import "std/env"
import "std/json"

struct Greeting { to: Vec(str) }

/// Never below zero.
fn apart(a: i64, b: i64) -> i64
    requires a >= 0 && b >= 0
    ensures result >= 0
    proved
{
    if a > b { a - b } else { b - a }
}

fn main() !io !env !alloc {
    print(json.encode(Greeting { to: env.args() }))
    print(apart(3, 5))
}
S
"$squidc" build args.sq -o args
[ "$(./args you me)" = '{"to":["you","me"]}
2' ]
"$squidc" prove args.sq
SQUID_CONFINED=1 ./args 2>&1 >/dev/null | tee said
grep -q "^confined: \|^not confined: all of it is Squid" said
# What a signature does not say does not compile.
printf 'import "std/env"\n\nfn main() !io !alloc { print(env.args().len()) }\n' > quiet.sq
if "$squidc" check quiet.sq > said 2>&1; then echo "a program without !env read its arguments" >&2; exit 1; fi
grep -q EFF_MISSING said
"$squidc" fix quiet.sq > /dev/null
"$squidc" run quiet.sq
echo "squidc works"

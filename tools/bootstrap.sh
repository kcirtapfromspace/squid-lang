#!/bin/sh
# Builds squidc without the compiler written in Zig: tools/bootstrap.sh START [FOLDER]
#
# START is a compiler to begin with: squidc as one C file, as `squidc build self --emit-c` writes it (plain, .gz or .xz), or a squidc
# that runs here, such as the one of a release. FOLDER is where the work goes, tmp/bootstrap if none is given.
#
# START builds today's self/, what comes out builds it again, and so on, until a compiler writes the very C that it was built
# from. That one builds FOLDER/squidc, and FOLDER/squidc.c is its C. Whatever START was, the end is the same, and it is what the
# way through Zig gives: tests/bootstrap.py holds it to that.
#
# It needs a C compiler ($SQUID_CC or $CC, one word; cc without them) and nothing else. START has its own library and runtime
# inside, not those of compiler/lib. So it must be near enough to today's source to compile it: if it is not, the first step says
# what is missing.
set -eu
start=${1:?"usage: tools/bootstrap.sh START [FOLDER]   START is squidc.c, squidc.c.gz, squidc.c.xz or a squidc"}
case $start in /*) ;; *) start=$PWD/$start ;; esac
work=${2:-}
case $work in "" | /*) ;; *) work=$PWD/$work ;; esac
cd "$(dirname "$0")/.."
work=${work:-$PWD/tmp/bootstrap}
cc=${SQUID_CC:-${CC:-cc}}
# Every stage with the same C compiler, and not with one that squidc may have brought along.
export SQUID_CC="$cc"
# The same as tools/release.sh, but for this machine.
flags="-std=gnu17 -O2 -fno-strict-aliasing -fno-finite-loops -ffp-contract=off -w -pthread"
[ -f "$start" ] || { echo "bootstrap: there is no file $start" >&2; exit 2; }

# FOLDER is emptied of what an earlier run left there. Anything else in it is not ours to delete, and neither is START.
if [ -e "$work" ] || [ -L "$work" ]; then
    [ -d "$work" ] || { echo "bootstrap: $work is not a folder" >&2; exit 2; }
    for f in "$work"/* "$work"/.[!.]* "$work"/..?*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        case ${f##*/} in
        squidc | squidc.c | stage[0-9] | stage0.c | stage-again | stage-again.c | c[0-9].c | cache-[0-9] | cache-last) ;;
        *) echo "bootstrap: $work has ${f##*/} in it, which is not from here; name a folder for this alone" >&2; exit 2 ;;
        esac
        # START by another name: a link to a file in here.
        if [ "$start" -ef "$f" ]; then inside=yes; fi
    done
    from=$(cd "$(dirname "$start")" && pwd -P)
    into=$(cd "$work" && pwd -P)
    case $from/ in "$into"/*) inside=yes ;; esac
    if [ -n "${inside:-}" ]; then
        echo "bootstrap: $start is in $work, which is emptied first; put it somewhere else" >&2
        exit 2
    fi
    rm -rf "$work"/squidc "$work"/squidc.c "$work"/stage[0-9] "$work"/stage0.c "$work"/stage-again "$work"/stage-again.c "$work"/c[0-9].c "$work"/cache-[0-9] "$work"/cache-last
fi
mkdir -p "$work"

case $start in
*.c | *.c.gz | *.c.xz)
    case $start in
    *.gz) gzip -dc "$start" > "$work/stage0.c" ;;
    *.xz) xz -dc "$start" > "$work/stage0.c" ;;
    *) cp "$start" "$work/stage0.c" ;;
    esac
    # shellcheck disable=SC2086
    "$cc" $flags -o "$work/stage0" "$work/stage0.c" -lm
    ;;
*) cp "$start" "$work/stage0" ;;
esac
said=$("$work/stage0" version) || { echo "bootstrap: $start does not run here" >&2; exit 2; }
case $said in squidc\ *) ;; *) echo "bootstrap: $start is not squidc: it says $said" >&2; exit 2 ;; esac
echo "stage 0: $said, from $(basename "$start")"

# The C that stage i writes for today's compiler is c(i+1), and stage i+1 is built from it. When stage i writes what it was built
# from, nothing can change any more.
i=0
while :; do
    next=$((i + 1))
    # Never a program that another stage has left in the cache.
    export SQUID_CACHE="$work/cache-$i"
    # self/src/library.sq: the library, the runtime and the guide of today, for the compiler to carry.
    "$work/stage$i" run self/pack.sq
    "$work/stage$i" build self --emit-c -o "$work/c$next.c"
    if [ "$i" -gt 0 ] && cmp -s "$work/c$i.c" "$work/c$next.c"; then break; fi
    if [ "$i" -ge 3 ]; then
        echo "bootstrap: four compilers in a row, and each writes another C for the next: $work/c1.c to c4.c" >&2
        exit 1
    fi
    "$work/stage$i" build self -o "$work/stage$next" > /dev/null
    echo "stage $next: $("$work/stage$next" version), built by stage $i"
    i=$next
done
# Stage i is today's compiler from today's C. But the one that built it may still have had START's runtime inside, which has a
# say in how a program is put together. So it builds itself once more. If that gives another file, that one has to write the
# same C and to build the same file again.
"$work/stage$i" build self -o "$work/squidc" > /dev/null
if ! cmp -s "$work/stage$i" "$work/squidc"; then
    export SQUID_CACHE="$work/cache-last"
    "$work/squidc" build self --emit-c -o "$work/stage-again.c"
    if ! cmp -s "$work/c$i.c" "$work/stage-again.c"; then
        echo "bootstrap: the compiler at the end writes another C than the one it was built from: $work/c$i.c, $work/stage-again.c" >&2
        exit 1
    fi
    "$work/squidc" build self -o "$work/stage-again" > /dev/null
    if ! cmp -s "$work/squidc" "$work/stage-again"; then
        echo "bootstrap: the same C, and still the compiler builds another file each time: $work/squidc, $work/stage-again" >&2
        exit 1
    fi
fi
mv "$work/c$i.c" "$work/squidc.c"
rm -rf "$work"/stage[0-9] "$work"/stage0.c "$work"/stage-again "$work"/stage-again.c "$work"/c[0-9].c "$work"/cache-[0-9] "$work"/cache-last
echo "stage $i writes the C that it was built from ($(wc -c < "$work/squidc.c" | tr -d ' ') bytes), and builds itself to the same file: $work/squidc"
cd "$work"
sha256sum squidc.c squidc 2> /dev/null || shasum -a 256 squidc.c squidc

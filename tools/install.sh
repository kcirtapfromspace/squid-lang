#!/bin/sh
# Puts squidc in ~/.local/bin, or in $SQUID_BIN:
#   curl -fsSL https://squid-lang.org/install.sh | sh
# It also fetches the C compiler that squidc works with, LLVM as the Zig project builds it (50 MB, from ziglang.org), into
# ~/.local/share/squid, or $SQUID_HOME. SQUID_LLVM=no leaves it out; squidc then works with `cc`.
# SQUID_VERSION picks a release; without it, the latest.
set -eu

main() {
    bin=${SQUID_BIN:-$HOME/.local/bin}
    releases=https://github.com/kcirtapfromspace/squid-lang/releases
    if [ -n "${SQUID_VERSION:-}" ]; then url=$releases/download/$SQUID_VERSION; else url=$releases/latest/download; fi
    url=${SQUID_URL:-$url}

    case "$(uname -s)" in
    Darwin) system=macos ;;
    Linux) system=linux ;;
    *) fail "there is no build for $(uname -s); see the README for building it yourself" ;;
    esac
    case "$(uname -m)" in
    arm64 | aarch64) machine=aarch64 ;;
    x86_64 | amd64) machine=x86_64 ;;
    *) fail "there is no build for $(uname -m); see the README for building it yourself" ;;
    esac
    # A shell under Rosetta calls itself Intel.
    if [ "$system" = macos ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ]; then machine=aarch64; fi

    file=squidc-$machine-$system.tar.gz
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp" "$bin/.squidc.$$"' EXIT
    trap 'exit 1' HUP INT TERM
    get "$url/SHA256SUMS" "$tmp/SHA256SUMS" || fail "could not download $url/SHA256SUMS"
    get "$url/$file" "$tmp/$file" || fail "could not download $url/$file"
    [ "$(listed "$file" "$tmp/SHA256SUMS")" = "$(sum "$tmp/$file")" ] || fail "$file is damaged: its checksum is not the published one"

    tar -xzf "$tmp/$file" -C "$tmp" squidc
    mkdir -p "$bin"
    # Beside it first, then in its place, so that a running squidc is not disturbed.
    cp "$tmp/squidc" "$bin/.squidc.$$"
    chmod 755 "$bin/.squidc.$$"
    mv -f "$bin/.squidc.$$" "$bin/squidc"
    "$bin/squidc" version
    echo "installed in $bin"

    home=${SQUID_HOME:-$HOME/.local/share/squid}
    if [ "${SQUID_LLVM:-yes}" = no ]; then
        rm -f "$home/cc"
    elif [ -n "$(listed llvm.sums "$tmp/SHA256SUMS")" ]; then
        # Not in a condition: there `set -e` would not count.
        set +e
        (llvm)
        got=$?
        set -e
        if [ $got != 0 ]; then
            if [ -x "$home/cc" ]; then echo "squid: the LLVM from before stays" >&2; else echo "squid: squidc works without LLVM, with \`cc\`" >&2; fi
        fi
    fi
    # The first program builds what all later ones share, a second or two.
    printf 'fn main() !io { print("works") }\n' > "$tmp/works.sq"
    "$bin/squidc" run "$tmp/works.sq" >/dev/null 2>&1 || true
    if [ ! -x "$home/cc" ] && ! command -v "${SQUID_CC:-cc}" >/dev/null; then echo "squidc needs a C compiler too: xcode-select --install, or apt install clang"; fi
    case ":$PATH:" in *":$bin:"*) ;; *) echo "add it to your PATH:  export PATH=\"$bin:\$PATH\"" ;; esac
}

# Each installation has a folder of its own. `cc` beside them names the one that counts and is replaced in one step, so that a
# build that runs meanwhile, a second installer, or one that is stopped, finds all of it or what was there before.
llvm() {
    set -e
    get "$url/llvm.sums" "$tmp/llvm.sums"
    [ "$(listed llvm.sums "$tmp/SHA256SUMS")" = "$(sum "$tmp/llvm.sums")" ] || fail "llvm.sums is damaged: its checksum is not the published one"
    from=$(awk -v f="/zig-$machine-$system-" 'index($2, f) { print $2 }' "$tmp/llvm.sums")
    want=$(awk -v f="/zig-$machine-$system-" 'index($2, f) { print $1 }' "$tmp/llvm.sums")
    [ -n "$want" ] || fail "llvm.sums names nothing for $machine-$system"
    mkdir -p "$home"
    target=$machine-$system
    if [ "$system" = linux ]; then
        # Programs are made for the C library of this machine. Where that is not glibc, they carry musl with them.
        case "$(getconf GNU_LIBC_VERSION 2>/dev/null || true)" in
        "glibc 2."*) minor=$(getconf GNU_LIBC_VERSION | sed 's/glibc 2\.\([0-9]*\).*/\1/') && target=$target-gnu.2.$((minor > 43 ? 43 : minor)) ;;
        *) target=$target-musl ;;
        esac
    fi
    before=$(sed -n 's/^folder=//p' "$home/cc" 2>/dev/null || true)
    name=llvm-$(echo "$want" | cut -c1-16)
    new=$(mktemp -d "$home/new.XXXXXX")
    trap 'rm -rf "$new"' EXIT
    trap 'exit 1' HUP INT TERM
    case "$before" in "$name".*) if works "$before"; then return 0; fi ;; esac

    echo "fetching LLVM from ziglang.org, 50 MB"
    get "$from" "$tmp/zig.tar.xz" || fail "could not download $from"
    [ "$want" = "$(sum "$tmp/zig.tar.xz")" ] || fail "$from is damaged: its checksum is not the expected one"
    tar -xJf "$tmp/zig.tar.xz" -C "$new" || fail "could not unpack it; is \`xz\` installed?"
    mv "$new"/zig-* "$new/zig"
    # What only other systems need is more than half of it.
    lib=$new/zig/lib
    rm -rf "$new/zig/doc" "$lib/docs" "$lib/init" "$lib/build-web" "$lib/libcxx" "$lib/libcxxabi" "$lib/libtsan"
    rm -rf "$lib/libc/mingw" "$lib/libc/freebsd" "$lib/libc/netbsd" "$lib/libc/openbsd"
    for d in "$lib"/libc/include/*; do
        case "$system:${d##*/}" in
        macos:*darwin* | linux:any-linux-* | linux:generic-* | "linux:$machine-linux-"* | linux:x86-linux-* | *:wasm*) ;;
        *) rm -rf "$d" ;;
        esac
    done
    name=$name.${new##*.}
    mv "$new/zig" "$home/$name"
    works "$name" || { rm -rf "${home:?}/$name"; fail "LLVM does not work on this machine"; }
    # A build may still use the one before. It goes with the first installation that comes a day after it was replaced.
    find "$home" -maxdepth 1 -type d -name 'llvm-????????????????.??????' ! -name "$name" -mtime +0 -exec rm -rf {} +
}

# Makes a program with the LLVM in folder $1 and puts it into use. The first program takes some seconds, better now than later.
works() {
    caches='${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}'
    if [ "$system" = macos ]; then caches='${HOME:-/tmp}/Library/Caches'; fi
    cat > "$new/cc" <<EOF || return 1
#!/bin/sh
# The C compiler that squidc uses for programs that need no library of the system. tools/install.sh writes this file.
level=
folder=$1
here=\${0%/*}
here=\${here%/new.??????}/\$folder
cache=\${SQUID_CACHE:-$caches/squid}/llvm
export ZIG_LIB_DIR="\$here/lib" ZIG_GLOBAL_CACHE_DIR="\$cache" ZIG_LOCAL_CACHE_DIR="\$cache"
# Zig makes -O2 of -O1 and -O3. What clang hears last counts.
for x; do case "\$x" in -O[0-3]) level=\$x ;; esac; done
exec "\$here/zig" cc -target $target -fno-sanitize=undefined "\$@" \${level:+-Xclang "\$level"}
EOF
    printf '#include <stdio.h>\nint main(void) { puts("works"); return 0; }\n' > "$new/try.c" &&
        chmod 755 "$new/cc" &&
        "$new/cc" -O1 -pthread -o "$new/try" "$new/try.c" -lm >/dev/null 2>&1 &&
        [ "$("$new/try" 2>/dev/null)" = works ] || return 1
    if [ -n "$before" ] && [ "$before" != "$1" ] && [ -d "$home/$before" ]; then touch "$home/$before"; fi
    touch "$home/$1" && mv -f "$new/cc" "$home/cc"
}

get() { curl -fsSL --retry 3 -o "$2" "$1"; }
sum() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | cut -d' ' -f1; }
listed() { awk -v f="$1" '$2 == f { print $1 }' "$2"; }
fail() {
    echo "squid: $1" >&2
    exit 1
}
main

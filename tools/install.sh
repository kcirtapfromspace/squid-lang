#!/bin/sh
# Puts squidc in ~/.local/bin, or in $SQUID_BIN, and the C compiler that it uses in ~/.local/share/squid, or in $SQUID_HOME:
#   curl -fsSL https://squid-lang.org/install.sh | sh
# SQUID_VERSION picks a release; without it, the latest. SQUID_LLVM=no leaves the C compiler out (45 MB); squidc then uses `cc`.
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
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 -o "$tmp/SHA256SUMS" "$url/SHA256SUMS" || fail "could not download $url/SHA256SUMS"
    get "$file"

    llvm=squid-llvm-$machine-$system.tar.xz
    if [ "${SQUID_LLVM:-yes}" != no ] && grep -q " $llvm\$" "$tmp/SHA256SUMS"; then
        home=${SQUID_HOME:-$HOME/.local/share/squid}
        mkdir -p "$home"
        # The same one again is not worth 45 MB.
        if [ "$(cat "$home/llvm/sum" 2>/dev/null || true)" != "$(sum_of "$llvm")" ]; then
            get "$llvm"
            tar -xJf "$tmp/$llvm" -C "$tmp" || fail "could not unpack $llvm; is \`xz\` there?"
            sum_of "$llvm" > "$tmp/llvm/sum"
            rm -rf "$home/llvm.new" "$home/llvm.old"
            mv "$tmp/llvm" "$home/llvm.new"
            if [ -d "$home/llvm" ]; then mv "$home/llvm" "$home/llvm.old"; fi
            mv "$home/llvm.new" "$home/llvm"
            rm -rf "$home/llvm.old"
        fi
        own=$home/llvm/cc
    fi

    tar -xzf "$tmp/$file" -C "$tmp" squidc
    mkdir -p "$bin"
    # Beside it first, then in its place, so that a running squidc is not disturbed.
    cp "$tmp/squidc" "$bin/.squidc.new"
    chmod 755 "$bin/.squidc.new"
    mv -f "$bin/.squidc.new" "$bin/squidc"
    "$bin/squidc" version
    echo "installed in $bin"
    case ":$PATH:" in *":$bin:"*) ;; *) echo "add it to your PATH:  export PATH=\"$bin:\$PATH\"" ;; esac
    if [ -z "${own:-}" ]; then command -v "${SQUID_CC:-cc}" >/dev/null || echo "squidc needs a C compiler too: xcode-select --install, or apt install clang"; fi
}
sum_of() { awk -v f="$1" '$2 == f { print $1 }' "$tmp/SHA256SUMS"; }
get() {
    curl -fsSL --retry 3 -o "$tmp/$1" "$url/$1" || fail "could not download $url/$1"
    have=$({ sha256sum "$tmp/$1" 2>/dev/null || shasum -a 256 "$tmp/$1"; } | cut -d' ' -f1)
    want=$(sum_of "$1")
    if [ -z "$want" ] || [ "$want" != "$have" ]; then fail "$1 is damaged: its checksum is not the published one"; fi
}
fail() {
    echo "squid: $1" >&2
    exit 1
}
main

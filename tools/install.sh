#!/bin/sh
# Puts squidc in ~/.local/bin, or in $SQUID_BIN:
#   curl -fsSL https://raw.githubusercontent.com/kcirtapfromspace/squid-lang/main/tools/install.sh | sh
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
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 -o "$tmp/$file" "$url/$file" || fail "could not download $url/$file"
    curl -fsSL --retry 3 -o "$tmp/SHA256SUMS" "$url/SHA256SUMS" || fail "could not download $url/SHA256SUMS"
    want=$(awk -v f="$file" '$2 == f { print $1 }' "$tmp/SHA256SUMS")
    have=$({ sha256sum "$tmp/$file" 2>/dev/null || shasum -a 256 "$tmp/$file"; } | cut -d' ' -f1)
    if [ -z "$want" ] || [ "$want" != "$have" ]; then fail "$file is damaged: its checksum is not the published one"; fi

    tar -xzf "$tmp/$file" -C "$tmp" squidc
    mkdir -p "$bin"
    # Beside it first, then in its place, so that a running squidc is not disturbed.
    cp "$tmp/squidc" "$bin/.squidc.new"
    chmod 755 "$bin/.squidc.new"
    mv -f "$bin/.squidc.new" "$bin/squidc"
    "$bin/squidc" version
    echo "installed in $bin"
    case ":$PATH:" in *":$bin:"*) ;; *) echo "add it to your PATH:  export PATH=\"$bin:\$PATH\"" ;; esac
    command -v "${SQUID_CC:-cc}" >/dev/null || echo "squidc needs a C compiler too: xcode-select --install, or apt install clang"
}
fail() {
    echo "squid: $1" >&2
    exit 1
}
main

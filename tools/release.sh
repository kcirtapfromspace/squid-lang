#!/bin/sh
# Builds squidc for every system, from any system: tools/release.sh [FOLDER]
set -eu
cd "$(dirname "$0")/.."
out=${1:-dist}
version=$(sed -n 's/^pub const version = "\(.*\)";/\1/p' compiler/main.zig)
if [ -n "${TAG:-}" ] && [ "$TAG" != "v$version" ]; then
    echo "the tag is $TAG, but compiler/main.zig says $version" >&2
    exit 1
fi
if ! grep -q "^const VERSION = \"$version\"" self/src/main.sq; then
    echo "compiler/main.zig says $version, self/src/main.sq something else" >&2
    exit 1
fi
rm -rf "$out"
mkdir -p "$out"
# What people get is the compiler written in Squid. The one in Zig makes it: once as C, and that for every system.
zig build --release=safe
zig-out/bin/squidc run self/pack.sq
zig-out/bin/squidc build self --emit-c -o "$out/squidc.c"
for target in aarch64-macos x86_64-macos aarch64-linux-musl x86_64-linux-musl; do
    name=squidc-${target%-musl}
    mkdir "$out/$name"
    zig cc -target $target -std=gnu17 -O2 -fno-strict-aliasing -fno-finite-loops -ffp-contract=off -w -s -pthread \
        -o "$out/$name/squidc" "$out/squidc.c" -lm
    cp LICENSE-MIT LICENSE-APACHE "$out/$name"
    # Flat, so that the file can be put anywhere.
    tar --no-xattrs -czf "$out/$name.tar.gz" -C "$out/$name" squidc LICENSE-MIT LICENSE-APACHE
    rm -r "$out/$name"
done
rm "$out/squidc.c"
# The C compiler that goes with it. LLVM_PACKS is a folder that has them already.
for target in aarch64-macos x86_64-macos aarch64-linux x86_64-linux; do
    if [ -f "${LLVM_PACKS:-}/squid-llvm-$target.tar.xz" ]; then cp "$LLVM_PACKS/squid-llvm-$target.tar.xz" "$out/"; else tools/llvm.sh $target "$out"; fi
done
cd "$out"
{ sha256sum ./*.tar.* 2>/dev/null || shasum -a 256 ./*.tar.*; } | sed 's|\./||' > SHA256SUMS
cat SHA256SUMS

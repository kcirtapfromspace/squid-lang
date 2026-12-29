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
rm -rf "$out"
mkdir -p "$out"
for target in aarch64-macos x86_64-macos aarch64-linux-musl x86_64-linux-musl; do
    name=squidc-${target%-musl}
    zig build --release=safe -Dtarget=$target -p "$out/$name"
    # Flat, so that the file can be put anywhere.
    tar --no-xattrs -czf "$out/$name.tar.gz" -C "$out/$name/bin" squidc
    rm -r "$out/$name"
done
cd "$out"
{ sha256sum ./*.tar.gz 2>/dev/null || shasum -a 256 ./*.tar.gz; } | sed 's|\./||' > SHA256SUMS
cat SHA256SUMS

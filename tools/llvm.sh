#!/bin/sh
# Packs the C compiler that squidc brings along, LLVM in one folder: tools/llvm.sh TARGET [FOLDER]
# TARGET is aarch64-macos, x86_64-macos, aarch64-linux or x86_64-linux. It is Zig's build of clang, lld and the C libraries,
# without what is not needed for programs of the machine itself.
set -eu
cd "$(dirname "$0")/.."
target=$1
out=${2:-dist}
version=0.16.0
machine=${target%-*} system=${target#*-}
mkdir -p "$out"
out=$(cd "$out" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
want=$(awk -v f="zig-$target-$version.tar.xz" '$2 == f { print $1 }' tools/llvm.sums)
[ -n "$want" ] || { echo "tools/llvm.sums has no checksum for $target" >&2; exit 1; }
curl -fsSL --retry 3 -o "$tmp/zig.tar.xz" "https://ziglang.org/download/$version/zig-$target-$version.tar.xz"
have=$({ sha256sum "$tmp/zig.tar.xz" 2>/dev/null || shasum -a 256 "$tmp/zig.tar.xz"; } | cut -d' ' -f1)
[ "$want" = "$have" ] || { echo "Zig for $target is not the one in tools/llvm.sums" >&2; exit 1; }
tar -xJf "$tmp/zig.tar.xz" -C "$tmp"
zig=$tmp/zig-$target-$version pack=$tmp/llvm
mkdir -p "$pack/lib/libc/include"
cp "$zig/zig" "$pack/zig"
cp "$zig/LICENSE" "$pack/LICENSE-ZIG"
for d in include compiler compiler_rt std libunwind; do cp -R "$zig/lib/$d" "$pack/lib/"; done
cp "$zig"/lib/*.zig "$zig"/lib/*.h "$pack/lib/"
case $system in
macos) libc="darwin" include="any-darwin-any" abi= ;;
linux) libc="glibc musl" include="any-linux-any generic-glibc generic-musl $machine-linux-gnu $machine-linux-musl" abi=-gnu.2.28 ;;
esac
# 32-bit and 64-bit Intel share their headers.
if [ "$system-$machine" = linux-x86_64 ]; then include="$include x86-linux-gnu x86-linux-musl x86-linux-any"; else include="$include $machine-linux-any"; fi
for d in $libc; do cp -R "$zig/lib/libc/$d" "$pack/lib/libc/"; done
for d in $include; do if [ -d "$zig/lib/libc/include/$d" ]; then cp -R "$zig/lib/libc/include/$d" "$pack/lib/libc/include/"; fi; done
cat > "$pack/cc" <<EOF
#!/bin/sh
# The C compiler that squidc uses for programs that need no libraries of the system.
here=\${0%/*}
export ZIG_LIB_DIR="\$here/lib" ZIG_GLOBAL_CACHE_DIR="\${SQUID_CACHE:-\${XDG_CACHE_HOME:-\$HOME/.cache}/squid}/llvm"
exec "\$here/zig" cc -target $target$abi -fno-sanitize=undefined "\$@"
EOF
chmod 755 "$pack/cc"
name=squid-llvm-$target
tar --no-xattrs -cf - -C "$tmp" llvm | xz -T0 -6 > "$out/$name.tar.xz"
ls -l "$out/$name.tar.xz" | awk '{print $5, $9}'

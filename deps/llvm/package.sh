#!/bin/sh
# Stage the two Mac executables and the resources used by the comparison compiler.
set -eu
src=$1 build=$2 archive=$3
work=$(mktemp -d "${archive%/*}/llvm-stage.XXXXXX")
trap 'rm -rf "$work"' EXIT
stage="$work/package"
mkdir -p "$stage/bin" "$stage/licenses"
strip -o "$stage/bin/garden-llvm" "$build/bin/garden-llvm"
strip -o "$stage/bin/llvm" "$build/bin/llvm"
cp "$build/cell.flags" "$stage/cell.flags"
for component in core arm-common aarch64; do
  cmake --install "$build" --prefix "$(cd "$stage" && pwd)" --component "$component-resource-headers"
done
cp "$src/llvm/lib/Support/COPYRIGHT.regex" "$stage/licenses/regex.txt"
for unit in xxhash.cpp ConvertUTF.cpp UnicodeNameToCodepointGenerated.cpp regstrlcpy.c MD5.cpp; do
  sed -n '/^\/\*$/,/^ *\*\//{ p; /^ *\*\//q; }' "$src/llvm/lib/Support/$unit" > "$stage/licenses/${unit%.*}.txt"
  test -s "$stage/licenses/${unit%.*}.txt"
done
cp "$src/llvm/lib/Support/BLAKE3/LICENSE" "$stage/licenses/BLAKE3.txt"
for project in clang llvm lld; do
  cp "$src/$project/LICENSE.TXT" "$stage/licenses/$project.txt"
done
COPYFILE_DISABLE=1 tar --no-xattrs -C "$stage" -cJf "$work/package.tar.xz" bin lib licenses cell.flags
mv -f "$work/package.tar.xz" "$archive"
shasum -a 256 "$archive"

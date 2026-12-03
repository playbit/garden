#!/bin/sh
# host/macos/package.sh: Garden.app as it runs by itself (docs/vzrun.md 9).
# _build/release/Garden.app: a copy of the bundle make built, with what a
# repository otherwise gives vzrun in its Contents/Resources: the kernel,
# the loader, and the first disk with its version (host/macos/standalone.swift
# says what each is); and what a repository gives the build of a program,
# the SDK. Signed ad hoc, so it runs on this Mac as it is;
# host/macos/notarize.sh signs it for other Macs. Run by hand, after a make.
# The last run's app is removed first, and this one is made in
# _build/release/part and moved into place last, when every step and
# check has passed: a run that fails, however early, leaves no app, which
# notarize.sh would otherwise take as it is.
#
# The disk is made by running it: an instance of its own, package, booted
# without a window on a new store, in which this build's binaries are staged
# as a root and the root activated, and src/ is imported into the source
# graph, each as garden does it for a person. What is left on the store is
# the disk: a root in its boot space that sv boots with no binary on the
# line, and nothing a test wrote. Two runs make two disks, since a store's
# ids are random; what they hold is named by its hashes and is the same,
# but for the source graph's commit, which has the time of its import.
set -eu
cd "$(dirname "$0")/../.."
_err() { echo "$0: $*" >&2; exit 1; }
out=_build/release
rm -rf "$out"
[ $# -eq 0 ] || { echo "usage: $0" >&2; exit 1; }

garden=_build/garden
bundle=_build/Garden.app
for f in _build/Garden.app.ok _build/loader.cpio _build/linux/Image _build/sv \
  _build/apps/init.bin _build/apps/gateway.bin _build/apps/replicator.bin \
  _build/apps/source.bin _build/apps/gpu.bin _build/apps/home.g.bin _build/apps/clipboard.g.bin \
  _build/apps/quicprovider.g.bin _build/apps/gardenap.g.bin _build/apps/vault.g.bin \
  _build/app.env _build/tests/counter.g.bin; do
  [ -f "$f" ] || _err "$f: no such file (did you run make?)"
done
[ -f $bundle/Contents/Resources/Assets.car ] \
  || _err "$bundle has no icon: make builds it with actool, which is Xcode's"
[ -f $bundle/Contents/Resources/skill/SKILL.md ] && [ -x $bundle/Contents/Resources/skill/garden ] \
  || _err "$bundle has no skill, or its link to garden leads nowhere (did you run make?)"

# Make the runtime and the release references with the pinned backend.
gmake release-sdk
ref=_build/release-sdk

part=$out/part
app=$out/Garden.app
res=$part/Garden.app/Contents/Resources
mkdir -p "$part"
trap 'rm -rf "$part"' EXIT
ditto $bundle "$part/Garden.app"
cp host/macos/amazon-root-ca-3.pem "$res/garden-ap.pem"
cp _build/linux/Image "$res/Image"
cp _build/loader.cpio "$res/initramfs.cpio"
shasum -a 256 "$res/Image" "$res/initramfs.cpio" | cut -d' ' -f1 | xxd -r -p > "$res/build-images"
# Ship the notices for the fonts and Unicode data in the disk's source graph.
mkdir -p "$res/licenses"
cp tools/ui-assets/DepartureMono-LICENSE.txt tools/ui-assets/Inter-LICENSE.txt tools/ui-assets/Unicode-LICENSE.txt "$res/licenses/"
cp tools/ui-assets/colr/LICENSE "$res/licenses/NotoColorEmoji-LICENSE.txt"

# The disk. src/ is imported from a copy, since an import writes the
# commit it made into the directory, .base, which is the repository's own
# instance's to say. An instance left running by a step that failed is
# ended on the way out, and its store removed.
rm -f _build/package.store.img
cp -R src "$part/src"
rm -f "$part/src/.base"
trap '$garden halt -n package >/dev/null 2>&1 || true; rm -rf "$part" _build/package.store.img' EXIT
$garden boot -n package offscreen=1 service=0 gateway=0 source=1 _build/apps/gateway.bin _build/apps/source.bin >/dev/null
$garden src -n package import "$part/src" >/dev/null
staged=$($garden stage -n package sv=_build/sv init=_build/apps/init.bin \
  gateway=_build/apps/gateway.bin \
  source=_build/apps/source.bin gpu=_build/apps/gpu.bin home=$ref/apps/home.g.bin \
  quic=$ref/apps/quicprovider.g.bin gardenap=$ref/apps/gardenap.g.bin clipboard=$ref/apps/clipboard.g.bin \
  vault=$ref/apps/vault.g.bin replicator=_build/apps/replicator.bin)
root=$(printf '%s\n' "$staged" | sed -n 's/^garden: staged the root \([0-9a-f]*\) .*/\1/p')
[ -n "$root" ] || _err "garden stage named no root: $staged"
# The disk's version is its root's hash: what the app compares with the
# version of the disk a person has (standalone.swift). The root is the sv,
# the init and the roles' binaries this build made, and its hash is another
# when any of them is. No app replaces the root of a disk a person has, so
# an app's own disk is the only way its system reaches them, and a disk
# another root's app unpacked is the one to offer a new disk for. Nobody
# raises a number, and nothing is weighed.
echo "$root" > "$res/disk.version"
$garden activate -n package "$root" >/dev/null
# The root is good when its gateway answers. That its home drew is looked
# at here: a home that ends badly ends the run (apps/init.c), and one that
# draws nothing would be a disk with an empty screen.
drawn=
for turn in 1 2 3 4 5 6 7 8 9 10; do
  if $garden tree -n package | grep -q '^cell/'; then
    drawn=1
    break
  fi
  sleep 0.3
done
[ -n "$drawn" ] || _err "the root's home put nothing on screen within 3 s: $($garden tree -n package | head -n 1)"
$garden halt -n package >/dev/null
trap 'rm -rf "$part"' EXIT
mv _build/package.store.img "$part/disk.img"
# The Mac's tar records the file's holes: 16 GiB of which a few MiB are
# written is a few hundred KiB, and unpacks in a few hundredths of a second.
/usr/bin/tar -cJf "$res/disk.tar.xz" -C "$part" disk.img

# Keep the SDK's paths relative to its own directory, as in make's record.
sdk=$res/sdk
mkdir -p "$sdk"
cp tools/build-app.sh "$sdk/build-app.sh"
cp "$ref/app.env" "$sdk/app.env"
cp "$ref/garden-llvm" "$part/Garden.app/Contents/MacOS/garden-llvm"
cp "$ref"/licenses/*.txt "$res/licenses/"
. "$sdk/app.env"
for f in $APP_OBJS; do
  mkdir -p "$sdk/${f%/*}"
  cp "$ref/$f" "$sdk/$f"
done
# Copy the Garden and builtin headers reached by the generated C, keeping
# the builtin headers at Clang's relative resource path.
mkdir -p "$sdk/cell"
cp "$ref/cell/cell.ld" "$sdk/cell/cell.ld"
for f in $(cat "$ref/headers"); do
  dest=${f#"$ref"/}
  mkdir -p "$sdk/${dest%/*}"
  cp "$f" "$sdk/$dest"
done
# Compare the installed tools and copied SDK against make's pinned ELF builds.
mkdir -p "$part/check/include"
echo '#error the SDK read a header from the caller environment' > "$part/check/include/stdint.h"
for p in sys.home.main tests.counter.main; do
  top=${p%%.*}
  if [ "$top" = sys ]; then top=apps; fi
  n=${p#*.}
  n=${n%.main}
  built=$(CPATH="$PWD/$part/check/include" PATH=/usr/bin:/bin "$sdk/build-app.sh" "$p" "$part/src" "$part/check/$top") || _err "the SDK does not build $p"
  cmp -s "$built" "$ref/$top/$n.g.bin" || _err "the SDK builds $p unlike make, which built $ref/$top/$n.g.bin"
done

# The bundle's signature seals what was added. codesign says on its
# standard error that it replaced the signature make made, and says there
# why when it fails, which is then said.
codesign --force --sign - "$part/Garden.app/Contents/MacOS/garden-llvm"
codesign --force --sign - --entitlements host/macos/Garden.entitlements "$part/Garden.app" 2> "$part/codesign.err" \
  || { cat "$part/codesign.err" >&2; _err "codesign could not sign $part/Garden.app"; }
codesign --verify --strict --deep "$part/Garden.app"
# The bundle's own modification date is this package's: the copy has the
# date of make's bundle, which a package of the same programs with another
# disk would share, and macOS keeps the icon it draws for a running
# application by the bundle's path and that date (Makefile, the bundle's
# signing; docs/vzrun.md 9).
touch "$part/Garden.app"
mv "$part/Garden.app" "$app"
rm -rf "$part"
echo "$app: root $root, which is its disk's version"

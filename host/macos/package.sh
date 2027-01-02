#!/bin/sh
# host/macos/package.sh: Garden.app as it runs by itself (docs/vzrun.md 9).
# _build/release/Garden.app: a copy of the bundle make built, with what a
# repository otherwise gives vzrun in its Contents/Resources: the kernel,
# the loader, and the first disk with its version (host/macos/standalone.swift
# says what each is). The loader carries the G compiler, Source its link inputs.
# Signed ad hoc, so it runs on this Mac as it is;
# host/macos/notarize.sh signs it for other Macs. Run by hand.
# The last run's app is removed first, and this one is made in
# _build/release/part and moved into place last, when every step and
# check has passed: a run that fails, however early, leaves no app, which
# notarize.sh would otherwise take as it is.
#
# The disk is made by running it: an instance of its own, package, booted
# without a window on a new store, in which this build's binaries are staged
# as a root and the root activated, and src/ is imported into the source
# graph, each as garden does it for a person. What is left on the store is
# the disk: a root in its boot space that Bedrock boots with no binary on the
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
# Make what ships from the sources there are now. A program that another
# worktree built is a development build's, so this one is built here.
export GARDEN_PROGRAM_CACHE=
rm -f _build/src.programs
gmake build
[ -f $bundle/Contents/Resources/Assets.car ] \
  || _err "$bundle has no icon: make builds it with actool, which is Xcode's"
[ -f $bundle/Contents/Resources/skill/SKILL.md ] && [ -x $bundle/Contents/Resources/skill/garden ] \
  || _err "$bundle has no skill, or its link to garden leads nowhere"

# A test, which make leaves out, to compare the guest's build of it with.
tools/build-app.sh tests.counter.main > /dev/null

part=$out/part
app=$out/Garden.app
res=$part/Garden.app/Contents/Resources
mkdir -p "$part"
trap 'rm -rf "$part"' EXIT
ditto $bundle "$part/Garden.app"
cp _build/linux/Image "$res/Image"
cp _build/loader.cpio "$res/initramfs.cpio"
mkdir -p "$res/bootstrap/apps"
# Stage the trusted roles from the same sealed loader the bundle will boot.
tar -xOf "$res/initramfs.cpio" init > "$res/bootstrap/bedrock"
tar -xOf "$res/initramfs.cpio" garden/_build/apps/init.bin > "$res/bootstrap/apps/init.bin"
tar -xOf "$res/initramfs.cpio" garden/_build/apps/bootstrap.g.bin > "$res/bootstrap/apps/bootstrap.g.bin"
# The root this app ships, in the words of garden stage, each file beside the
# list: its disk is made from it below, and garden try-update brings another
# version's disk to the same root.
for role in gateway.g quicprovider.g gardenap.g vault.g fs.g source; do
  tar -xOf "$res/initramfs.cpio" "garden/_build/apps/$role.bin" > "$res/bootstrap/apps/$role.bin"
done
cp _build/apps/gpu.g.bin _build/apps/clipboard.g.bin _build/apps/replicator.g.bin _build/programs/sys/home/drawings.g.bin "$res/bootstrap/apps/"
cat > "$res/bootstrap/root" <<'END'
bedrock=bedrock
init=apps/init.bin
gateway=apps/gateway.g.bin
source=apps/source.bin
gpu=apps/gpu.g.bin
home=apps/drawings.g.bin
fs=apps/fs.g.bin
quic=apps/quicprovider.g.bin
gardenap=apps/gardenap.g.bin
clipboard=apps/clipboard.g.bin
vault=apps/vault.g.bin
replicator=apps/replicator.g.bin
END
shasum -a 256 "$res/Image" "$res/initramfs.cpio" | cut -d' ' -f1 | xxd -r -p > "$res/build-images"
# Ship the notices for the fonts and Unicode data in the disk's source graph.
mkdir -p "$res/licenses"
cp tools/ui-assets/Inter-LICENSE.txt tools/ui-assets/Unicode-LICENSE.txt "$res/licenses/"
cp tools/ui-assets/colr/LICENSE "$res/licenses/NotoColorEmoji-LICENSE.txt"

# The disk. src/ is imported from a copy, since an import writes the
# commit it made into the directory, .base, which is the repository's own
# instance's to say. An instance left running by a step that failed is
# ended on the way out, and its store removed.
rm -f _build/package.store.img
cp -R src "$part/src"
rm -f "$part/src/.base"
# For the disk of another version, whose source graph lacks the programs that
# this root's Home starts (host/macos/cli/update.swift).
/usr/bin/tar -cJf "$res/bootstrap/source.tar.xz" -C "$part/src" .
trap '$garden halt -n package-check >/dev/null 2>&1 || true; rm -rf "$part"' EXIT
# The compiler in Source makes the bytes that make's did, the ones shipped.
# Twice, each on a fresh disk, so the second takes nothing from a cache.
for _ in first repeat; do
  $garden boot -n package-check incognito=1 offscreen=1 service=0 gateway=0 source=1 _build/apps/gateway.g.bin _build/apps/source.bin >/dev/null
  $garden src -n package-check import "$part/src" >/dev/null
  for pair in "sys.gateway.main apps/gateway.g" "sys.replicator.main apps/replicator.g" "sys.home.drawings.main programs/sys/home/drawings.g" "tests.counter.main tests/counter.g"; do
    set -- $pair
    built=$($garden src -n package-check build "$1") || _err "guest build failed for $1"
    cmp "$built" "_build/$2.bin" || _err "the guest's $1 is not make's"
  done
  $garden halt -n package-check >/dev/null
  rm -f "$part/src/.base"
done
# Only the destination profile can authenticate its compiled-program cache.
trap '$garden halt -n package >/dev/null 2>&1 || true; rm -rf "$part" _build/package.store.img' EXIT
$garden boot -n package offscreen=1 service=0 gateway=0 source=1 _build/apps/gateway.g.bin _build/apps/source.bin >/dev/null
$garden src -n package import "$part/src" >/dev/null
# Boot the new init with the old AP roles before asking it to stage the
# combined root. Its last known good root stays bootable during the upgrade.
stage_root() {
  staged=$($garden stage -n package "$@")
  root=$(printf '%s\n' "$staged" | sed -n 's/^garden: staged the root \([0-9a-f]*\) .*/\1/p')
  [ -n "$root" ] || _err "garden stage named no root: $staged"
}
set -- $(sed "s|=|=$res/bootstrap/|; /^replicator=/d" "$res/bootstrap/root")
stage_root "$@"
$garden activate -n package "$root" >/dev/null
stage_root "$@" replicator="$res/bootstrap/apps/replicator.g.bin"
# The standalone host identifies the starter disk by its active root.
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
# The Mac's tar records the file's holes: 1 TiB of which a few MiB are
# written is a few hundred KiB, and unpacks in a few hundredths of a second.
/usr/bin/tar -cJf "$res/disk.tar.xz" -C "$part" disk.img

# The bundle's signature seals what was added. codesign says on its
# standard error that it replaced the signature make made, and says there
# why when it fails, which is then said.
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

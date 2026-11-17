#!/bin/sh
# host/macos/package.sh: Garden.app as it runs by itself (docs/vzrun.md 9).
# _build/release/Garden.app: a copy of the bundle make built, with what a
# repository otherwise gives vzrun in its Contents/Resources: the kernel,
# the loader, and the first disk with its version (host/macos/standalone.swift
# says what each is). Signed ad hoc, so it runs on this Mac as it is;
# host/macos/notarize.sh signs it for other Macs. Run by hand, after a make.
#
# The disk is made by running it: an instance of its own, package, booted
# without a window on a new store, in which this build's binaries are staged
# as a root and the root activated, and src/ is imported into the source
# graph, each as garden does it for a person. What is left on the store is
# the disk: a root in its boot space that sv boots with no binary on the
# line, and nothing a test wrote. Two runs make two disks, since a store's
# ids are random; what they hold is named by its hashes and is the same.
set -eu
cd "$(dirname "$0")/../.."
_err() { echo "$0: $*" >&2; exit 1; }
[ $# -eq 0 ] || { echo "usage: $0" >&2; exit 1; }

garden=_build/garden
bundle=_build/Garden.app
for f in _build/Garden.app.ok _build/loader.cpio _build/linux/Image _build/sv \
  _build/apps/init.bin _build/apps/compositor.g.bin _build/apps/gateway.bin \
  _build/apps/source.bin _build/apps/gpu.bin _build/apps/home.g.bin; do
  [ -f "$f" ] || _err "$f: no such file (did you run make?)"
done
[ -f $bundle/Contents/Resources/Assets.car ] \
  || _err "$bundle has no icon: make builds it with actool, which is Xcode's"

# The disk's version: what the app compares with the version of the disk a
# person has (standalone.swift). The store's format and the boot slot's are
# read from their headers; host/macos/disk.version is the part a hand
# raises, when a disk an earlier app made no longer boots under this one
# for another reason: what sv, the kernel and vzrun say to each other.
store=$(sed -n 's/^#define OSTORE_VERSION  *\([0-9][0-9]*\).*/\1/p' lib/ostore.h)
slot=$(sed -n 's/^#define SYS_BOOT_SLOT_VERSION  *\([0-9][0-9]*\).*/\1/p' cell/sys.h)
[ -n "$store" ] || _err "lib/ostore.h names no OSTORE_VERSION"
[ -n "$slot" ] || _err "cell/sys.h names no SYS_BOOT_SLOT_VERSION"
version="$(cat host/macos/disk.version).$store.$slot"

out=_build/release
app=$out/Garden.app
res=$app/Contents/Resources
rm -rf "$out"
mkdir -p "$out"
ditto $bundle "$app"
cp _build/linux/Image "$res/Image"
cp _build/loader.cpio "$res/initramfs.cpio"
echo "$version" > "$res/disk.version"

# The disk. src/ is imported from a copy, since an import writes the
# commit it made into the directory, .base, which is the repository's own
# instance's to say. An instance left running by a step that failed is
# ended on the way out.
rm -f _build/package.store.img
cp -R src "$out/src"
rm -f "$out/src/.base"
trap '$garden halt -n package >/dev/null 2>&1 || true' EXIT
$garden boot -n package offscreen=1 gateway=0 source=1 _build/apps/gateway.bin _build/apps/source.bin >/dev/null
$garden src -n package import "$out/src" >/dev/null
staged=$($garden stage -n package sv=_build/sv init=_build/apps/init.bin \
  compositor=_build/apps/compositor.g.bin gateway=_build/apps/gateway.bin \
  source=_build/apps/source.bin gpu=_build/apps/gpu.bin home=_build/apps/home.g.bin)
root=$(printf '%s\n' "$staged" | sed -n 's/^garden: staged the root \([0-9a-f]*\) .*/\1/p')
[ -n "$root" ] || _err "garden stage named no root: $staged"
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
trap - EXIT
mv _build/package.store.img "$out/disk.img"
# The Mac's tar records the file's holes: 16 GiB of which a few MiB are
# written is a few hundred KiB, and unpacks in a few hundredths of a second.
/usr/bin/tar -cJf "$res/disk.tar.xz" -C "$out" disk.img
rm -rf "$out/disk.img" "$out/src"

# The bundle's signature seals what was added.
codesign --force --sign - --entitlements host/macos/Garden.entitlements "$app" 2>/dev/null
codesign --verify --strict --deep "$app"
echo "$app: disk version $version, root $root"

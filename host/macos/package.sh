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
  _build/apps/init.bin _build/apps/compositor.g.bin _build/apps/gateway.bin \
  _build/apps/source.bin _build/apps/gpu.bin _build/apps/home.g.bin \
  _build/app.env _build/sdk.env _build/tests/counter.g.bin; do
  [ -f "$f" ] || _err "$f: no such file (did you run make?)"
done
[ -f $bundle/Contents/Resources/Assets.car ] \
  || _err "$bundle has no icon: make builds it with actool, which is Xcode's"

# The disk's version: what the app compares with the version of the disk a
# person has (standalone.swift). The store's format and the boot slot's are
# read from their headers; host/macos/disk.version is the part a hand
# raises, when a disk an earlier app made no longer works with this one
# for another reason. The files through which what the app brings speaks
# to what the disk's root holds are cell/, lib/, sv/, the kernel's and
# the language's (docs/vzrun.md 9 says why each). host/macos/disk.interfaces
# is their hashes as of the last time a person weighed the number against
# them, and nothing is packaged while they differ: a change there is a
# reason to raise the number or one an earlier disk works with, which
# only a person can say. Before any work.
# In the C locale's order, the one the file is in, whatever the caller's.
interfaces=$(ls cell/*.h cell/*.c cell/*.S cell/cell.ld lib/*.c lib/*.h sv/*.c sv/*.h sv/*.S \
  linux/build.sh linux/garden.config lang/*.c lang/*.h src/prelude.g | LC_ALL=C sort)
shasum -a 256 $interfaces > _build/disk.interfaces
if ! cmp -s _build/disk.interfaces host/macos/disk.interfaces; then
  changed=$(diff host/macos/disk.interfaces _build/disk.interfaces | sed -n 's/^[<>] [0-9a-f]*  //p' | sort -u | tr '\n' ' ' | sed 's/ $//')
  _err "changed since host/macos/disk.version was last weighed against them: ${changed}. Raise the number when a disk an earlier app made no longer works with this one through them, then, either way, cp _build/disk.interfaces host/macos/disk.interfaces, commit, and package again (docs/vzrun.md 9)"
fi
store=$(sed -n 's/^#define OSTORE_VERSION  *\([0-9][0-9]*\).*/\1/p' lib/ostore.h)
slot=$(sed -n 's/^#define SYS_BOOT_SLOT_VERSION  *\([0-9][0-9]*\).*/\1/p' cell/sys.h)
[ -n "$store" ] || _err "lib/ostore.h names no OSTORE_VERSION"
[ -n "$slot" ] || _err "cell/sys.h names no SYS_BOOT_SLOT_VERSION"
version="$(cat host/macos/disk.version).$store.$slot"

part=$out/part
app=$out/Garden.app
res=$part/Garden.app/Contents/Resources
mkdir -p "$part"
trap 'rm -rf "$part"' EXIT
ditto $bundle "$part/Garden.app"
cp _build/linux/Image "$res/Image"
cp _build/loader.cpio "$res/initramfs.cpio"
echo "$version" > "$res/disk.version"

# The disk. src/ is imported from a copy, since an import writes the
# commit it made into the directory, .base, which is the repository's own
# instance's to say. An instance left running by a step that failed is
# ended on the way out, and its store removed.
rm -f _build/package.store.img
cp -R src "$part/src"
rm -f "$part/src/.base"
trap '$garden halt -n package >/dev/null 2>&1 || true; rm -rf "$part" _build/package.store.img' EXIT
$garden boot -n package offscreen=1 gateway=0 source=1 _build/apps/gateway.bin _build/apps/source.bin >/dev/null
$garden src -n package import "$part/src" >/dev/null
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
trap 'rm -rf "$part"' EXIT
mv _build/package.store.img "$part/disk.img"
# The Mac's tar records the file's holes: 16 GiB of which a few MiB are
# written is a few hundred KiB, and unpacks in a few hundredths of a second.
/usr/bin/tar -cJf "$res/disk.tar.xz" -C "$part" disk.img

# The SDK: what tools/build-app.sh, copied beside it, builds a program with
# by itself (docs/vzrun.md 9), each at its path in a repository: the
# record make wrote for it as app.env, the runtime's objects and its
# linker script, which the record names, and the headers a program's C
# includes, which are what the compiler says the C of every program this
# build emitted read (-MM), the tree's and the compiler's tests'.
sdk=$res/sdk
mkdir -p "$sdk"
cp tools/build-app.sh "$sdk/build-app.sh"
cp _build/sdk.env "$sdk/app.env"
. ./_build/app.env
headers=$($APP_CC -MM _build/obj/apps/*.g.c _build/obj/tests/*.g.c _build/lang-test/*.c | tr ' \\' '\n\n' | grep '\.h$' | sort -u)
for f in $APP_OBJS cell/cell.ld $headers; do
  mkdir -p "$sdk/${f%/*}"
  cp "$f" "$sdk/$f"
done
# The SDK builds what make built, byte for byte, from the tree the disk's
# graph holds, with the bundle's lang and this Mac's LLVM: the home, which
# the disk runs, and a program with a persistent root, whose C includes
# the headers of one.
for p in apps.home.main tests.counter.main; do
  top=${p%%.*}
  n=${p#*.}
  n=${n%.main}
  built=$("$sdk/build-app.sh" "$p" "$part/src" "$part/check/$top") || _err "the SDK does not build $p"
  cmp -s "$built" "_build/$top/$n.g.bin" || _err "the SDK builds $p unlike make, which built _build/$top/$n.g.bin"
done

# The bundle's signature seals what was added. codesign says on its
# standard error that it replaced the signature make made, and says there
# why when it fails, which is then said.
codesign --force --sign - --entitlements host/macos/Garden.entitlements "$part/Garden.app" 2> "$part/codesign.err" \
  || { cat "$part/codesign.err" >&2; _err "codesign could not sign $part/Garden.app"; }
codesign --verify --strict --deep "$part/Garden.app"
mv "$part/Garden.app" "$app"
rm -rf "$part"
echo "$app: disk version $version, root $root"

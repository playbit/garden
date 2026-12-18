#!/bin/sh
# linux/build.sh: builds the Garden host kernel packages. docs/m1.md section 1.1.
#
# With 'virt', build the two self-contained arm64 EFI files for the
# disk boot test. With no arguments, produce the Mac kernel packages.
#
#   /tmp/linux-<version>.tar.xz          the stable tarball from kernel.org,
#                                        verified against the published sum
#   _build/linux-build/src.sparseimage   a case-sensitive APFS volume: the
#                                        tree has paths that differ only by
#                                        case, which the default file system
#                                        cannot hold
#   _build/linux-build/src/linux-<version>/
#                                        Linux with the Garden shmem hook, built in place
#   _build/linux-build/garden-linux-<version>-macos-arm64.tar.xz
#                                        Image and the macOS initramfs writer
#   _build/linux-build/garden-linux-<version>-source.tar
#                                        upstream archive and Garden build inputs
#
# The configuration is what `make tinyconfig` gives plus linux/garden.config,
# applied with the kernel's KCONFIG_ALLCONFIG mechanism (see "configure"
# below). The two-line shmem hook exposes mapping grants to Bedrock.
# macOS only (hdiutil).
#
# Build dependencies beyond the toolchain, until we build them ourselves
# (AGENTS.md section 5): GNU make and GNU sed from Homebrew (macOS ships make
# 3.81, the kernel needs 4; the kernel's arch/arm64/tools/gen-kernel-hwcaps.sh
# uses GNU sed's \+ and BSD sed silently generates a wrong header); flex and
# bison as shipped with the Xcode Command Line Tools; curl, shasum and
# hdiutil from macOS. The kernel's own host programs include three libc
# headers macOS lacks: linux/host/ provides byteswap.h and endian.h, and an
# elf.h that is the kernel's own UAPI <linux/elf.h> plus the few names it
# lacks; HOSTCFLAGS points at both.
set -eu
cd "$(dirname "$0")/.."
REPO="$PWD"

VERSION=7.3.3
SHA256=79c66dde66cd96877fcde8f7d36aec946b1f423d2b97b5a7b1751b75c764f3d1
URL="https://cdn.kernel.org/pub/linux/kernel/v7.x/linux-$VERSION.tar.xz"

OUT="$REPO/_build/linux-build"
TARBALL="/tmp/linux-$VERSION.tar.xz"
CONFIG="$REPO/linux/garden.config"
case ${1-} in
  virt)
    OUT="$REPO/_build/linux-virt"
    TARBALL="$OUT/linux-$VERSION.tar.xz"
    CONFIG="$OUT/virt.config"
    ;;
  "") ;;
  *) echo "usage: linux/build.sh [virt]" >&2; exit 1 ;;
esac
IMAGE="$OUT/src.sparseimage"
MNT="$OUT/src"
TREE="$MNT/linux-$VERSION"
PACKAGE="$OUT/garden-linux-$VERSION-macos-arm64.tar.xz"
SOURCE_PACKAGE="$OUT/garden-linux-$VERSION-source.tar"

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
  echo "linux/build.sh: the kernel package is built on an Apple silicon Mac" >&2
  exit 1
fi

_filesize() { ls -lh "$1" | awk '{print $5}'; }

# ---- host tools ------------------------------------------------------------
LLVM=/opt/homebrew/opt/llvm/bin
LLD=/opt/homebrew/opt/lld/bin                # Homebrew ships lld separately
GNUMAKE=/opt/homebrew/opt/make/libexec/gnubin    # GNU make as `make`
GNUSED=/opt/homebrew/opt/gnu-sed/libexec/gnubin  # GNU sed as `sed`
need() { # need <path> <how to get it>
  if [ ! -x "$1" ]; then
    echo "linux/build.sh: $1 not found: $2" >&2
    exit 1
  fi
}
need "$LLVM/clang" "brew install llvm"
need "$LLD/ld.lld" "brew install lld"
need "$GNUMAKE/make" "brew install make"
need "$GNUSED/sed" "brew install gnu-sed"
need /usr/bin/flex "xcode-select --install"
need /usr/bin/bison "xcode-select --install"
need /usr/bin/curl "part of macOS"
need /usr/bin/shasum "part of macOS"
need /usr/bin/hdiutil "part of macOS"
# The kernel build sees only these: what is listed above and nothing else
# from Homebrew, so a dependency cannot creep in unnamed.
PATH="$GNUMAKE:$GNUSED:$LLVM:$LLD:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH

# ---- the case-sensitive volume ---------------------------------------------
mkdir -p "$OUT"
if [ ! -f "$IMAGE" ]; then
  echo "linux/build.sh: creating $IMAGE"
  hdiutil create -quiet -type SPARSE -fs 'Case-sensitive APFS' -size 32g \
    -volname garden-linux "$IMAGE"
fi
mkdir -p "$MNT"
# Mounted when the mount point is on a different device than its parent.
if [ "$(stat -f %d "$MNT")" = "$(stat -f %d "$OUT")" ]; then
  echo "linux/build.sh: mounting $IMAGE at $MNT"
  hdiutil attach -quiet -nobrowse -mountpoint "$MNT" "$IMAGE"
fi

# ---- tarball ---------------------------------------------------------------
if [ ! -f "$TARBALL" ]; then
  echo "linux/build.sh: downloading $URL"
  curl -fSL --progress-bar -o "$TARBALL.part" "$URL"
  sum="$(shasum -a 256 "$TARBALL.part" | cut -d' ' -f1)"
  if [ "$sum" != "$SHA256" ]; then
    rm -f "$TARBALL.part"
    echo "linux/build.sh: SHA-256 of the download is $sum, expected $SHA256" >&2
    exit 1
  fi
  mv "$TARBALL.part" "$TARBALL"
else
  printf '%s  %s\n' "$SHA256" "$TARBALL" | shasum -a 256 -c -
fi

# ---- extract ---------------------------------------------------------------
if [ ! -f "$TREE/Makefile" ]; then
  echo "linux/build.sh: extracting $TARBALL"
  rm -rf "$MNT/extract"
  mkdir "$MNT/extract"
  tar -C "$MNT/extract" -xf "$TARBALL"
  mv "$MNT/extract/linux-$VERSION" "$TREE"
  rmdir "$MNT/extract"
fi

# Reconstruct the two-line hook from the pinned declaration. Rebuilding
# a previously patched tree emits exactly the same source.
cd "$TREE"
awk '
  $0 == "#include \"task-map.inc\"" || $0 == "\t.unlocked_ioctl = garden_task_ioctl," { next }
  $0 == "static const struct file_operations shmem_file_operations = {" {
    print "#include \"task-map.inc\""
    print
    print "\t.unlocked_ioctl = garden_task_ioctl,"
    found++
    next
  }
  { print }
  END { if (found != 1) exit 1 }
' mm/shmem.c > "$OUT/shmem.c"
cmp -s "$OUT/shmem.c" mm/shmem.c || cp "$OUT/shmem.c" mm/shmem.c
for file in task-map.inc task-map.h; do
  cmp -s "$REPO/linux/$file" "mm/$file" || cp "$REPO/linux/$file" "mm/$file"
done

# ---- configure -------------------------------------------------------------
# LLVM=1: clang, ld.lld, llvm-objcopy and the rest from PATH, for the kernel
# and for its host programs alike. HOSTCFLAGS, for the host programs only:
# linux/host (see above) and the tree's include/uapi behind it, for the
# <linux/elf.h> our elf.h includes (not the tree's include/, which would
# expose kernel-internal headers to host programs); two macOS SDK guard
# macros, because
# scripts/mod/file2alias.c defines its own uuid_t, which <unistd.h> would
# otherwise also typedef (_UUID_T) and use in the gethostuuid prototype
# (__GETHOSTUUID_H); and two Linux-only names in usr/gen_init_cpio.c:
# O_LARGEFILE, which means nothing on a 64-bit host, and copy_file_range,
# a shortcut it falls back from to read and write when it fails (-1).
# All three variables reach make through the environment.
export ARCH=arm64 LLVM=1
export MACOSX_DEPLOYMENT_TARGET=27.0
export KBUILD_BUILD_USER=garden KBUILD_BUILD_HOST=garden
export HOSTCFLAGS="-I$REPO/linux/host -I$TREE/include/uapi -D_UUID_T -D__GETHOSTUUID_H -DO_LARGEFILE=0 -D'copy_file_range(in,inoff,out,outoff,len,flags)=(-1)'"
MAKE="make -j$(sysctl -n hw.ncpu)"
if [ "${1-}" = virt ]; then
  # Kbuild manages its own parallelism and flags.
  unset MAKEFLAGS
  # Use the board UART so the kernel banner and Bedrock share one console.
  # The only block device on virt is this disk, with the store second.
  cat > "$OUT/root.list" <<EOF
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
file /cell $REPO/_build/cell-launcher 0755 0 0
file /init $REPO/_build/bedrock 0755 0 0
EOF
  "$REPO/_build/linux/gen_init_cpio" "$OUT/root.list" > "$OUT/root.cpio"
  cp "$REPO/linux/garden.config" "$CONFIG"
  cat >> "$CONFIG" <<EOF

CONFIG_EFI=y
CONFIG_EFI_ZBOOT=y
CONFIG_KERNEL_GZIP=y
CONFIG_SERIAL_AMBA_PL011=y
CONFIG_SERIAL_AMBA_PL011_CONSOLE=y
CONFIG_CMDLINE="console=ttyAMA0 store=/dev/vda2"
CONFIG_INITRAMFS_SOURCE="$OUT/root.cpio"
EOF
fi
if [ ! -f .config ] || [ "$CONFIG" -nt .config ]; then
  # `make tinyconfig` is allnoconfig seeded with kernel/configs/tiny-base.config
  # and then tiny.config merged in by scripts/kconfig/merge_config.sh, which
  # needs GNU cp and mktemp that macOS lacks. KCONFIG_ALLCONFIG is the
  # documented mechanism under both (Documentation/kbuild/kconfig.rst): one
  # allnoconfig seeded with all three fragments gives the same result, and a
  # symbol none of them names stays off.
  echo "linux/build.sh: configuring: tinyconfig + linux/garden.config"
  cat kernel/configs/tiny-base.config kernel/configs/tiny.config \
    "$CONFIG" > "$OUT/allconfig"
  $MAKE KCONFIG_ALLCONFIG="$OUT/allconfig" allnoconfig
fi

# Check every requested line on each run. A previous configure can have
# written a newer .config and still missed a dependency.
grep -E '^(CONFIG_[A-Za-z0-9_]+=|# CONFIG_[A-Za-z0-9_]+ is not set)' \
  "$CONFIG" > "$OUT/garden.lines"
while read -r line; do
  if ! grep -qxF -- "$line" .config; then
    echo "linux/build.sh: linux/garden.config: '$line' did not take" >&2
    exit 1
  fi
done < "$OUT/garden.lines"

# ---- build -----------------------------------------------------------------
if [ "${1-}" = virt ]; then
  for id in a b; do
    $MAKE LOCALVERSION="-garden-$id" vmlinuz.efi
    cp arch/arm64/boot/vmlinuz.efi "$OUT/$id.efi"
  done
  exit 0
fi
$MAKE Image
cp arch/arm64/boot/Image "$OUT/Image"
cp usr/gen_init_cpio "$OUT/gen_init_cpio"
echo "linux/build.sh: $OUT/Image ($(_filesize "$OUT/Image")), $(grep -c '^CONFIG_' .config) options set, $(grep -c '=y$' .config) of them y"

COPYFILE_DISABLE=1 tar --no-xattrs -C "$OUT" -cJf "$PACKAGE" Image gen_init_cpio
COPYFILE_DISABLE=1 tar --no-xattrs -cf "$SOURCE_PACKAGE" -C "$(dirname "$TARBALL")" "$(basename "$TARBALL")" \
  -C "$REPO" linux/build.sh linux/garden.config linux/task-map.inc linux/task-map.h linux/host
echo "linux/build.sh: binary package sha256=$(shasum -a 256 "$PACKAGE" | cut -d' ' -f1)"
echo "linux/build.sh: publish the binary and source packages, then update linux/package"

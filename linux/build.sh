#!/bin/sh
# linux/build.sh: builds the Garden host kernel packages. docs/m1.md section 1.1.
#
# With pi5, build the Pi 5 trial boot files. With virt, build the two arm64
# EFI files for the disk boot test. With firecracker, build the Image a Nitro
# Sandbox boots. With no arguments, build the Mac packages.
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
  pi5)
    VERSION=b68af3acd8894101cbe9da72a6c22402bd7b5fb9
    SHA256=55b896f490d60f95cee209f5d6de2ea61d9651aa4f7e0e58bcaaa405bcf9dbde
    URL="https://codeload.github.com/raspberrypi/linux/tar.gz/$VERSION"
    OUT="$REPO/_build/linux-pi5"
    if [ -n "${PI5_DEBUG-}" ]; then
      if [ "$PI5_DEBUG" != 1 ] || [ "${2-}" != kms ]; then
        echo 'PI5_DEBUG=1 requires pi5-kms' >&2
        exit 1
      fi
      # The debug initramfs contains a private per-pair key. Keep every
      # copy separate from the ordinary image and its boot directory.
      umask 077
      test -f "$REPO/_build/kms/debug.key" || { echo 'Run python3 host/pi5/debug.py pair first' >&2; exit 1; }
    fi
    case "${PI5_STORE-}:${2-}" in
      :*|1:kms|installed:kms) ;;
      *) echo 'PI5_STORE=1 or installed requires pi5-kms' >&2; exit 1 ;;
    esac
    TARBALL="$OUT/linux-$VERSION.tar.gz"
    CONFIG="$OUT/pi5.config"
    ;;
  virt)
    OUT="$REPO/_build/linux-virt"
    TARBALL="$OUT/linux-$VERSION.tar.xz"
    CONFIG="$OUT/virt.config"
    ;;
  firecracker)
    OUT="$REPO/_build/linux-firecracker"
    TARBALL="$OUT/linux-$VERSION.tar.xz"
    CONFIG="$OUT/firecracker.config"
    ;;
  "") ;;
  *) echo "usage: linux/build.sh [virt|pi5|firecracker]" >&2; exit 1 ;;
esac
IMAGE="$OUT/src.sparseimage"
MNT="$OUT/src"
TREE="$MNT/linux-$VERSION"
if [ "${2-}" = selector ]; then
  TREE="$MNT/selector"
  CONFIG="$REPO/linux/pi5-selector.config"
fi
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

if [ "${2-}" = selector ]; then
  cd "$TREE"
  OUT="$OUT/selector"
  # kernel_restart_prepare during kexec would disarm the firmware
  # deadline before Garden has a chance to take it over.
  sed -i '/watchdog_stop_on_reboot(&bcm2835_wdt_wdd);/d' drivers/watchdog/bcm2835_wdt.c
else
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
fi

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
if [ "${1-}" = pi5 ] && [ "${PI5_DEBUG-}" = 1 ]; then
  OUT="$OUT/debug"
  mkdir -p "$OUT"
fi
if [ "${2-}" = selector ]; then
  unset MAKEFLAGS
elif [ -n "${1-}" ]; then
  # Kbuild manages its own parallelism and flags.
  unset MAKEFLAGS
fi
if [ "${1-}" = pi5 ] || [ "${1-}" = virt ]; then
  cat > "$OUT/root.list" <<EOF
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
file /cell $REPO/_build/cell-launcher 0755 0 0
file /init $REPO/_build/bedrock 0755 0 0
EOF
fi
if [ "${2-}" = selector ]; then
  # Use a single executable for the selector and the presentation witness.
  cpio="$REPO/_build/linux/gen_init_cpio"
  echo "file /witness $OUT/init 0700 0 0" > "$OUT/witness.list"
  "$cpio" "$OUT/witness.list" > "$OUT/witness.cpio"
  cat > "$OUT/root.list" <<EOF
dir /dev 0755 0 0
dir /boot 0700 0 0
dir /sd 0700 0 0
nod /dev/console 0600 0 0 c 5 1
file /init $OUT/init 0700 0 0
file /witness.cpio $OUT/witness.cpio 0400 0 0
EOF
  "$cpio" "$OUT/root.list" > "$OUT/garden.cpio"
elif [ "${1-}" = pi5 ]; then
  disk=/dev/ram0
  case ${2-} in
    display)
      bins="/tests/panel.g.bin /apps/init.bin"
      devices="panel=1 compositor=0 first=1"
      ;;
    kms)
      xcrun swift "$REPO/host/pi5/logo.swift" "$REPO/host/macos/Garden.icon/Assets/garden.svg" "$OUT/logo.xrgb" "$OUT/recovery.xrgb"
      need /opt/homebrew/bin/zstd "brew install zstd"
      bins="/apps/home.g.bin /apps/gpu.g.bin /apps/clipboard.g.bin /apps/fs.g.bin /apps/gateway.g.bin /apps/source.bin /apps/init.bin"
      devices="panel=2 home=0 gpu=1 clipboard=2 fs=3 gateway=4 source=5 first=6 buildworker=1"
      compiler=pi-gpu/cc-files
      disk=/initial.store
      if [ -n "${PI5_STORE-}" ]; then
        disk=/sd/garden.store
        if [ "$PI5_STORE" = installed ]; then
          disk=/sd/garden-dev/store
          compiler=cc-files
          bins=
          devices="panel=2 buildworker=1"
          echo "file /recovery.xrgb $OUT/recovery.xrgb 0400 0 0" >> "$OUT/root.list"
          echo "dir /review 0750 65534 65533" >> "$OUT/root.list"
          echo "file /review/type $REPO/_build/kms/type 0444 0 0" >> "$OUT/root.list"
          if [ "${PI5_DEBUG-}" != 1 ]; then
            echo "dir /metrics 0750 65534 65533" >> "$OUT/root.list"
            echo "file /operator $REPO/_build/kms/local 0700 0 0" >> "$OUT/root.list"
          fi
        fi
        echo "dir /sd 0700 0 0" >> "$OUT/root.list"
      fi
      awk -v repo="$REPO/" '$1 == "file" { $3 = repo $3 } { print }' "$REPO/_build/$compiler" >> "$OUT/root.list"
      cat >> "$OUT/root.list" <<EOF
dir /sys 0755 0 0
dir /tmp 1777 0 0
dir /gpu 0755 0 0
file /logo.xrgb $OUT/logo.xrgb 0444 0 0
file /system-assets $REPO/_build/system-assets 0444 0 0
file /build-grants $REPO/_build/build-grants 0400 0 0
file /compiler $REPO/_build/native/guest/compiler.bin 0444 0 0
file /gpu/service $REPO/_build/kms/service 0755 0 0
file /gpu/panel $REPO/_build/kms/panel 0755 0 0
file /gpu/sdr.wgsl $REPO/src/std/paint/sdr.wgsl 0444 0 0
EOF
      if [ "${PI5_DEBUG-}" = 1 ]; then
        devices="$devices pi5debug=1"
        cat >> "$OUT/root.list" <<EOF
file /debug $REPO/_build/kms/debug 0700 0 0
file /debug.key $REPO/_build/kms/debug.key 0400 65533 65533
dir /metrics 0750 65534 65533
EOF
      fi
      ;;
    "") bins=/tests/hello.bin; devices="" ;;
    *) echo "usage: linux/build.sh pi5 [display|kms]" >&2; exit 1 ;;
  esac
  echo "dir /tests 0755 0 0" >> "$OUT/root.list"
  echo "dir /apps 0755 0 0" >> "$OUT/root.list"
  for bin in $bins; do
    echo "file $bin $REPO/_build$bin 0644 0 0" >> "$OUT/root.list"
  done
  # Keep the shared cell and store requirements, omit VM-only devices.
  grep -Ev '^# CONFIG_RD_(GZIP|ZSTD) |^CONFIG_(.*VIRTIO.*|HVC_DRIVER|PCI_HOST_GENERIC|FUSE_FS|IP_PNP.*)=' \
    "$REPO/linux/garden.config" > "$CONFIG"
  cat "$REPO/linux/pi5.config" >> "$CONFIG"
  if [ -n "${PI5_STORE-}" ]; then
    cat "$REPO/linux/pi5-store.config" >> "$CONFIG"
  fi
elif [ "${1-}" = firecracker ]; then
  cat "$REPO/linux/garden.config" "$REPO/linux/firecracker.config" > "$CONFIG"
elif [ "${1-}" = virt ]; then
  # Use the board UART so the kernel banner and Bedrock share one console.
  # The only block device on virt is this disk, with the store second.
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
  echo "linux/build.sh: configuring: tinyconfig + $CONFIG"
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
    echo "linux/build.sh: $CONFIG: '$line' did not take" >&2
    exit 1
  fi
done < "$OUT/garden.lines"

# ---- build -----------------------------------------------------------------
if [ "${2-}" = selector ]; then
  $MAKE LOCALVERSION=-garden-selector Image
  cp arch/arm64/boot/Image "$OUT/garden8.img"
  exit 0
fi
if [ "${1-}" = virt ]; then
  for id in a b; do
    $MAKE LOCALVERSION="-garden-$id" vmlinuz.efi
    cp arch/arm64/boot/vmlinuz.efi "$OUT/$id.efi"
  done
  exit 0
fi
if [ "${1-}" = firecracker ]; then
  # The same inputs give the same bytes: a fixed stamp in the banner and in
  # the empty initramfs the kernel links in. usr/gen_initramfs.sh asks GNU
  # date for the latter, and the Mac's date has no -d.
  sed -i 's/^\(\t*timestamp=\)"$(date .*/\11767225600/' usr/gen_initramfs.sh
  grep -q '^\t*timestamp=1767225600$' usr/gen_initramfs.sh
  KBUILD_BUILD_TIMESTAMP='Thu Jan  1 00:00:00 UTC 2026' KBUILD_BUILD_VERSION=1 \
    $MAKE LOCALVERSION=-garden-firecracker Image
  cp arch/arm64/boot/Image "$OUT/Image"
  exit 0
fi
if [ "${1-}" = pi5 ]; then
  # The GT911 may have no power until the panel comes up. Only the
  # KMS desktop probes it again after display setup. Restore the
  # longer initial probe when reusing the tree for the panel test.
  reads=25
  if [ "${2-}" = kms ]; then reads=2; fi
  # No GT911 IRQ in the Touch Display 2 overlay. The driver's 17 ms
  # delayed work rounds up to five ticks at HZ=250, plus I2C and dispatch.
  # Request one tick so motion can arrive within a display refresh.
  driver=drivers/input/touchscreen/goodix.c
  awk -v reads="$reads" '
    /^#define GOODIX_POLL_INTERVAL_MS[[:space:]]+(17|4)([[:space:]]|$)/ {
      $0 = "#define GOODIX_POLL_INTERVAL_MS 4"
      interval++
    }
    /^static int goodix_i2c_test\(/ { probe=1 }
    /^}/ { probe=0 }
    probe && /while \(retry\+\+ < (2|25)\)/ {
      sub(/retry\+\+ < (2|25)\)/, "retry++ < " reads ")")
      found++
    }
    { print }
    END { if (found != 1 || interval != 1) exit 1 }
  ' "$driver" > "$OUT/goodix.c"
  cmp -s "$OUT/goodix.c" "$driver" || cp "$OUT/goodix.c" "$driver"
  $MAKE LOCALVERSION=-garden-pi5 Image
  mkdir -p "$OUT/boot"
  cp arch/arm64/boot/Image "$OUT/boot/garden8.img"
  "$REPO/_build/linux/gen_init_cpio" "$OUT/root.list" > "$OUT/root.cpio"
  cat > "$OUT/boot/tryboot.txt" <<EOF
arm_64bit=1
enable_uart=1
dtparam=cooling_fan=on
kernel=garden8.img
cmdline=garden.txt
initramfs garden.cpio followkernel
EOF
  level=7
  if [ "${2-}" = kms ]; then
    # Linux KMS owns the DSI panel. Skip the firmware HDMI framebuffer
    # and EDID read even with a monitor or KVM attached.
    echo "max_framebuffers=0" >> "$OUT/boot/tryboot.txt"
    # Compress the compiler and system assets too. Keep the cached GPU
    # runtime in its own compressed stream so a new Home needn't recompress it.
    # Avoid backing up the 115200 baud console during probing.
    level=5
    set -- "$OUT/root.cpio"
    if [ "$disk" = /initial.store ]; then
      echo "file /initial.store $REPO/_build/pi-gpu/initial.store 0600 0 0" > "$OUT/store.list"
      "$REPO/_build/linux/gen_init_cpio" "$OUT/store.list" > "$OUT/store.cpio"
      set -- "$@" "$OUT/store.cpio"
    fi
    /opt/homebrew/bin/zstd -q -T4 -8 -c "$@" > "$OUT/boot/garden.cpio"
    cat "$REPO/_build/kms/runtime.zst" >> "$OUT/boot/garden.cpio"
  else
    cp "$OUT/root.cpio" "$OUT/boot/garden.cpio"
  fi
  if [ -n "$devices" ]; then
    cat >> "$OUT/boot/tryboot.txt" <<EOF
display_auto_detect=0
disable_fw_kms_setup=1
dtoverlay=vc4-kms-v3d
dtoverlay=vc4-kms-dsi-ili9881-7inch,invx,swapxy
EOF
  fi
  console="earlycon=pl011,0x107d001000,115200n8 console=ttyAMA10,115200"
  if [ -n "${PI5_NETCONSOLE-}" ]; then
    level=7
    console="$console console=ttyprintk netpoll.carrier_timeout=15 netconsole=$PI5_NETCONSOLE"
  fi
  echo "$console loglevel=$level panic=10 store=$disk${devices:+ $devices}${bins:+ -- $bins}" > "$OUT/boot/garden.txt"
  echo "linux/build.sh: Pi 5 trial files in $OUT/boot"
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

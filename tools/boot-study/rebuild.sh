#!/bin/sh
# Run from Garden checkout. Keep kernels and inputs under _build/boot-study.
set -eu
q=_build/boot-study
mkdir "$q"
cp tools/boot-study/*.py tools/boot-study/probe.c "$q/"
mkdir "$q/linux"
cp -R linux/host linux/task-map.inc linux/task-map.h "$q/linux/"
sed -e 's|TARBALL="/tmp/|TARBALL="$REPO/|' \
    -e 's|MAKE="make -j$(sysctl -n hw.ncpu)"|MAKE="make -j12"|' \
    -e 's/^\$MAKE Image$/\$MAKE Image vmlinuz.efi/' \
    -e 's|:$LLD:/usr|:$LLD:/opt/homebrew/opt/zstd/bin:/usr|' \
    -e '/^cp arch/,$d' linux/build.sh > "$q/linux/build.sh"
cp linux/garden.config "$q/base.config"
cat >> "$q/base.config" <<'CONFIG'

CONFIG_EFI=y
CONFIG_EFIVAR_FS=y
CONFIG_EFI_ZBOOT=y
CONFIG_KERNEL_GZIP=y
CONFIG_CMDLINE="console=hvc0 store=/dev/vda2"
CONFIG
cd "$q"
cp base.config linux/garden.config
python3 options.py

tree=_build/linux-build/src/linux-7.3.3
printf 'CONFIG_INITRAMFS_SOURCE="%s/payload.cpio"\n' "$PWD" >>linux/garden.config
for name in A B A2 B2 tinyA tinyB tinyB2 trust
do
    if test "$name" = tinyA
    then
        sed -i '' 's/CONFIG_KERNEL_GZIP=y/CONFIG_KERNEL_ZSTD=y/' linux/garden.config
    fi
    cp "$name.cpio" payload.cpio
    sh linux/build.sh >"$name.build" 2>&1 || { tail -c500 "$name.build";exit 1; }
    cp "$tree/arch/arm64/boot/vmlinuz.efi" "$name.efi"
    wc -c "$name.efi" "$tree/arch/arm64/boot/Image" "$name.cpio"
done
if ! diskutil eject "$PWD/_build/linux-build/src"; then
    echo "Build complete. Eject the busy scratch image at $PWD/_build/linux-build/src before cleanup." >&2
fi

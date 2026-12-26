#!/bin/sh
# On the Mac after building pi5-kms. Run once with the Pi in Raspberry Pi OS.
set -eu
case "${1-}" in
  "") seed=_build/pi-gpu/initial.store; target=/garden.store ;;
  recovery)
    profile=$(mktemp -d)
    trap 'rm -rf "$profile"' EXIT
    seed=$profile/disk.img
    target=/garden-recovery.store
    mkfile -n 256m "$seed"
    GARDEN_BUILD_PORT=0 _build/vzrun _build/linux/Image _build/initramfs.cpio \
      "console=hvc0 share=garden driver_async_probe=virtio-pci -- /garden/_build/tests/hello.bin" \
      2048 4 "share=$PWD" "disk=$seed" > "$profile/boot.log" 2>&1
    grep -q 'cell 0: exit 0:' "$profile/boot.log" ;;
  installed)
    # Never publish a profile key in the Mac's writable guest share.
    profile=$(mktemp -d)
    trap 'rm -rf "$profile"' EXIT
    python3 host/pi5/seed.py "$profile"
    target=/garden-dev
    seed=$profile/disk.img
    key=$profile/build-cache.key
    test "$(stat -f %Lp "$seed")" = 600
    test "$(stat -f %z "$key")" = 32
    test "$(stat -f %Lp "$key")" = 600 ;;
  *) echo "usage: sh host/pi5/provision.sh [installed|recovery]" >&2; exit 1 ;;
esac
test "$(stat -f %z "$seed")" = 268435456
digest=$(shasum -a 256 "$seed")
digest=${digest%% *}

# Publish the whole profile together on the same filesystem. Keep the
# private key off the boot partition and out of the command line.
install=$(cat <<'REMOTE'
set -eu
umask 077
if [ "$(findmnt -no SOURCE,FSTYPE /)" != "/dev/mmcblk0p2 ext4" ]; then
  echo "Expected the Pi OS root on /dev/mmcblk0p2 (ext4)" >&2
  exit 1
fi
if [ -e "$2" ] || [ -L "$2" ]; then
  echo "Refusing to replace $2" >&2
  exit 1
fi
if [ "$(df -B1 --output=avail / | tail -1)" -lt 2147483648 ]; then
  echo "Need 2 GiB free to install the 1 GiB Garden store" >&2
  exit 1
fi
tmp=$(mktemp -d /.garden.XXXXXXXX)
trap "rm -f $tmp/store $tmp/build-cache.key; rmdir $tmp" EXIT
if [ "$2" = /garden-dev ]; then
  dd iflag=fullblock bs=32 count=1 status=none of="$tmp/build-cache.key"
  test "$(stat -c %s "$tmp/build-cache.key")" = 32
fi
gzip -dc > "$tmp/store"
test "$(stat -c %s "$tmp/store")" = 268435456
echo "$1  $tmp/store" | sha256sum -c -
fallocate -l 1G "$tmp/store"
sync -f "$tmp/store"
if [ "$2" = /garden-dev ]; then
  mv -T -n "$tmp" "$2"
  test ! -d "$tmp"
  trap - EXIT
  store=$2/store
else
  ln -T "$tmp/store" "$2"
  unlink "$tmp/store"
  rmdir "$tmp"
  trap - EXIT
  store=$2
fi
sync -f /
stat -c "%n %s bytes, %b sectors, mode %a" "$store"
REMOTE
)
{
  if [ "$target" = /garden-dev ]; then cat "$key"; fi
  gzip -1c "$seed"
} | ssh -o BatchMode=yes "${PI5_HOST:-rpi5.local}" \
  "sudo -n sh -c '$install' sh $digest $target"

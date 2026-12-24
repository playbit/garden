#!/bin/sh
# On the Mac after building pi5-kms. Run once with the Pi in Raspberry Pi OS.
set -eu
seed=_build/pi-gpu/initial.store
test "$(stat -f %z "$seed")" = 268435456
digest=$(shasum -a 256 "$seed")
digest=${digest%% *}

# Arg 1 is the expected digest. Publish with link(2) so even a concurrent
# install cannot replace an existing store. The temporary is on the same FS.
install=$(cat <<'REMOTE'
set -eu
umask 077
if [ "$(findmnt -no SOURCE,FSTYPE /)" != "/dev/mmcblk0p2 ext4" ]; then
  echo "Expected the Pi OS root on /dev/mmcblk0p2 (ext4)" >&2
  exit 1
fi
if [ -e /garden.store ] || [ -L /garden.store ]; then
  echo "Refusing to replace /garden.store" >&2
  exit 1
fi
if [ "$(df -B1 --output=avail / | tail -1)" -lt 2147483648 ]; then
  echo "Need 2 GiB free to install the 1 GiB Garden store" >&2
  exit 1
fi
tmp=$(mktemp /.garden.store.XXXXXXXX)
trap "unlink $tmp" EXIT
gzip -dc > "$tmp"
test "$(stat -c %s "$tmp")" = 268435456
echo "$1  $tmp" | sha256sum -c -
fallocate -l 1G "$tmp"
sync -f "$tmp"
ln -T "$tmp" /garden.store
unlink "$tmp"
trap - EXIT
sync -f /
stat -c "%n %s bytes, %b sectors, mode %a" /garden.store
REMOTE
)
gzip -1c "$seed" | ssh -o BatchMode=yes "${PI5_HOST:-rpi5.local}" \
  "sudo -n sh -c '$install' sh $digest"

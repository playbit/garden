#!/bin/sh
# Run the unmodified G first cell with and without the UDP grant. The
# second line names ports directly because run.sh adds C init for roles.
set -eu
dir=$(mktemp -d _build/funded.XXXXXX)
trap 'rm -f "$dir/console" "$dir/agent" "$dir/peer" "$dir/vault"; rmdir "$dir"' EXIT
counter=_build/tests/funded_counter.g.bin
parent=_build/tests/funded_parent.g.bin
starter=_build/tests/funded.g.bin
empty=_build/tests/entry_empty.g.bin
note=_build/tests/entry_note.g.bin
bytes=_build/tests/entry_bytes.g.bin
check() {
    expected=$1
    shift
    "$@" > "$dir/console" 2>&1 || { cat "$dir/console"; exit 1; }
    cat "$dir/console"
    grep -q "^$expected" "$dir/console"
    grep -Eq 'cell [0-9]+: exit 0:' "$dir/console"
}

check 'Instance alone' ./run.sh incognito=1 first=5 "$parent" "$counter" "$empty" "$note" "$bytes" "$starter"
grep -q '^funded starts passed' "$dir/console"

line="console=hvc0 share=garden driver_async_probe=virtio-pci first=5 $(python3 tools/selection.py 0 "$parent")"
line="$line quic=0 gateway=0 peer=1 vault=1 gpu=0 fs=0 -- /garden/$parent /garden/$counter /garden/$empty /garden/$note /garden/$bytes"
devices() {
    check "$1" _build/vzrun _build/linux/Image _build/initramfs.cpio \
        "$line /garden/$2" 2048 4 "share=$PWD" disk=_build/store.img incognito=1 display=1 background=1 gpu=1 \
        "agent=$PWD/$dir/agent" "peer=$PWD/$dir/peer" "vault=$PWD/$dir/vault"
}
devices 'Instance with UDP and ports' "$starter"
grep -q '^funded starts passed' "$dir/console"
devices 'bootports: five duplex clones without delegation' _build/tests/bootports.bin

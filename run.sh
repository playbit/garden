#!/bin/sh
set -eu
cd "$(dirname "$0")"
_err() { echo "$0: $@ (did you run make?)" >&2; exit 1; }

if [ $# -eq 0 ]; then
  echo "usage: $0 [display=<W>x<H>|display=1] [fullscreen=1|background=1] [agent=1] [peer=<cell>|replicator=<cell>] [gpu=<cell> [wgpu=null]] [incognito=1] [pause=<seconds>] [mem=<MiB>] [name=value]... <binary>..." >&2
  exit 1
fi

# name=value words are sv's options (fork=<cell>, docs/m2.md 5) and go
# before the --, except display=, which is vzrun's: a window of that size
# in points, which shows what a cell draws on its WebGPU surface and so
# needs gpu=<cell> (docs/vzrun.md 2), and agent=1, also vzrun's: the
# agent port on the socket _build/garden.sock (docs/m6.md 2); peer=<cell> is
# both: sv's, naming the cell that holds the peer Channel, and vzrun's peer
# port on the socket _build/garden.peer.sock (docs/kvts.md 5), as is
# replicator=<cell>, the cell that syncs every store through that port
# (docs/kvr.md 3); gpu=<cell> likewise: sv's, naming the cell that holds
# the GPU ring, and vzrun's gpu=1, the GPU port and the device through
# which it maps the ring (docs/m7.md 3), and wgpu=null, vzrun's alone:
# every stream of the ring on Dawn's Null backend, whatever it asks for
# (docs/m7.md 6); and incognito=1, vzrun's too: the store on a clone of
# _build/store.img that the run throws away (docs/m6.md 7); and
# pause=<seconds>, vzrun's: the VM paused that long three seconds in, which
# stops the guest's clocks as the Mac's sleep does (docs/time.md 7); and
# fullscreen=1, vzrun's: the window fullscreen before the VM starts, and
# background=1, vzrun's: the window shown behind the application that has
# the keyboard (docs/vzrun.md 2); and mem=<MiB>, the VM's memory, 2048
# without it: what a cell may hold of RAM is the machine's to say and an
# eighth of it a slot's share, so a test that grows a cell past a GiB
# asks for a larger machine (tests/grown.c). Everything else
# is a binary to run as a cell. A line with a role word (compositor=,
# gateway=, peer=, replicator=, gpu=, source=, home=) gets init last, _build/apps/init.bin, and
# first=<its index>: init holds every root capability and wires the roles
# (docs/source.md 8), and every index typed is the cell's.
options=""
binaries=""
count=0
roles=""
display=""
vzrun_opts=""
mem=2048
for arg; do
  case "$arg" in
  display=*) display="$arg" ;;
  agent=1) vzrun_opts="$vzrun_opts agent=$PWD/_build/garden.sock" ;;
  compositor=* | gateway=* | source=* | home=*)
    roles=1
    options="$options $arg" ;;
  peer=* | replicator=*)
    roles=1
    vzrun_opts="$vzrun_opts peer=$PWD/_build/garden.peer.sock"
    options="$options $arg" ;;
  gpu=*)
    roles=1
    vzrun_opts="$vzrun_opts gpu=1"
    options="$options $arg" ;;
  wgpu=null) vzrun_opts="$vzrun_opts wgpu=null" ;;
  incognito=1) vzrun_opts="$vzrun_opts incognito=1" ;;
  mem=*)
    mem="${arg#mem=}"
    case "$mem" in '' | *[!0-9]*) _err "$arg: the VM's memory is a number of MiB" ;; esac ;;
  pause=* | fullscreen=* | background=*) vzrun_opts="$vzrun_opts $arg" ;;
  frames=*) # sv writes the first frames here (docs/m4.md 2)
    mkdir -p _build/frames && rm -f _build/frames/*.png
    options="$options $arg" ;;
  *=*) options="$options $arg" ;;
  *)
    [ -f "$arg" ] || _err "$arg: no such file"
    binaries="$binaries /garden/$arg"
    count=$((count + 1))
    ;;
  esac
done
[ -n "$binaries" ] || _err "no binary to run"
if [ -n "$roles" ]; then
  [ -f _build/apps/init.bin ] || _err "_build/apps/init.bin: no such file"
  binaries="$binaries /garden/_build/apps/init.bin"
  options="$options first=$count"
fi
# thp_anon=2M:always: anonymous huge pages for sv's pools, so that KVM maps
# a block as one stage-2 entry (linux/garden.config, the last section).
# driver_async_probe=virtio-pci: the kernel probes the virtio devices side
# by side, where one after another they are most of the boot
# (docs/measurements/virtio-probe.md); init
# then has no console from the kernel, and sv opens its own (sv/main.c,
# console_open).
# srcutree.convert_to_big=1: the kernel calls back the thread that waits
# for an SRCU grace period from the CPU it asked on, not from CPU 0. KVM
# waits for one in every KVM_SET_USER_MEMORY_REGION, which a cell's start
# and every mapping make under sv's lock, and a callback on CPU 0 waits
# for whatever thread runs there to sleep, 0.5 to 1.6 ms. One half of
# what takes most of the wait away, the other half sv's (sv/vm_kvm.c,
# memslot_set): the word without it costs more than it saves where one
# cell maps much (docs/measurements/memslot-wait.md).
cmdline="console=hvc0 share=garden thp_anon=2M:always driver_async_probe=virtio-pci srcutree.convert_to_big=1$options --$binaries"

args="_build/vzrun _build/linux/Image _build/initramfs.cpio"
for f in $args _build/store.img; do
    [ -f "$f" ] || _err "$f: no such file"
done

# 2 GiB: sv's block pool is 1 GiB (docs/m2.md 5). The repository is the share
# and _build/store.img the store.
exec $args "$cmdline" "$mem" 4 "share=$PWD" disk=_build/store.img $display $vzrun_opts

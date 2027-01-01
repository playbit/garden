#!/bin/sh
set -eu
cd "$(dirname "$0")"
_err() { echo "$0: $@ (run gmake, or for a test tools/build-app.sh)" >&2; exit 1; }

if [ "${1-}" = --help ]; then
  echo "usage: $0    # open Garden Home with the agent service, and the G model when the store holds it"
  echo "       $0 dev [background=1]    # Home with a persistent development profile (docs/running.md)"
  echo "       $0 dev home2 [background=1|offscreen=1]    # Drawings workspace with its own profile"
  echo "       $0 dev installed [checkout] [background=1|offscreen=1]    # separate installed profile, or its checkout recovery boot"
  echo "       $0 [display=<W>x<H>|display=1] [fullscreen=1|background=1] [agent=1] [peer=<cell>] [replicator=<cell> [storeowner=<cell>]] [gpu=<cell> [wgpu=null]] [quic=<cell> (quic_client=<cell>|gardenap=<cell>) [vault=<cell>] [mac=<address>]] [home=<cell>] [llm=<cell>] [select<cell>=<selection>]... [incognito=1] [pause=<seconds>] [timeout=<seconds>] [mem=<MiB>] [sealed=1] [name=value]... <binary>..."
  echo "       timeout= limits the run in positive whole seconds. Only headless runs without agent=1 default to 120 seconds."
  echo "       sealed=1 boots an image that holds the named binaries and what they start, with no share."
  exit 0
elif [ $# -eq 0 ] || [ "$1" = dev ]; then
  [ -x _build/garden ] || _err "_build/garden: no executable"
  home=_build/apps/home.g.bin
  instance=
  if [ "$#" -gt 0 ]; then
    shift
    . ./host/macos/dev.sh
  fi
  # fs= holds the store's blobs, among them the G model's; llm= answers
  # Home's threads with it, and on a store without it init starts no llm
  # cell and the agent service answers (docs/llm_plan.md).
  set -- "$@" home=0 gateway=1 source=2 gpu=3 clipboard=4 fs=5 llm=6 \
    "$home" _build/apps/gateway.g.bin _build/apps/source.bin _build/apps/gpu.g.bin _build/apps/clipboard.g.bin \
    _build/apps/fs.g.bin _build/apps/llm.g.bin
  if [ "$instance" = home2 ]; then
    # Share through the same account, vault and transport as the installed desktop.
    secret=${GARDEN_VAULT_SECRET:-"$profile/device.secret"}
    if [ -z "${GARDEN_VAULT_SECRET-}" ] && [ ! -e "$secret" ]; then
      node -e 'const bytes = require("node:crypto").randomBytes(32)
        require("node:fs").writeFileSync(process.argv[1], bytes, {flag: "wx", mode: 0o600})' "$secret"
    fi
    _build/garden boot "$@" quic=7 gardenap=8 vault=9 \
      _build/apps/quicprovider.g.bin _build/apps/gardenap.g.bin _build/apps/vault.g.bin
    exec node host/macos/profile.mjs "_build/$instance.vault" "$secret"
  fi
  exec _build/garden boot "$@"
fi

# name=value words are Bedrock's options (fork=<cell>, docs/m2.md 5) and go
# before the --, except display=, which is vzrun's: a window of that size
# in points, which shows what a cell draws on its WebGPU surface and so
# needs gpu=<cell> (docs/vzrun.md 2), and agent=1, also vzrun's: the
# agent port on the socket _build/garden.sock (docs/m6.md 2); peer=<cell> is
# Bedrock's cell holding the peer Channel. A raw peer uses _build/garden.peer.sock
# (docs/kvts.md 5), as does replicator=<cell>, which syncs stores through that port on raw-link boots
# (docs/kvr.md 3). With AP, the replicator is an ordinary selected-store cell
# and storeowner=<cell> can select its fixture tree (docs/kvr.md 9).
# vault=<cell> holds the vault port on _build/garden.vault (docs/vault.md);
# gpu=<cell> likewise: Bedrock's, naming the cell that holds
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
# without it: what a cell may hold of RAM is the machine's to say and a
# half of it a slot's share, so a test that grows a cell past a GiB
# asks for a larger machine (tests/grown.c). A line without init gets
# cellshare=2, unless it names its own: Bedrock boots those cells itself and holds
# no fraction, so the line gives each the half init gives a start that
# names none (apps/init.c, START_SHARE_PART). Everything else
# is a binary to run as a cell. A line with a role word (compositor=,
# gateway=, peer=, replicator=, gpu=, source=, home=, quic=, quic_client=, gardenap=, vault=, storeowner=, llm=) gets init last, _build/apps/init.bin, and
# first=<its index>: init holds every root capability and wires the roles
# (docs/source.md 8), and every index typed is the cell's.
options=""
binaries=""
count=0
roles=""
raw=""
display=""
timeout=""
vzrun_opts=""
share=1
peer_ports=""
network_mac=""
mem=2048
for arg; do
  case "$arg" in
  display=*) display="$arg" ;;
  timeout=*)
    [ -z "$timeout" ] || _err "duplicate timeout="
    timeout="$arg" ;;
  prog=*) _err "use a checked root or tools/selection.py for a fixture" ;;
  first=* | fork=* | snapshot=* | discard=*) raw=1; options="$options $arg" ;;
  agent=1) vzrun_opts="$vzrun_opts agent=$PWD/_build/garden.sock" ;;
  compositor=* | gateway=* | source=* | home=* | clipboard=* | fs=* | fsclient=* | storeowner=* | quic_client=* | gardenap=* | llm=*)
    roles=1
    options="$options $arg" ;;
  peer=* | replicator=* | fsconsent=*)
    roles=1
    peer_ports="peer=$PWD/_build/garden.peer.sock"
    options="$options $arg" ;;
  vault=*)
    roles=1
    vzrun_opts="$vzrun_opts vault=$PWD/_build/garden.vault"
    options="$options $arg" ;;
  mac=*)
    [ -z "$network_mac" ] || _err "duplicate mac="
    network_mac="$arg" ;;
  quic=*)
    roles=1
    vzrun_opts="$vzrun_opts network=1"
    options="$options $arg" ;;
  gpu=*)
    roles=1
    vzrun_opts="$vzrun_opts gpu=1"
    options="$options $arg" ;;
  wgpu=null) vzrun_opts="$vzrun_opts wgpu=null" ;;
  sealed=1) share= ;;
  incognito=1) vzrun_opts="$vzrun_opts incognito=1" ;;
  mem=*)
    mem="${arg#mem=}"
    case "$mem" in '' | *[!0-9]*) _err "$arg: the VM's memory is a number of MiB" ;; esac ;;
  pause=* | fullscreen=* | background=*) vzrun_opts="$vzrun_opts $arg" ;;
  frames=*) # Bedrock writes the first frames here (docs/m4.md 2)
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
vzrun_opts="$vzrun_opts $peer_ports"
[ -n "$binaries" ] || _err "no binary to run"
# A bare G root brings its own checked dependencies. An explicit
# selection can bind a non-main entry or a native test worker.
if [ -z "$roles" ]; then
  index=0
  for arg; do
    case "$arg" in *=*) continue ;; esac
    case " $options " in
      *" select$index="*) ;;
      *)
        deps=${arg%.bin}.deps
        if [ -f "$deps" ] && grep -Eq '^(prog|binary) ' "$deps"; then
          selection=$(python3 tools/selection.py "$index" "$arg")
          # Bedrock prepares a selection before init runs, so it refuses a
          # program there that needs resources. Init then starts the root as
          # on a line with roles, where prog<N>= words name what it can start.
          for child in $(echo "$selection" | tr , '\n' | sed -n 's,^p.*:/garden/,,p'); do
            [ -z "$raw" ] || break
            needs=$(_build/garden --binary-needs-resources "$child")
            if [ "$needs" = 1 ]; then
              echo "$0: $arg: init starts it without the programs it can start, since $child needs resources. Name those it must find with prog0=, prog1=, ..." >&2
              roles=1
              selection=
              break
            fi
          done
          options="$options $selection"
        fi ;;
    esac
    index=$((index + 1))
  done
fi
# Init supplies public resources to both initial cells and their program
# catalog. An explicit boot owner or persistence diagnostic chooses its own path.
if [ -z "$roles$raw" ]; then
  for arg; do
    case "$arg" in
      prog[0-9]*=/garden/*) path=${arg#*/garden/} ;;
      *=*) continue ;;
      *) path=$arg ;;
    esac
    needs=$(_build/garden --binary-needs-resources "$path")
    if [ "$needs" = 1 ]; then roles=1; break; fi
  done
fi
if [ -n "$roles" ]; then
  [ -f _build/apps/init.bin ] || _err "_build/apps/init.bin: no such file"
  binaries="$binaries /garden/_build/apps/init.bin"
  options="$options first=$count"
fi
case " $options " in
  *" first="* | *" cellshare="*) ;;
  *) options="$options cellshare=2" ;;
esac
# driver_async_probe=virtio-pci: the kernel probes the virtio devices side
# by side, where one after another they are most of the boot
# (docs/measurements/virtio-probe.md); init
# then has no console from the kernel, and Bedrock opens its own (bedrock/main.c,
# console_open).
cmdline="console=hvc0${share:+ share=garden} driver_async_probe=virtio-pci$options --$binaries"

for f in _build/vzrun _build/linux/Image _build/initramfs.cpio _build/store.img; do
    [ -f "$f" ] || _err "$f: no such file"
done

# 2 GiB: Bedrock's block pool is 1 GiB (docs/m2.md 5). The repository is the share
# and _build/store.img the store.
set -- "$mem" 4 ${share:+"share=$PWD"} disk=_build/store.img $display $vzrun_opts ${network_mac:+"$network_mac"} ${timeout:+"$timeout"}
[ -z "$share" ] || exec _build/vzrun _build/linux/Image _build/initramfs.cpio "$cmdline" "$@"

# Every file the line names, a selection's children among them, in a second
# archive after the image's own. Linux unpacks both. The VM ends with this
# script, which stays to remove the archive.
case "$options" in *" input="* | *" frames="*) _err "sealed=1: input= and frames= use the share" ;; esac
sealed=$(mktemp -d _build/sealed.XXXXXX)
trap 'rm -rf "$sealed"' EXIT
printf '%s\n' "$cmdline" | grep -oE '/garden/[^ ,:]+' | sort -u | awk '{
  n = split($0, part, "/"); dir = "/garden"
  for (i = 3; i < n; i++) { dir = dir "/" part[i]; if (!seen[dir]++) print "dir " dir " 0755 0 0" }
  print "file " $0 " " substr($0, 9) " 0644 0 0" }' > "$sealed/list"
_build/linux/gen_init_cpio "$sealed/list" > "$sealed/programs.cpio"
cat _build/initramfs.cpio "$sealed/programs.cpio" > "$sealed/image.cpio"
GARDEN_BOOT_PARENT=$$ _build/vzrun _build/linux/Image "$sealed/image.cpio" "$cmdline" "$@"

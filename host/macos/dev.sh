# Sourced by run.sh. Only the instance link belongs to this checkout.
instance=dev
mode=checkout
if [ "${1-}" = home2 ]; then
    shift
    instance=home2
    home=_build/programs/sys/home/drawings.g.bin
elif [ "${1-}" = installed ]; then
  shift
  instance=dev-installed
  mode=installed
  if [ "${1-}" = checkout ]; then
    shift
    mode=recovery
  fi
fi
case "$instance:$#:$*" in
  home2:0:|home2:1:background=1|home2:1:offscreen=1|dev:0:|dev:1:background=1|dev-installed:0:|dev-installed:1:background=1|dev-installed:1:offscreen=1) ;;
  *) _err "see $0 --help for dev options" ;;
esac
umask 077
profile=${GARDEN_PROFILE:-"$HOME/.garden-$instance"}
mkdir -p "$profile"
profile=$(CDPATH= cd "$profile" && pwd -P)
case "$profile/" in
  "$(pwd -P)/"*) echo "Garden's development profile must be outside the checkout" >&2; exit 1 ;;
esac
export GARDEN_PROFILE="$profile"
disk=$profile/disk.img
link=_build/$instance.store.img
if [ -e "$profile/disk.version" ] || [ -L "$disk" ] || { [ -e "$disk" ] && [ ! -f "$disk" ]; }; then
  echo "Expected a development profile with an ordinary disk file in $profile" >&2
  exit 1
fi
key=$profile/build-cache.key
if [ "$instance" = dev-installed ]; then
  if [ "$disk" -ef _build/dev.store.img ]; then
    echo "Use a separate installed profile. This disk belongs to dev." >&2
    exit 1
  fi
  if [ ! -f "$disk" ] && { [ -e "$link" ] || [ -L "$link" ]; }; then
    echo "No disk in $profile. Check $link before starting a new installation." >&2
    exit 1
  fi
  if [ "$mode" = recovery ] && [ ! -f "$disk" ]; then
    echo "No installed disk in $profile. Run $0 dev installed first." >&2
    exit 1
  fi
  if [ -L "$key" ] || { [ -e "$key" ] && [ ! -f "$key" ]; }; then
    echo "Expected an ordinary file at $key" >&2
    exit 1
  fi
  if [ -e "$disk" ] && [ ! -f "$key" ]; then
    echo "Restore the original private build-cache.key in $profile before booting." >&2
    exit 1
  fi
  set -- mem=4096 "$@"
fi

garden() {
  op=$1
  shift
  _build/garden "$op" -n "$instance" "$@"
}

# Both the activation receipt and a gateway pong can precede Home's
# first frame. Init answers ROOTS on the installed desktop only for a
# managed, confirmed boot of current with the running build in good.
wait_confirmed() {
  tries=0
  while [ "$tries" -lt 60 ]; do
    if slots=$(garden roots 2>/dev/null) && echo "$slots" | grep "^current: root $1, attempts 0 (running)$"; then
      return 0
    fi
    tries=$((tries + 1))
    sleep 0.5
  done
  echo "No confirmed desktop. Check window visibility, the runner's manifest, the profile key and _build/$instance.console." >&2
  return 1
}

# Publish only a complete store. An interruption leaves disk.img absent
# and the next launch can start over. Import writes .base to its copy.
if [ ! -e "$disk" ]; then
  (
    work=$(mktemp -d "$profile/install.XXXXXX")
    instance=${work##*/}
    if [ "$mode" = installed ]; then
      # Only the profile's own disk.img gets a persistent installation key.
      export GARDEN_PROFILE="$work"
      if [ -f "$key" ]; then ln "$key" "$work/build-cache.key"; fi
    fi
    mkfile -n 1024g "$work/disk.img"
    ln -s "$work/disk.img" "_build/$instance.store.img"
    running=
    cleanup() {
      if [ "$running" ] && ! garden halt -l 1; then
        echo "Could not confirm $instance stopped. Keeping $work and its instance link." >&2
        return 1
      fi
      rm -f "_build/$instance.store.img"
      rm -rf "$work"
    }
    trap cleanup EXIT
    cp -R src "$work/src"
    rm -f "$work/src/.base"
    # Boot status 1 can leave an instance running after open (docs/m6.md).
    running=1
    garden boot -l 1 offscreen=1 service=0 network=0 gateway=0 source=1 \
      _build/apps/gateway.g.bin _build/apps/source.bin || {
        result=$?
        if [ "$result" = 2 ]; then running=; fi
        exit "$result"
      }
    garden src import "$work/src"
    garden src merge upstream main
    garden src abort mirror
    if [ "$mode" = installed ]; then
      root=$(garden src hash main sys.garden.main)
      root=${root%% *}
      garden stage "$root"
      garden activate "$root"
      wait_confirmed "$root"
    fi
    garden halt -l 1
    running=
    if [ "$mode" = installed ] && [ ! "$key" -ef "$work/build-cache.key" ]; then
      ln "$work/build-cache.key" "$key"
    fi
    ln "$work/disk.img" "$disk"
  )
fi
if [ -e "$link" ] || [ -L "$link" ]; then
  if [ "$(readlink "$link")" != "$disk" ]; then
    echo "$link already belongs to another instance" >&2
    exit 1
  fi
else
  ln -s "$disk" "$link"
fi

echo "Garden development disk: $disk"
if [ "$mode" = installed ]; then
  garden boot "$@"
  if ! wait_confirmed '[0-9a-f]*'; then
    echo "Halt with _build/garden halt -n $instance before running $0 dev installed checkout." >&2
    exit 1
  fi
  exit 0
fi
set -- -n "$instance" "$@"

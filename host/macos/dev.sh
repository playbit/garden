# Sourced by run.sh. Use the profile disk and named-instance link from
# the local G4 recipe. Only the link belongs to this checkout.
umask 077
profile=${GARDEN_PROFILE:-"$HOME/.garden-dev"}
mkdir -p "$profile"
profile=$(CDPATH= cd "$profile" && pwd -P)
case "$profile/" in
  "$(pwd -P)/"*) echo "Garden's development profile must be outside the checkout" >&2; exit 1 ;;
esac
export GARDEN_PROFILE="$profile"
disk=$profile/disk.img
link=_build/dev.store.img
if [ -e "$profile/disk.version" ] || [ -L "$disk" ] || { [ -e "$disk" ] && [ ! -f "$disk" ]; }; then
  echo "Expected a development profile with an ordinary disk file in $profile" >&2
  exit 1
fi
# Publish only a complete store. An interruption leaves disk.img absent
# and the next launch can start over. Import writes .base to its copy.
if [ ! -e "$disk" ]; then
  (
    work=$(mktemp -d "$profile/install.XXXXXX")
    name=${work##*/}
    mkfile -n 1024g "$work/disk.img"
    ln -s "$work/disk.img" "_build/$name.store.img"
    running=
    cleanup() {
      if [ "$running" ] && ! _build/garden halt -l 1 -n "$name"; then
        echo "Could not confirm $name stopped. Keeping $work and its instance link." >&2
        return 1
      fi
      rm -f "_build/$name.store.img"
      rm -rf "$work"
    }
    trap cleanup EXIT
    cp -R src "$work/src"
    rm -f "$work/src/.base"
    # Boot status 1 can leave an instance running after open (docs/m6.md).
    running=1
    _build/garden boot -l 1 -n "$name" offscreen=1 service=0 network=0 gateway=0 source=1 \
      _build/apps/gateway.g.bin _build/apps/source.bin || {
        result=$?
        if [ "$result" = 2 ]; then running=; fi
        exit "$result"
      }
    _build/garden src -n "$name" import "$work/src"
    _build/garden src -n "$name" merge upstream main
    _build/garden src -n "$name" abort mirror
    _build/garden halt -l 1 -n "$name"
    running=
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

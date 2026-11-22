#!/bin/sh
# tools/build-app.sh <app>: one app's binary from its source, and nothing
# else (AGENTS.md section 4). An app is a C source relative to the
# repository, apps/<name>.c for a cell the system runs or tests/<name>.c
# for a test, or a program of the app language's source tree named as lang
# names it, <namespace>.main (docs/lang.md 2); its
# binary keeps the namespace in its name under _build/programs. Bundled
# system cells and tests keep their boot paths under _build/apps and _build/tests:
#
#   tools/build-app.sh tests/hello.c      writes _build/tests/hello.bin
#   tools/build-app.sh tests.hello.main   writes _build/tests/hello.g.bin
#
# It runs what the whole build runs for that binary: for a program the app
# language's compiler, then the C compiler, the link with the cell runtime
# and llvm-objcopy; and prints the binary's path. With what, it reads from
# _build/app.env, which make writes (Makefile, "the record"): no flag is
# written here. It builds nothing else, not the compiler, not the runtime,
# not sv, and refuses when one of them is missing, or when the Makefile, a
# source under cell/, lib/ or lang/, the prelude or the language's
# document, whose examples are the compiler's tests, changed since the
# whole build that made them began: make is what builds Garden itself.
#
# A Garden.app that runs by itself has no repository (docs/vzrun.md 9).
# There this script is its SDK's, Contents/Resources/sdk/build-app.sh,
# beside the record make wrote for the SDK, app.env, and what a build
# reads, each at its path in a repository: the runtime's objects, its
# linker script and the headers a program's C includes. It is given the
# source tree and the directory the binary goes to, and builds a program,
# with the bundle's lang:
#
#   <sdk>/build-app.sh tests.hello.main <tree> <dir>   writes <dir>/hello.g.bin
#
# The C compiler, the linker and the two tools after it are the person's,
# which Garden does not bring: looked for in the record's APP_PATH,
# Homebrew's places, then on PATH. With the LLVM the app was built with the
# binary is a repository's; with another it is that compiler's. None of
# the repository's checks of what changed: what the SDK holds changes with
# the bundle alone, whose signature seals it.
#
# Safe to run several at once, for one app too: the steps write to a
# directory of the run's own and the binary is renamed into place.
set -eu

die() {
  echo "$0: $*" >&2
  exit 1
}

# Print <program> <binary under _build> for each namespace main. Both make
# and the SDK use this list so an installed path keeps naming the same store.
program_paths() {
  mains=$("$1" mains "$2") || return $?
  printf '%s\n' "$mains" | awk '
    BEGIN {
      boot["sys.home"] = "home"
      boot["sys.compositor"] = "compositor"
      boot["sys.ap"] = "gardenap"
      boot["sys.quic"] = "quicprovider"
    }
    NF {
      ns = $0
      sub(/\.main$/, "", ns)
      names[++count] = ns
      if (ns in boot) claimed["apps." boot[ns]] = 1
    }
    END {
      for (i = 1; i <= count; i++) {
        ns = names[i]
        path = ns
        gsub(/\./, "/", path)
        if (ns in boot) path = "apps/" boot[ns]
        else if (ns !~ /^(apps|tests)\./ || ns in claimed) path = "programs/" path
        print ns ".main", path ".g.bin"
      }
    }'
}

if [ "$#" -eq 3 ] && [ "$1" = --list ]; then
  program_paths "$2" "$3"
  exit 0
fi

usage="apps/<name>.c, tests/<name>.c or a program, <namespace>.main"
pinned=
if [ "$#" -eq 4 ] && [ "$1" = --pinned ]; then
  pinned=1
  shift
fi
case $# in
1) sdk= ;;
3) sdk="$(cd "$(dirname "$0")" && pwd)" ;;
*) die "usage: $0 <$usage>, or in a Garden.app's SDK $0 <program> <tree> <directory>" ;;
esac
if [ -n "$pinned" ]; then
  # The source owner supplies the verified G entry point. Only the SDK
  # sees it, as one compiler argument. The artifact name is chosen here.
  case "$1" in
  '' | *[!a-z0-9.]* | .* | *. | *..*) die "invalid pinned function name" ;;
  esac
  name=program
  program=$1
  binary=program.g.bin
else
  case "$1" in
  apps/quic.c)
    die "apps/quic.c links its transport and TLS libraries: run gmake"
    ;;
  apps/source.c)
    die "apps/source.c links lang's library besides the runtime, which make builds it with: run make"
    ;;
  apps/*.c | tests/*.c)
    dir=${1%%/*}
    name=${1#*/}
    name=${name%.c}
    case "$name" in
    '' | *[!A-Za-z0-9_]*) die "$1: not $usage" ;;
    esac
    program=
    source=$1
    binary=_build/$dir/$name.bin
    ;;
  *.main)
    program=$1
    ns=${program%.main}
    # G namespace components are lower-case words. Check before using them in paths.
    case "$ns" in
    '' | *[!a-z0-9.]* | [!a-z]* | *. | *..* | *.[0-9]*) die "$1: invalid G namespace" ;;
    esac
    name=${ns##*.}
    ;;
  *) name= ;;
  esac
fi
[ -n "$name" ] || die "$1: not $usage"

if [ -z "$sdk" ]; then
  cd "$(dirname "$0")/.."
  [ -n "$program" ] || [ -f "$source" ] || die "$source: no such file"

  # The record and what it names. The whole build writes the record last
  # (Makefile), so nothing it built is newer than the record; and it says in
  # _build/app.since when it began, so that no source it built from is newer
  # than that: a source saved while the build ran, after its object was
  # made, is newer than the build's beginning and older than its end.
  record=_build/app.env
  since=_build/app.since
  [ -f "$record" ] && [ -f "$since" ] || die "no $record, which the whole build writes: run make once"
  . "./$record"
  tree=$APP_SRC
  work=_build
  for tool in "${APP_CC%% *}" "$APP_NM" "$APP_OBJCOPY"; do
    command -v "$tool" > /dev/null || die "$tool not found (AGENTS.md section 5: brew install llvm lld)"
  done
  if [ -n "$program" ]; then
    [ -x "$APP_LANG" ] || die "no $APP_LANG, the app language's compiler: run make once"
  fi
  for object in $APP_OBJS; do
    [ -f "$object" ] || die "no $object, of the cell runtime: run make once"
  done
  # A directory is looked at with its files: a file that left it or was
  # renamed in it changes no file's time. Not the files of an editor or of
  # the Finder, whose names begin with a dot.
  cure="run make, or make $record, which builds the compiler, the runtime and their tests and no app"
  newer="$(find "$APP_LANG" $APP_OBJS -newer "$record" 2> /dev/null | head -n 1)"
  [ -z "$newer" ] || die "$newer is newer than $record, as after a build that did not finish: $cure"
  newer="$(find $APP_WATCH -not -name '.*' -newer "$since" 2> /dev/null | head -n 1)"
  [ -z "$newer" ] || die "$newer changed since the whole build that wrote $record began: $cure"
else
  # By itself. The tree and the directory are made whole paths before the
  # script enters the SDK, whose record names what it holds from there.
  [ -f "$sdk/app.env" ] || die "no $sdk/app.env: $0 <program> <tree> <directory> is a Garden.app's SDK's (docs/vzrun.md 9), and in a repository $0 <app>"
  [ -n "$program" ] || die "$1: by itself an app is a program, <namespace>.main"
  [ -n "$2" ] && [ -n "$3" ] || die "the tree and the directory are each a path, not an empty word"
  tree="$(cd "$2" 2> /dev/null && pwd)" || die "$2: no such directory"
  case "$3" in
  /*) work=$3 ;;
  *) work=$PWD/$3 ;;
  esac
  cd "$sdk"
  . ./app.env
  # The person's tools, by the names the record gives them. Homebrew's
  # LLVM first, which is what make built the runtime with: clang there is
  # the compiler of a repository's binaries, so the binary is the one a
  # repository builds. PATH's clang is Apple's on every Mac, which has
  # no lld and makes other code. -fuse-ld=lld is clang's ld.lld, which
  # it finds on PATH.
  PATH="$APP_PATH:$PATH"
  missing=
  for tool in "${APP_CC%% *}" ld.lld "$APP_NM" "$APP_OBJCOPY"; do
    command -v "$tool" > /dev/null || missing="$missing $tool"
  done
  [ -z "$missing" ] || die "no${missing} on this Mac, in $(echo "$APP_PATH" | sed 's/:/, /g') or on PATH: building a program needs Homebrew's LLVM and lld, which Garden does not bring: brew install llvm lld"
  [ -x "$APP_LANG" ] || die "no $sdk/$APP_LANG, the app language's compiler: this Garden.app is not whole"
  # Made once nothing above refused, so that a refusal leaves nothing.
  mkdir -p "$work" || die "$work: cannot make the directory"
fi

if [ -n "$program" ] && [ -z "$pinned" ]; then
  paths=$(program_paths "$APP_LANG" "$tree")
  path=$(printf '%s\n' "$paths" | awk -v prog="$program" '$1 == prog { print $2 }')
  [ -n "$path" ] || die "$program: no such namespace main"
  binary=_build/$path
fi
if [ -n "$sdk" ]; then binary=$work/${binary##*/}; fi

tmp="$(mktemp -d "$work/build-app.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

if [ -n "$program" ]; then
  source=$tmp/$name.g.c
  "$APP_LANG" build "$tree" "$program" > "$source"
fi
$APP_CC -c "$source" -o "$tmp/$name.o"
$APP_LD $APP_OBJS "$tmp/$name.o" -o "$tmp/$name.elf"
start="$("$APP_NM" "$tmp/$name.elf" | awk '$3 == "_start" { print $1 }')"
[ "$start" = "$APP_START" ] || die "$binary: _start is at 0x$start, not 0x$APP_START"
"$APP_OBJCOPY" -O binary "$tmp/$name.elf" "$tmp/$name.bin"
mkdir -p "${binary%/*}"
mv -f "$tmp/$name.bin" "$binary"
# The whole build made this binary from an executable it keeps, and takes
# a binary newer than that for done. This binary is newer and may be of a
# source that is put back later with the C it gives unchanged, which make
# would not see: without the executable make links and copies again.
if [ -z "$sdk" ]; then
  elf=_build/elf_app/${binary#_build/}
  rm -f "${elf%.bin}.elf"
fi
echo "$binary"

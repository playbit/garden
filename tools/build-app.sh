#!/bin/sh
# tools/build-app.sh <app>: build one app and, for G, the programs it can start
# (AGENTS.md section 4). An app is a C source relative to the
# repository, apps/<name>.c for a cell the system runs or tests/<name>.c
# for a test, or a program of the app language's source tree named as lang
# names it, <namespace>.main (docs/lang.md 2); its
# binary keeps the namespace in its name under _build/programs. Bundled
# system cells and tests keep their boot paths under _build/apps and _build/tests:
#
#   tools/build-app.sh tests/hello.c      writes _build/tests/hello.bin
#   tools/build-app.sh tests.hello.main   writes _build/tests/hello.g.bin
#
# With GARDEN_BUILD=_build/web it builds for make's web target, from that
# directory's record and into it (Makefile, TARGET).
#
# It runs what the whole build runs for that binary: for a program the app
# language's compiler, then the C compiler, the link with the cell runtime
# and llvm-objcopy. A repository C build refreshes its binary leaf. The
# script prints the binary's path. With what, it reads from
# _build/app.env, which make writes (Makefile, "the record"): no flag is
# written here. The repository build supplies the compiler and runtime.
# The script requires a fresh build record when the Makefile, compiler
# or runtime sources, or compiler test inputs change.
#
# Safe to run several at once, for one app too: the steps write to a
# directory of the run's own and the binary is renamed into place.
set -eu

# The build directory: _build, or the one of make's TARGET (Makefile, B).
b=${GARDEN_BUILD:-_build}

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
      boot["sys.bootstrap"] = "bootstrap"
      boot["sys.home"] = "home"
      boot["sys.fs"] = "fs"
      boot["sys.fs.create"] = "fscreate"
      boot["sys.fs.invite"] = "fsinvite"
      boot["sys.fs.invite.delivery"] = "fsdelivery"
      boot["sys.fs.invite.removal"] = "fsremoval"
      boot["sys.fs.branch"] = "fsbranch"
      boot["sys.fs.peer"] = "fspeer"
      boot["sys.fs.transport"] = "fstransport"
      boot["sys.replicator"] = "replicator"
      boot["sys.gateway"] = "gateway"
      boot["sys.gpu"] = "gpu"
      boot["sys.clipboard"] = "clipboard"
      boot["sys.compositor"] = "compositor"
      boot["sys.ap"] = "gardenap"
      boot["sys.quic"] = "quicprovider"
      boot["sys.vault"] = "vault"
      boot["sys.llm"] = "llm"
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

# A boot of a program needs the ones it can start too (tools/selection.py).
# Build those that are missing, are another version's or were linked before
# the compiler or runtime there is now, which their code hash does not say.
build_children() {
  PATHS=$paths python3 - "$b" "$binary" "$APP_BACKEND" "$APP_LANG" $APP_OBJS cell/cell.ld <<'PYTHON'
from pathlib import Path
import os
import subprocess
import sys

build, root, *inputs = map(Path, sys.argv[1:])
since = max(path.stat().st_mtime_ns for path in inputs)
paths = dict(line.split() for line in os.environ["PATHS"].splitlines())
todo = [root]
for binary in todo:
    for line in binary.with_suffix(".deps").read_text().splitlines()[1:]:
        kind, code, name = line.split()
        if kind != "prog" or name not in paths:
            continue
        child = build / paths[name]
        # The program's code hash in its trailer (struct sys_program, cell/sys.h).
        if (not child.is_file() or not child.with_suffix(".deps").is_file()
                or child.stat().st_mtime_ns < since
                or child.read_bytes()[-132:-100].hex() != code):
            made = subprocess.run(["tools/build-app.sh", name], stdout=subprocess.DEVNULL)
            if made.returncode:
                sys.exit(f"tools/build-app.sh: {name}, which {root} can start, does not build")
        if child not in todo:
            todo.append(child)
PYTHON
}

if [ "$#" -eq 3 ] && [ "$1" = --list ]; then
  program_paths "$2" "$3"
  exit 0
fi

usage="apps/<name>.c, tests/<name>.c or a program, <namespace>.main"
[ "$#" -eq 1 ] || die "usage: $0 <$usage>"
case "$1" in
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
  binary=$b/$dir/$name.bin
  ;;
*.main)
  program=$1
  ns=${program%.main}
  # G namespace components are lower-case words. Check before using them in paths.
  case "$ns" in
  '' | *[!a-z0-9_.]* | [!a-z]* | *. | *..* | *.[0-9_]*) die "$1: invalid G namespace" ;;
  esac
  name=${ns##*.}
  ;;
*) name= ;;
esac
[ -n "$name" ] || die "$1: not $usage"

cd "$(dirname "$0")/.."
[ -n "$program" ] || [ -f "$source" ] || die "$source: no such file"

# The record and what it names. The whole build writes the record last
# (Makefile), so nothing it built is newer than the record; and it says in
# _build/app.since when it began, so that no source it built from is newer
# than that: a source saved while the build ran, after its object was
# made, is newer than the build's beginning and older than its end.
record=$b/app.env
since=$b/app.since
[ -f "$record" ] && [ -f "$since" ] || die "no $record, which the whole build writes: run make once"
. "./$record"
[ -x "$APP_BACKEND" ] || die "no $APP_BACKEND: run make"
tree=$APP_SRC
work=$b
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
cure="run make, or make $record, which builds the compiler and the runtime and no app"
for input in $APP_WATCH; do
  [ -e "$input" ] || die "$input is missing from the sources named by $record: $cure"
done
newer="$(find "$APP_BACKEND" "$APP_LANG" $APP_OBJS -newer "$record" 2> /dev/null | head -n 1)"
[ -z "$newer" ] || die "$newer is newer than $record, as after a build that did not finish: $cure"
newer="$(find $APP_WATCH -not -name '.*' -newer "$since" 2> /dev/null | head -n 1)"
[ -z "$newer" ] || die "$newer changed since the whole build that wrote $record began: $cure"
# A partial app.env build relinks start.o without replacing Bedrock
# in an existing image. The two must agree before a direct start.
for image in "$b/initramfs.cpio" "$b/garden.cpio"; do
  [ -f "$image" ] || continue
  [ -f "$b/bedrock" ] && [ -f "$b/cell-runtime.h" ] || die "incomplete build in $b: run the full make for this target"
  # macOS /bin/sh tests -nt at whole seconds. The links can be milliseconds apart.
  newer=$(find "$b/cell-runtime.h" \( -newer "$image" -o -newer "$b/bedrock" \))
  [ -z "$newer" ] || die "shared runtime rebuilt since $image or its Bedrock: run the full make for this target"
done
# Init starts a program only with the bytes of the blob ids it names, from
# the catalog in the image (Makefile, SYSTEM_ASSETS). After one of its
# files changed, a program that names the new id starts only on an image
# the whole build made since, which also checks that a constant holds the
# id. Both the catalog and the image it is packed into must be newer: a
# build that failed later may have written the catalog alone, and
# host/web/mkcpio.sh packs the web image from the catalog there is. The
# image is make's initramfs, or the web target's garden.cpio. With none of
# them there is no image yet to be behind.
for made in "$b/system-assets" "$b/initramfs.cpio" "$b/garden.cpio"; do
  [ -f "$made" ] || continue
  newer="$(find $SYSTEM_ASSETS tools/system-ranges.txt -newer "$made" 2> /dev/null | head -n 1)"
  [ -z "$newer" ] || die "$newer changed after $made was written: run make, the whole build, which builds the catalog and the image again"
done

if [ -n "$program" ]; then
  paths=$(program_paths "$APP_LANG" "$tree")
  path=$(printf '%s\n' "$paths" | awk -v prog="$program" '$1 == prog { print $2 }')
  if [ -z "$path" ]; then
    "$APP_LANG" list "$tree" "$ns" > /dev/null 2>&1 || die "$program: no such namespace $ns"
    die "$program: $ns has no function main"
  fi
  binary=$b/$path
fi

tmp="$(mktemp -d "$work/build-app.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

if [ -n "$program" ]; then
  source=$tmp/$name.g.c
  "$APP_LANG" build "$tree" "$program" "$tmp/app.deps" > "$source"
fi
"$APP_BACKEND" --direct "$record" "$source" "$tmp"
mkdir -p "${binary%/*}"
if [ -z "$program" ]; then
  python3 tools/c-entries.py --one "$b/c-entries.ok" "$tmp/app.bin" "$binary"
else
  # Serialize the two renames across concurrent builds of the same app.
  python3 - "$tmp" "$binary" <<'PYTHON'
from fcntl import flock, LOCK_EX
from pathlib import Path
import os
import sys

work, target = map(Path, sys.argv[1:])
directory = os.open(target.parent, os.O_RDONLY)
flock(directory, LOCK_EX)
(work / "app.deps").replace(target.with_suffix(".deps"))
(work / "app.bin").replace(target)
os.close(directory)
PYTHON
fi
# The whole build made this binary from an executable it keeps, and takes
# a binary newer than that for done. This binary is newer and may be of a
# source that is put back later with the C it gives unchanged, which make
# would not see: without the executable make links and copies again.
elf=$b/elf_app/${binary#"$b"/}
rm -f "${elf%.bin}.elf"
[ -z "$program" ] || build_children
echo "$binary"

#!/bin/sh
# tools/build-app.sh <app>: one app's binary from its source, and nothing
# else (AGENTS.md section 4). An app is a C source relative to the
# repository, apps/<name>.c for a cell the system runs or tests/<name>.c
# for a test, or a program of the app language's source tree named as lang
# names it, apps.<name>.main or tests.<name>.main (docs/lang.md 2); its
# binary goes under _build/apps or _build/tests, by the same word:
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
# Safe to run several at once, for one app too: the steps write to a
# directory of the run's own and the binary is renamed into place.
set -eu
cd "$(dirname "$0")/.."

die() {
  echo "$0: $*" >&2
  exit 1
}

usage="apps/<name>.c, tests/<name>.c or a program, apps.<name>.main or tests.<name>.main"
[ $# -eq 1 ] || die "usage: $0 <$usage>"
case "$1" in
apps/source.c)
  die "apps/source.c links lang's library besides the runtime, which make builds it with: run make"
  ;;
apps/*.c | tests/*.c)
  dir=${1%%/*}
  name=${1#*/}
  name=${name%.c}
  program=
  source=$1
  binary=_build/$dir/$name.bin
  ;;
apps.*.main | tests.*.main)
  dir=${1%%.*}
  name=${1#*.}
  name=${name%.main}
  program=$1
  binary=_build/$dir/$name.g.bin
  ;;
*) name= ;;
esac
case "$name" in
'' | *[!A-Za-z0-9_]*) die "$1: not $usage" ;;
esac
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

tmp="$(mktemp -d _build/build-app.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM

if [ -n "$program" ]; then
  source=$tmp/$name.g.c
  "$APP_LANG" build "$APP_SRC" "$program" > "$source"
fi
$APP_CC -c "$source" -o "$tmp/$name.o"
$APP_LD $APP_OBJS "$tmp/$name.o" -o "$tmp/$name.elf"
start="$("$APP_NM" "$tmp/$name.elf" | awk '$3 == "_start" { print $1 }')"
[ "$start" = "$APP_START" ] || die "$binary: _start is at 0x$start, not 0x$APP_START"
"$APP_OBJCOPY" -O binary "$tmp/$name.elf" "$tmp/$name.bin"
mkdir -p "_build/$dir"
mv -f "$tmp/$name.bin" "$binary"
# The whole build made this binary from an executable it keeps, and takes
# a binary newer than that for done. This binary is newer and may be of a
# source that is put back later with the C it gives unchanged, which make
# would not see: without the executable make links and copies again.
elf=_build/elf_app/${binary#_build/}
rm -f "${elf%.bin}.elf"
echo "$binary"

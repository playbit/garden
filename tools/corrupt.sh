#!/bin/sh
# tools/corrupt.sh: breaks the store on purpose, so that the next boot has
# something to recover from (docs/m2.md 7, acceptance 4 and 5).
#
#   tools/corrupt.sh extent <n>          flips a byte of revision extent n
#   tools/corrupt.sh page <n> <slot>     flips a byte of slot slot of extent n
#   tools/corrupt.sh super <A|B|newer>   flips a byte of a superblock copy
#
# One byte, the first of the extent, the page or the copy, XOR 0xFF: the
# hash over it fails on the next read. sv's commit line names the extent a
# revision went to; a delta's pages are at its slots from 5 on, in page
# order (docs/revisions.md 2); "newer" is the copy with the higher
# generation, the one the next boot would take. Run on the Mac between
# boots, never while sv runs.
set -eu
cd "$(dirname "$0")/.."
img=_build/store.img

usage() {
  echo "usage: $0 extent <n> | page <n> <slot> | super <A|B|newer>" >&2
  exit 1
}
[ $# -eq 2 ] || [ $# -eq 3 ] || usage
[ -f "$img" ] || { echo "$0: $img: no such file (run build.sh)" >&2; exit 1; }

# generation <offset>: the generation field of the superblock copy at offset
# (docs/store.md, "The superblock": the third 8-byte field).
generation() {
  od -An -tu8 -j "$(( $1 + 16 ))" -N 8 "$img" | tr -d ' '
}

case "$1" in
extent)
  [ $# -eq 2 ] || usage
  case "$2" in '' | *[!0-9]*) usage ;; esac
  [ "$2" -ge 1 ] && [ "$2" -le 8192 ] || usage
  offset=$(( $2 * 2097152 ))
  ;;
page)
  [ $# -eq 3 ] || usage
  case "$2" in '' | *[!0-9]*) usage ;; esac
  case "$3" in '' | *[!0-9]*) usage ;; esac
  [ "$2" -ge 1 ] && [ "$2" -le 8192 ] && [ "$3" -le 511 ] || usage
  offset=$(( $2 * 2097152 + $3 * 4096 ))
  ;;
super)
  ga=$(generation 0)
  gb=$(generation 4096)
  echo "$0: superblock A is at generation $ga, B at $gb"
  case "$2" in
  A) offset=0 ;;
  B) offset=4096 ;;
  newer) if [ "$ga" -ge "$gb" ]; then offset=0; else offset=4096; fi ;;
  *) usage ;;
  esac
  ;;
*) usage ;;
esac

byte=$(od -An -tu1 -j "$offset" -N 1 "$img" | tr -d ' ')
flipped=$(( byte ^ 255 ))
printf "$(printf '\\%03o' "$flipped")" \
  | dd of="$img" bs=1 seek="$offset" count=1 conv=notrunc 2>/dev/null
echo "$0: the byte at offset $offset was $byte, now $flipped"

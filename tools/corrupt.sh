#!/bin/sh
# tools/corrupt.sh: breaks the store on purpose, so that the next boot has
# something to survive or to fail by name (docs/store.md, "Reading"):
#
#   tools/corrupt.sh [-f <image>] page <n>        a byte of page n: a data page
#   tools/corrupt.sh [-f <image>] node <n> [<m>]  a byte of a node's copy at
#                                                 page n, or of both, n and m
#   tools/corrupt.sh [-f <image>] super <A|B|newer> [both]
#                                                 a byte of a superblock's
#                                                 front copy, or of both
#
# One byte, the first of the page or the copy, XOR 0xFF: the hash or the
# check over it fails on the next read. Bedrock's commit line names where the
# first block that stored something went: "node at page <n> and <m>,
# pages from <p>", the two copies of its level 1 node and the first of
# the pages it wrote, or "whole at page <w>". A data page has no second
# copy and no older revision: the next boot names it and its block cannot
# be read. A node's second copy serves when its first is broken; with
# both broken the node is lost, and every block under it with it. A dense
# level 1 node is five pages, its places in the fifth: `page <n + 4>`
# breaks those, which the node's check finds. "newer" is the superblock
# with the higher generation, the one the next boot would take: its copy
# at the device's end serves when its front copy is broken, and with both
# broken the next boot takes the other, if what it names is still whole.
# The image is _build/store.img, or <image>: a named instance's,
# _build/<name>.store.img. Run on the Mac between boots, never while Bedrock
# runs, and never on an image that holds what you keep.
set -eu
cd "$(dirname "$0")/.."
img=_build/store.img

usage() {
  echo "usage: $0 [-f <image>] page <n> | node <n> [<m>] | super <A|B|newer> [both]" >&2
  exit 1
}
if [ $# -ge 2 ] && [ "$1" = "-f" ]; then
  img=$2
  shift 2
fi
[ $# -ge 2 ] && [ $# -le 3 ] || usage
[ -f "$img" ] || { echo "$0: $img: no such file (run make)" >&2; exit 1; }

# field <offset>: the 8-byte integer at a byte offset of the image.
field() {
  od -An -tu8 -j "$1" -N 8 "$img" | tr -d ' '
}

# The device's pages, P, from superblock A's front copy (docs/store.md,
# "The superblock": pages at 40), else B's.
pages=$(field 40)
[ "$pages" -gt 0 ] || pages=$(field 4136)

# page_ok <n>: a page number inside the device.
page_ok() {
  case "$1" in '' | *[!0-9]*) usage ;; esac
  [ "$1" -lt "$pages" ] || { echo "$0: page $1 is past the device's $pages" >&2; exit 1; }
}

# flip <page>: the first byte of the page, XOR 0xFF.
flip() {
  offset=$(( $1 * 4096 ))
  byte=$(od -An -tu1 -j "$offset" -N 1 "$img" | tr -d ' ')
  flipped=$(( byte ^ 255 ))
  printf "$(printf '\\%03o' "$flipped")" \
    | dd of="$img" bs=1 seek="$offset" count=1 conv=notrunc 2>/dev/null
  echo "$0: the first byte of page $1 was $byte, now $flipped"
}

case "$1" in
page)
  [ $# -eq 2 ] || usage
  page_ok "$2"
  flip "$2"
  ;;
node)
  page_ok "$2"
  flip "$2"
  if [ $# -eq 3 ]; then
    page_ok "$3"
    flip "$3"
  fi
  ;;
super)
  ga=$(field 16)
  gb=$(field 4112)
  echo "$0: superblock A is at generation $ga, B at $gb (their front copies)"
  case "$2" in
  A) letter=0 ;;
  B) letter=1 ;;
  newer) if [ "$ga" -ge "$gb" ]; then letter=0; else letter=1; fi ;;
  *) usage ;;
  esac
  flip "$letter"
  if [ $# -eq 3 ]; then
    [ "$3" = both ] || usage
    flip $(( pages - 2 + letter ))
  fi
  ;;
*) usage ;;
esac

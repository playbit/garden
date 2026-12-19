#!/bin/sh
# Run from the repository root after gmake, into a fresh directory per variant.
set -eu
tools=tools/scene-payload
for variant in "$@"; do
  case $variant in
    base) series='' ;;
    mask|zero) series=$variant ;;
    typed|arena|split|cold|lazy) series="mask $variant" ;;
    grow|frame) series="mask split $variant" ;;
    direct) series="mask split cold" ;;
    dense) series="mask split cold dense" ;;
    peak) series="mask split cold dense peak" ;;
    *) echo "unknown layout $variant" >&2; exit 1 ;;
  esac
  root=${STUDY_ROOT:-_build/study}
  d=$root/$variant
  mkdir -p "$root"
  mkdir "$d"
  cp -R src/ "$d/"
  cp "$tools/scene_sweep.g" "$tools/scene_dense.g" "$tools/scene_capacity.g" "$tools/scene_payload.g" tools/scene-ink/scene_ink.g "$d/tests/"
  for change in $series; do
    git apply --directory="$d" "$tools/$change.patch"
  done
done

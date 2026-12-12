#!/bin/sh
# tools/run.sh <binary>...: the dev loop (docs/m1.md 1.3). Builds
# everything, boots the Garden image with this repository shared over
# virtio-fs as "garden", and has Bedrock run the binaries from the share:
#
#   tools/run.sh _build/tests/hello.bin
#
# Paths are relative to the repository. They go after "--" on the kernel
# command line: the kernel passes everything after it to init as arguments
# verbatim, where a word before it is dropped if it contains a dot (the
# module.parameter syntax). The result of a run is what was printed: vzrun
# exits 0 whenever the guest powered off.
set -eu
cd "$(dirname "$0")/.."
# GNU make 4 from Homebrew before the 3.81 of macOS, which the Makefile
# refuses (AGENTS.md section 5).
PATH="/opt/homebrew/opt/make/libexec/gnubin:$PATH" make
exec sh run.sh "$@"

# 2026-11-26, G2, a 200 KiB build-port round trip

On an Apple M5 Max (Mac17,7), macOS 27.2 (26B123), Darwin 27.2.0,
Garden Linux 7.3.3 with 4 KiB pages ran under Virtualization.framework
with four vCPUs and 2,048 MiB. The physical Mac has 16 KiB pages
(`hw.pagesize`). Garden cells ran at EL0 with nesting disabled.
The checkout was based on `c10781fc` and used the development SDK.

| Fresh boot | Guest → Mac, 204,800 B (ms) | Mac → guest, 204,800 B (ms) | Round trip, 409,600 B (ms) | Mac Hello build (ms) | Mac Clicker build (ms) |
|---|---:|---:|---:|---:|---:|
| 1 | 2.184 | 0.362 | 2.547 | 260 | 354 |
| 2 | 2.060 | 0.407 | 2.467 | 258 | 353 |
| 3 | 1.939 | 0.385 | 2.324 | 263 | 357 |
| 4 | 3.717 | 0.768 | 4.485 | 275 | 371 |
| 5 | 2.453 | 0.461 | 2.914 | 272 | 370 |
| **Median** | **2.184** | **0.407** | **2.547** | **263** | **357** |

The median round trip cost 0.97% of one Hello build and 0.71% of one
Clicker build. It is small enough to try the dedicated port. The trial
times transport and verification on a synthetic request and reply.
Actual emitted C and flat binary sizes were 99,587 and 46,472 bytes for
Hello, and 216,545 and 75,288 bytes for Clicker. End-to-end G2 build
times still require the in-cell emitter and host service.

## Repeat

From a built checkout on the Mac, with one warm-up port boot, then one
fresh boot per row followed by two serial one-app builds:

```sh
gmake -j8
python3 tests/buildport.py
set -e
for sample in 1 2 3 4 5; do
  python3 tests/buildport.py
  _build/garden build tests.hello.main
  _build/garden build tests.clicker.main
done
wc -c _build/obj/tests/hello.g.c _build/obj/tests/clicker.g.c \
  _build/tests/hello.g.bin _build/tests/clicker.g.bin
```

The Python driver boots the trial cell and init from the initramfs with
a private Mac socket and disposable disk. Init gives the cell the peer
Channel. Bytes cross `sv/port.c`, Linux's `/dev/vport<n>p2` and
`vzrun`'s virtio-console attachment and Unix-socket bridge. The
prospective build port would terminate in `vzrun` itself.

Both receivers compare all bytes against a position-dependent pattern
prepared before timing. The reply uses a different pattern. On one Mac
monotonic clock, the first interval starts with the one-byte go signal
and ends when the Mac has verified the request. The second ends when
the Mac reads the cell's one-byte acknowledgement after the cell has
verified the reply. The round trip spans both intervals in the same
boot. The table counts payload bytes. Readiness and final release are
outside the clock. Guest writes are synchronous sends of at most 4,000
bytes each. The Mac writes the reply with one `sendall`, and the guest
consumes the available fragments. These directional timings include
those different send costs.

The two build columns are the CLI's elapsed time around the repository
one-app script with warm prerequisites. Each invocation emits C, compiles,
links, verifies the entry point and produces a fresh flat binary. The
ref-qualified build also exports a tree. That export is outside these
two columns.

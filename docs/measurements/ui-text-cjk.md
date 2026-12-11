# 2026-12-11, the cost of one line of Japanese

An ordinary GPU client declared both public Noto ranges and used the kit’s
`std.ui.latin.shaperun` and the compositor’s `std.paint.glyphs.run`. A
single binary drew “Garden” twice, then “日本語” twice in the same cell,
on a 256 × 32 linear half-float target at the kit’s medium weight and
13.75-unit em. Each readback had visible ink. The cell began with an empty outline
atlas. The Japanese line inherited the initialized painter and Inter tables
that a running UI already held. Its first draw started with a cold CJK
face and an empty verified range cache. Its second reused the face, atlas
and mappings.

The origin was the [offline filesystem fixture](../running.md#installed-ranges-with-an-offline-origin)
with the unmodified published faces. Init used the production catalog and
the consumer used ordinary `blob` constants. Authenticated descriptor,
manifest and chunk reads, commits, grant delivery and cell page faults
are included. The local origin makes these timings repeatable without
including network transfer time.

The M1 Max (MacBookPro18,4, 10 cores, 32 GiB) ran macOS 27.0 with 16 KiB
host pages. Garden used Linux 7.3.3, 4 KiB pages, 2 GiB, four vCPUs and
EL0 cells without nesting. The display was in memory and every boot was
incognito. One VM ran at a time. The M5 Max built the binaries. Each boot
waited for a two-sample CPU reading with at least 85% idle.

The nine pre-boot samples recorded 93.90–95.70% idle, one-minute load
1.59–1.87 and 2,577–2,612 seconds since the last input. The line probe
used the T10 working tree on `01023163`. The production image hashes for
the hello comparison appear below.

## What the drawing cell held

All three fresh boots gave the same counts. The Inter-only column is the
state after two Inter frames. The Japanese column is the state after the
first Japanese frame. The second Japanese frame kept those counts and
issued zero origin requests.

| Quantity | Inter only | After “日本語” |
|---|---:|---:|
| Noto ranges reserved by the cell | 0 | 1 CJK, 0 emoji |
| Declared bytes reserved, rounded VA | 0 | 36,174,296 bytes, 36 MiB VA |
| Unique descriptor / manifest / data reads from the origin | 0 / 0 / 0 | 1 / 1 / 6 |
| Bytes in those origin reads | 0 | 64 + 576 + 12,582,912 = 12,583,552 |
| Read-only 2 MiB font windows and their Space capabilities | 0 | 6 |
| Cell share’s total object count / byte charge | 5 / 2,205 B | 11 / 4,851 B |
| Live host memory in the supervisor’s shared store block pool | 32 KiB | 12,280 KiB |

The registered CJK range has 18 chunks. This line read chunks 0, 3, 6,
10, 12 and 14. Six Space capabilities added **2,646 bytes of object
charge** to the drawing cell. The page pool held **12,248 KiB more host
memory** across the instance. Other readers can share the verified
backing and acquire their own read-only windows. The common outline
atlas has a fixed 2 MiB GPU budget. GPU allocation and runtime heap
capacity are separate from the block pool and object charges above.

The probe sampled `extent_runs` and `extents_open` in `cell/space.c` for
pager-backed runs. One read-only Space grant backs each open chunk and its
mapping. A measurement-only supervisor reported `cell_share(c)->objects`,
`objects_charge` and `space_report()` while the cell was alive. The pool
starts at 32 KiB before drawing, remains there for both Inter draws, and
falls to 76 KiB after cell teardown. Each report and GPU readback ran
outside the timed intervals. Both font IDs were present in the executable
manifest for every draw. The Inter line used the catalog’s ordinary Inter
payload.

## First draw and repeat

Each number gives the median and range over three fresh boots. Shape time
ends on return from the kit. Paint time includes preparing the run’s
26.6 placements, drawing it and waiting for that submission to finish.
The total is measured per frame. The target readback found 662 pixels
with ink for the six Inter glyphs and 752 for the three CJK glyphs.

| Frame | Shape, ms | Paint and GPU completion, ms | Total, ms |
|---|---:|---:|---:|
| First Inter | 0.522 (0.521–0.564) | 18.389 (10.793–401.926) | 18.912 (11.314–402.490) |
| Repeated Inter | 0.0128 (0.0125–0.0135) | 2.516 (2.371–2.523) | 2.529 (2.384–2.536) |
| First Japanese | 74.875 (70.892–81.271) | 108.844 (106.723–109.657) | **181.599 (179.735–190.929)** |
| Repeated Japanese | 0.0366 (0.0353–0.0369) | 2.136 (1.957–2.138) | **2.171 (1.994–2.175)** |

The first Inter draw is also the first outline submission in each boot.
The first boot's 402 ms is included in its range. The Japanese timing
starts after two Inter draws. It measures first access with an existing
renderer. Origin service is local to the guest. A read over the public
network will also depend on its transfer and round-trip time.

A separate [two-reader check](../running.md#installed-ranges-with-an-offline-origin)
read only the sfnt headers of both faces. Two concurrent cold readers
finished in 97.246 and 99.368 ms. The third reader finished in 5.649 ms
with verified data already cached. Six unique origin requests served
the three cells, one descriptor, manifest and first chunk per font.

## tests/hello

Three alternating boot pairs used production images, in the order T9/T10,
T10/T9 and T9/T10, with the same C hello binary (`a26eda83`). Each boot
timed one million synchronous NOPs and one million batched NOPs and
exited zero. Neither image included the line probe’s measurement hook.

| Image (initramfs SHA-256 prefix) | Sync, ns/op, median (range) | Batched, ns/op |
|---|---:|---:|
| T9 (`86bba129`) | 1,476 (1,473–1,477) | 9 in all three boots |
| T10 (`6b69613e`) | 1,479 (1,473–1,480) | 9 in all three boots |

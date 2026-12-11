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

The three line probes recorded 95.58–95.99% idle, one-minute load
1.67–1.70 and 3,994–3,998 seconds since the last input. They used the
T10 working tree on `63fc52a8` with first-chunk checking. The production
image hashes for the separate hello comparison appear below.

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
| First Inter | 0.537 (0.534–0.558) | 17.785 (10.108–17.924) | 18.318 (10.645–18.481) |
| Repeated Inter | 0.0124 (0.0120–0.0134) | 2.451 (2.388–2.505) | 2.464 (2.400–2.517) |
| First Japanese | 82.308 (76.865–83.695) | 111.607 (111.572–112.677) | **194.985 (188.471–195.267)** |
| Repeated Japanese | 0.0376 (0.0370–0.0388) | 2.092 (1.935–2.132) | **2.129 (1.974–2.169)** |

The first Inter draw is also the first outline submission in each boot.
The Japanese timing includes acquiring and mapping the first verified
chunk before binding the font slice in the shaper. It starts after two Inter draws. It measures first access with an existing
renderer. Origin service is local to the guest. A read over the public
network will also depend on its transfer and round-trip time.

A separate [two-reader check](../running.md#installed-ranges-with-an-offline-origin)
read only the sfnt headers of both faces. Two concurrent cold readers
finished in 104.255 and 108.893 ms. The third reader finished in 4.665 ms
with verified data already cached. Six unique origin requests served
the three cells, one descriptor, manifest and first chunk per font.

With a fresh filesystem and no origin, the same two fallback faces
returned empty slices. Japanese and emoji shaped to Inter glyph zero.
A renderer receiving two positions for each stock face drew exactly the
same pixels as the corresponding two Inter missing glyphs. With an
origin missing the second chunk, a separate reader bound the first one
and faulted at offset 2,097,152. An origin serving a corrupt first chunk
was refused before binding with `SYS_ASSET_PAGE_DAMAGED`.

## tests/hello

Three alternating boot pairs used integrated production images, in the
order T9/T10, T10/T9 and T9/T10, with each build’s stock C hello binary
(T9 `a26eda83`, T10 `55f02b42`). Each boot timed one million synchronous NOPs
and one million batched NOPs and exited zero. Neither image included
the line probe’s measurement hook. The six quiet samples recorded
93.94–95.66% idle, one-minute load 1.80–1.94 and 4,415–4,432 seconds
since the last input.

| Image (initramfs SHA-256 prefix) | Sync, ns/op, median (range) | Batched, ns/op |
|---|---:|---:|
| T9 (`93ebd2a6`) | 1,477 (1,474–1,483) | 9 in all three boots |
| T10 (`01f45c60`) | 1,473 (1,472–1,487) | 9 in all three boots |

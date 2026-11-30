# 2026-11-30, changing GUI text and the cost of caching COLRv1 across restarts

On a log viewer, shaping and submitting 48 changing rows takes about a
millisecond. A few complex emoji can dominate the rest of the frame even
when every glyph is already on the GPU.

## Workload

The Apple M5 Max ran macOS 27.2, with 16 KiB host pages. Garden Linux
7.3.3 used four vCPUs, 2 GiB RAM, 4 KiB pages and EL0 cells without nested
virtualization. Each run booted a new VM. The offscreen display was
1280 × 800 at 60 Hz, backed by Dawn on Metal. The benchmark copies the G
source into a private build directory and instruments the compositor from
`b2b09901`. Run it from a built checkout with
`python3 tests/noto/perf/run.py`. The driver prints the run directory under `_build/gui-text-perf`.
[Benchmark driver](../../tests/noto/perf/run.py)

The two-column client changes the contents of all 48 rows every frame.
It shapes Inter at 14 px and weights 400 and 650, reassigning weights
every 24 frames. Two headings keep their shapes throughout. The control
uses an ASCII marker. In the other cases four visible rows use emoji.

- Common emoji cycle 🙂, 👍🏽 and ❤️ across three rows. The fourth shows 😀.
- The flags workload cycles 🔮, 🇸🇪 and 🇪🇨 and keeps 😀 in the fourth row.
- The changing-emoji workload keeps those same first three rows and
  replaces the fourth glyph on every frame with U+1F600 through U+1F64F.

Each workload runs 80 frames in each of three boots, rotating workload
order between trials. The warm figures pool the last 72 frames per boot
(216 samples). Client time runs from the start of building the new text
through sending Present. Compositor time includes the offscreen GPU
readback. Acknowledgement includes waiting for the display and the reply.
The intervals overlap. Other compiler jobs ran on the Mac during this series.

Median / p95 across warm frames. Each frame contains 2,312 positioned glyphs.

| Workload | Client, ms | Compositor, ms | Through acknowledgement, ms |
| --- | ---: | ---: | ---: |
| Inter only | 1.19 / 1.53 | 6.28 / 7.14 | 16.67 / 17.13 |
| Four common emoji | 1.17 / 1.32 | 11.89 / 12.58 | 16.67 / 17.18 |
| Four reused, including both flags | 1.22 / 1.45 | 187.81 / 193.37 | 200.00 / 200.35 |
| Same rows, one new emoji each frame | 1.20 / 1.33 | 187.64 / 190.06 | 200.00 / 200.63 |

| Whole 80-frame run | Preparations | Prepare, ms | Issue uploads, ms | Bytes uploaded | Peak GPU vectors | Largest staged glyph |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Inter only | 0 | 0.00 | 0.00 | 0 | 0 | 0 |
| Common | 4 | 0.45 | 1.22 | 27,996 | 27,996 | 11,676 |
| Reused flags | 4 | 11.25 | 1.43 | 747,824 | 747,824 | 721,188 |
| New each frame | 83 | 16.90 | 27.00 | 1,444,192 | 1,312,880 | 721,188 |

Each total is the median of three boots. An upload includes making the GPU
resources and issuing the writes. Under churn it can wait for earlier
work on the same queue. The largest staged glyph is the occupied paint
and curve upload span. The two fixed compiler output arrays reserve
2,621,440 bytes, and the largest GPU paint scratch buffer was 8,192 bytes.
These figures count the named buffers. Dawn and driver allocations, font
storage and compiler stacks are outside those counts.

## First frame after a restart

The experiment gives the compositor one Garden Space for an index and
one owned child Space for a page-aligned payload. The key is the complete
font SHA-256, the preparation format version and the glyph ID. Each
record locates the paint bytes and curve rows the stock GPU uploader
consumes. Size and screen position come from the current draw. A lookup
first checks the existing GPU cache. On a persistent hit it opens the
child, copies the two spans into upload staging and drops the mapping.
A miss compiles the glyph, stages the record and uploads it. The owner
commits the transaction after the run. The bank holds one face, at most
64 records and at most 2 MiB of payload. A new identity or a full bank
replaces its contents.

```mermaid
flowchart LR
    Draw --> GPU{Glyph on GPU?}
    GPU -->|yes| Paint
    GPU -->|no| Index{Record in Space?}
    Index -->|hit| Read[Map and copy spans]
    Index -->|miss| Compile[Prepare from font]
    Compile --> Stage[Stage record for commit]
    Stage --> Upload
    Read --> Upload
    Upload --> Paint
```

Each first-frame comparison starts a new compositor, GPU cell and VM.
The warm host filesystem cache can carry across boots. The mapped-read
timer starts before the index check and covers opening, faulting, copying
and closing the child on a hit. The index is opened at cell startup.
The client starts its first frame after opening its window and sending the
font resource. Upload time covers creating GPU resources and issuing
writes. Compositor time includes completion through readback. The timed
boots have frame capture disabled. A second restart series on a separate
store captures each first frame and compares its PNG byte for byte with
the from-font control.

Medians of three boots with the range in parentheses.

| First draw, ms | From font | Seed empty bank | Restart with bank |
| --- | ---: | ---: | ---: |
| Prepare from font | 10.69 (8.59–10.84) | 10.71 (9.61–10.89) | 0.00 |
| Find and read mapped spans | 0.00 | 0.00 | 6.57 (5.58–8.63) |
| Stage writes | 0.00 | 2.06 (2.05–2.15) | 0.00 |
| Issue uploads | 1.35 (1.21–1.42) | 1.36 (1.34–1.37) | 1.40 (1.28–1.54) |
| Commit after the frame | 0.00 | 11.33 (11.11–11.84) | 0.00 |
| First composite | 212.21 (207.10–215.50) | 207.99 (207.64–211.15) | 203.84 (203.03–205.49) |
| Client through first acknowledgement | 226.90 (213.85–232.30) | 224.98 (224.44–226.38) | 211.46 (210.82–216.07) |

A separate diagnostic drained the GPU queue before each restored glyph
and waited for its writes afterward. Creating resources, issuing writes
and waiting for completion took 3.29 (3.02–3.29) ms in total for the four
glyphs. This includes the four completion round trips. These fences run
only in the diagnostic.

The four records contain 747,824 bytes, occupying 186 payload pages.
Starting the persistent compositor with an empty cache creates and commits
its index before the client's first-frame timer. The supervisor recorded
32,768 bytes for that transaction, with 0.12 (0.10–0.15) ms of commit I/O.
The later glyph transaction wrote 831,488 bytes including store metadata.
Together they wrote 864,256 bytes on first use. The from-font control
contains no persistent root and performed no Garden commit.

In each of three trials, live-VM probes used the same seeded disk and scene. The
unmodified stock compositor held 20 KiB of resident Garden Space pool
memory after the draw. The persistent compositor held 784 KiB while
the Ecuador payload mapping was open and 40 KiB after its draw. The
remaining 20 KiB above stock includes the open cache index. The GPU
holds the uploaded vectors in both completed draws.

The changed-font trial increases the sfnt `head.fontRevision`, updates
both checksums and supplies the resulting face under its new SHA-256.
Its outlines are identical. The changed-format trial increments the
preparation version with the revised face still installed. Each causes
four misses, replaces the bank, and gets four hits on the following
boot. Both hits and misses upload the glyphs to the new GPU device.

Keep the stock compositor’s volatile, scale-independent GPU glyph cache.
The persistent tier reduced median first-composite time by 8.37 ms
and released its payload mapping. The first-acknowledgement ranges
overlap. Persistence incurs two transactions on first use and every
restart recreates the GPU objects. For frequently changing GUI
text, the larger opportunity is drawing a complex glyph already in the
GPU cache. Measure reuse of the painted result at repeated sizes and
device scales before adopting a persistent vector format.

## Physical input on an empty Home

A separate 120 Hz, 2560 × 1600 window run on `0c10119a` traced physical
macOS pointer events and typing into the focused Home composer on the same Mac. The
trace matched AppKit event timestamps to Input records, then matched the
cursor coordinates or the additional Inter X glyph in the composed
snapshot to the ordinal of the Dawn drawable. Core Animation's nonzero
`MTLDrawable.presentedTime` gave the display time. Unshown intermediate
positions and drawables with no timestamp are excluded.

| Physical pointer timing, 401 matched positions | Median | p95 | Maximum |
| --- | ---: | ---: | ---: |
| macOS event to AppKit responder | 3.29 ms | 8.54 ms | 16.71 ms |
| Supervisor timestamps the port record to Home receiving it | 0.10 ms | 0.20 ms | 2.87 ms |
| Dawn present to Core Animation display time | 22.73 ms | 23.76 ms | 31.95 ms |
| macOS event to displayed position | 26.01 ms | 33.20 ms | 41.04 ms |

All 13 X key-downs added a glyph to a frame. Nine of their first frames
had a presentation timestamp, 18.95–34.07 ms after the key event. The
operator confirmed responsive input and visible text. The private
instance had a fresh store and the default Home services with the Mac
agent service disabled. The uninstrumented checkout at the same revision also
responded to physical input after startup. A two-second, 1,001-move
gateway sweep reached its final scene position by the first poll at
2.066 seconds. The cause of the original sustained input delay is open.

One stock launch spent 6.07 seconds in Linux DHCP before `/init` ran.
The desktop's first-present line converts the raw guest counter to
microseconds, even though its label says “after the cell's start.”
During three further boots under host compiler load, a Mac-side observer
timed `./run.sh` to that console line at 816, 1,065 and 780 ms. DHCP
took 224, 512 and 221 ms. This startup wait precedes input dispatch.

# 2026-12-16, browsing installed source

Milestones 12–13, [sharing source by hash](../source.md#sharing-source-by-hash).
M5 Max, arm64 macOS 27.2, Darwin 27.2.0, 16 KiB host pages. Compare
`8274ee07` with reading only the pin's root and, for a selector, its
group. The control guest was built at `1e707dc5`. Only docs differ.

## Guest latency

Use separate disposable profiles for `tests.sketch_stream.main` and
`sys.gateway.main`. Change an attached comment on the entry, put and
install by source hash. The revisions have distinct entry hashes and
share dependencies. At 1, 4, 8 and 16 pins, halt and clone the disk for
each build. Boot each clone offscreen with the gateway and Source,
network and agent service off. Send six SOURCE_INSTALLED requests on
one agent connection. Time from send through DONE in milliseconds.
The first request after boot is a single sample. Warm is the median of
the next five. Every reply matched byte for byte across builds.

| Entry | Pins | First before | First after | Warm before | Warm after |
|---|---:|---:|---:|---:|---:|
| Sketch stream test | 1 | 14.315 | 1.199 | 1.631 | 0.113 |
| | 4 | 15.372 | 4.156 | 5.306 | 0.123 |
| | 8 | 21.946 | 7.865 | 9.968 | 0.125 |
| | 16 | 31.105 | 6.440 | 20.242 | 0.129 |
| Gateway | 1 | 27.492 | 0.242 | 14.613 | 0.112 |
| | 4 | 71.333 | 5.628 | 56.147 | 0.128 |
| | 8 | 125.021 | 5.830 | 113.032 | 0.116 |
| | 16 | 242.174 | 5.529 | 224.479 | 0.107 |

## Compiler work and scratch

Count host calls on the same edits with trapping UBSan. Each pin used
to require two parses, one program check and one emitter pass. All
three counts are now zero. At 16 pins the Sketch stream test went
from 1,216 object lookups to 16, Gateway from 8,224 to 16. Neither
list has recursive entry points. A selector takes two lookups. The
existing group reader validates every member and edge in the group.

Use a fresh anonymous mapping for the graph workspace in each host
process. Count its resident pages with `mincore` before and after the
first list, excluding the store, stack and output. Initially zero,
then 728 pages for the Sketch stream test or 1,006 for Gateway before
the change, two pages (32 KiB) for either after, at all four counts.
An empty list touched one page on both builds. This measures pages
touched in these cases. The shared workspace reservation remains
298,336,480 bytes. A group borrows the existing walk's member array,
32 bytes per member up to 16,384 members. No new persistent data.

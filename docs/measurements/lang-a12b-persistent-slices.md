# 2026-11-27, A12b, startup and commit with persistent slices

The usual machine, Apple M5 Max (Mac17,7) running macOS 27.2 with
16 KiB Mac pages. Garden
used Linux 7.3.3, 4 KiB Linux pages, four CPUs, 2,048 MiB and EL0 cells
with nesting disabled. The cell counter ran at 24 MHz.

Both G programs persisted an array of 1,024 records, each holding the
same 32-byte name. One used `str`, the other `buffer 32 byte`. Both
stored 32,768 bytes of characters. The packed slice value occupied
49,152 bytes including headers. The counted-buffer value occupied
40,960 bytes including counts.

Each program seeded its own disk. Each timed boot started from a clone
of that disk, checked the last name and committed the root twelve times
with SYNC. The two versions alternated order over five paired boots.
Counter reads bracketed the generated `g_roots_load()` and each complete
G `commit people`. Startup includes reading and checking the entry and
initializing the root's working storage. Times exclude console output.

| Representation | Startup, median of 5 (range) | Synchronous commit, median of 60 (range) |
|---|---:|---:|
| String slice | 335.5 µs (321.5–394.5) | 8.585 ms (7.685–14.655) |
| Counted byte buffer | 239.0 µs (230.2–256.3) | 8.316 ms (7.157–13.827) |

The slice form took 96.5 µs longer to reopen at the median. The
commit medians differed by 0.269 ms and their observed ranges overlapped.

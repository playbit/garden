# Small file edits, Garden store v7 on M4 Pro and M5 Max

With 64 edits to 64 real namespaces, retained growth was 59 pages
whole, 16 with definition spans and 5 with byte ranges. After 8,255
sparse edits to a 16 KiB file, both compact forms occupied 700 pages
in 64-edit packs. In 64 KiB packs spans occupied 461 pages and ranges
332. Each page is 4 KiB. Per-edit flushes still wrote about 15 pages
per compact change. These are host probes of the store core.

[2026-12-25, retained pages, I/O, replay and peer reads](../file-edits.md)

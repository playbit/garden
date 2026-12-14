# 2026-12-13, streaming SHOT, full-frame time and agent port throughput

[M5 Max Mac](README.md#november-2026-mac-setups), macOS 27.2 with
16 KiB pages. Incognito Garden Linux 7.3.3, 4 KiB pages, 2,048 MiB,
four vCPUs, EL0 cells and nesting off. The Mac was shared with builds.

## Complete frames

Compare the gateway and Mac bridge on the port ROOM branch before
the protocol change with the streaming pair. Use the same 1280 × 800
RGBA16Float frame from the compositor, GPU and inputbench, with
1 MiB socket buffers. Count 8,192,000 pixel bytes per picture and
time from the initial request through the last DONE, without file
encoding. Check each header, row range length and DONE. Each boot
starts with one warm-up picture, then three passes of eight pictures.
Two boots per protocol, earlier pair first. These are medians and
ranges over the six pass averages. The builds ran separately under
variable load, so the timing difference is descriptive only.

| Protocol | Requests per picture | ms per picture | MB/s of pixels |
|---|---:|---:|---:|
| SHOT and eight ROWS requests | 9 | 9.26 (9.11–12.16) | 884.45 (673.82–899.23) |
| Streaming SHOT | 1 | 6.46 (5.35–9.73) | 1,268.43 (841.61–1,530.87) |

## Portbench

The [earlier outbound workload](port-room.md) read a cached row range.
The updated [portbench](../../tests/portbench.py) requests a fresh
picture each time. It counts PIXELS payloads plus their eight-byte
headers, with the capture and DONE inside the timer. The two outbound
numbers measure different work.

Two fresh boots per direction, three passes per boot, medians
(minimum–maximum). Inbound and PING use the gateway alone. Outbound
uses the same scene as above. All six passes per workload completed.

| Work per pass | Result |
|---|---:|
| In, 64 records with 1 MiB payloads | 865.45 (609.9–969.6) MB/s |
| Out, eight complete pictures | 1,561.05 (604.6–1,669.6) MB/s |
| 1,000 PING/PONG pairs | 65.2 (60.4–70.8) µs per trip |

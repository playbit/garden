# 2026-12-03, QUIC clock and resumed upload time

A Garden guest resumed an 8 MiB upload from byte 65,536. The access point
and its file-backed HTTP/3 origin ran on the same M5 Max Mac as the VM.
The original C provider (`68c4a59`) interpolated packet time across
events. The corrected provider (`140937b`) samples the supervisor's
monotonic clock once per event that needs a timestamp.

| C provider | Median from OFFSET to committed receipt | Range, three runs |
|---|---:|---:|
| Interpolated clock | 141.1 ms | 125.1–142.8 ms |
| Supervisor clock | 220.1 ms | 219.5–221.7 ms |

The corrected median was 79 ms longer (56%).
The publisher sent 8,323,072 bytes after OFFSET. Each run used fresh
fixture state, interrupted the upload, restarted the AP and publisher,
and verified the retained descriptor and payload at the origin. The host
polled the guest console every 2 ms for the OFFSET and receipt messages.
Run order was original, corrected, corrected, original, original, corrected.

The host ran macOS 27.2 with 16 KiB pages. The guest used Linux 7.3.3,
4 KiB pages, four vCPUs, 2 GiB RAM, EL0 cells and Apple NAT without
nesting. An earlier fresh-upload harness stopped before OFFSET on the
original build and produced no timings. The earlier wired benchmark used a
remote S3-backed AP and measured the interpolated clock.
[Oregon upload measurements](blob-upload-provider.md)

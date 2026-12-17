# 2026-12-17, sharing a prepared G program, bytes and time to first use

[Run the experiment and inspect its trust boundaries](../../tools/share-study/README.md).
Three consecutive runs from fresh disks at 0c631bb4 with the sharing fixture.
M5 Max, Darwin 27.2.0, 16 KiB host pages, Virtualization.framework without
nesting, Linux 7.3.3 with 4 KiB pages and EL0 cells. Garden A's builder
and the blob store used the regular four vCPU, 2 GiB offscreen runner.
A's local trial and B's cache, check and play VMs used two vCPUs and
512 MiB each. No external provider or network.

## What moved?

| Missing content | Cold | Gain 2 → 3 | Same H, different exporter |
|---|---:|---:|---:|
| Player | 105,480 | 105,480 | 0 |
| Exporter | 104,796 | 104,796 | 104,796 |
| Gain | 63,140 | 63,140 | 0 |
| Tone, reached twice | 63,140 | 0 | 0 |
| Existing v3 listing | 1,280 | 1,280 | 1,280 |
| Total bytes | 337,836 | 274,696 | 106,076 |
| Storage read round trips | 5 | 4 | 2 |

Counts are successful blob bodies from retained storage to the receiver's
operator. Each fit one [BLOB_READ](../../host/macos/cli/source.swift)
response under 2 MiB. The provider had restarted after publication and
A had shut down before each retrieval. The provider also received each
distinct blob once on publication. The table excludes that upload, local
cache writes, connections, CLI framing and the in-process approval.
The latter carries H, entry P, startup type, ISA and runtime, toolchain,
listing digest and four lengths. The fixture fixes the entry name and
recipe. Public Blob IDs follow from SHA-256 and length. Neither an
extra locator per executable nor a search by H was needed.

Changing gain changed 210,276 bytes of caller images in addition to the
63,140-byte leaf. This counts whole executables fetched, including bytes
unchanged within them. Both callers name tone, which moved only once.
In the last column, a structurally equivalent spelling in a second draft
populated A's build cache before staging the original H again. The
worker's persistent type name changed its bytes. H, all four P values,
the root executable, target and toolchain matched. Only the new exporter's
digest in the list and the resulting checksum changed. The receiving
owner required a fresh choice even though the two exports both gave 1320.

## Time to the first note

| Interval (ms) | Run 1 | Run 2 | Run 3 |
|---|---:|---:|---:|
| A stage, cold | 3904 | 3664 | 3879 |
| A local trial to first note, cold | 312 | 199 | 225 |
| B to first note, cold | 1871 | 1081 | 1175 |
| Of which blob reads, cold | 109 | 66 | 65 |
| A stage, incremental | 3284 | 3023 | 3210 |
| A local trial to first note, incremental | 382 | 201 | 211 |
| B to first note, incremental | 1546 | 1113 | 1188 |
| Of which blob reads, incremental | 63 | 50 | 56 |
| B to first note, same source | 1309 | 1025 | 1057 |
| Of which blob reads, same source | 28 | 27 | 29 |

Wall times use the host monotonic clock. On A, stage starts after source
import and hash resolution. It includes the local checked build and slot
write. A's trial time starts with a fresh offline VM. On B, timing starts
with the supplied choice and an available blob store. It includes local
inventory, CLI reads and pushes, pinning, the separate check, moving the
selection and starting a new VM through the first console line reporting
note 440. The read subset sums only the blob CLI calls, including process
startup and verification. Distribution setup, subsequent worker
output and shutdown are outside the first-note interval. The test uses
four VM starts on B per timed installation and one for the local
trial. These times compare the two fixture paths on this Mac. They do
not predict network latency or a resident launcher's cost.

The return transfer stopped after the listing and player. Collection
and another play of the previous selection intervened. Resuming fetched
only exporter and gain, for four reads and 274,696 bytes in total.
Refusing the stale request and the unapproved second build cost zero
storage reads. Injected provider loss and runtime refusal are separate
negative tests, excluded from the table.

# Reopening the approved graph, December 17, 2026

M5 Max, 16 KiB host pages, macOS 27.2, Garden Linux 7.3.3, four vCPUs,
2 GiB RAM, EL0 cells, no nesting. Run on a Mac from the repository root.

```sh
gmake
python3 -B tests/start/retained.py --measure
```

[The fixture](../../tests/start/retained.c) feeds explicit requirements
for [four G entries](../../tests/fixtures/retained.g) to the staging
builder. It stores actual executable bytes and writes trial and current
on fresh 256 MiB disks. The first run is a write-only control with the
same images and pairs and zero v3 padding. The second uses v4. Neither
run receives a compiler endpoint or authentication key. Omit
`--measure` to exercise the ordinary Bedrock without the control.

## Device traffic and storage

The [test link](../../tests/start/retained.mk) counts 4 KiB pages at
`ostore_host_read` and `ostore_host_write` through the end-of-run report.
These are requests to Linux including metadata and cache hits. They
do not measure physical SSD traffic. Each row is one observed run.
Allocation, read amplification and transaction packing vary.

| Operation | Pages read | Pages written | Cold open, ms |
|---|---:|---:|---:|
| Store payloads and stage both choices, v3 control | 543 | 607 | |
| Store payloads and stage both choices, v4 | 543 | 607 | |
| First A start and confirmation, including new cell Spaces | 543 | 192 | 6.20 |
| Delete competing build row and collect | 871 | 6 | |
| Reopen A | 657 | 0 | 3.97 |
| Activate B | 291 | 25 | |
| Start B and confirm, rotating A to previous | 951 | 67 | 10.67 |
| Collect with A only in previous | 876 | 6 | |
| Reopen B | 713 | 0 | 4.88 |
| Missing worker, each of two attempts on a clone | 810 | 25 | |
| Fall back to good B | 843 | 0 | 6.41 |
| Request previous on original disk | 736 | 25 | |
| Start A and confirm | 1,011 | 67 | 5.49 |
| Reopen A | 703 | 0 | 6.01 |

The fixture's clock brackets header verification, four committed binary
reads (272,206 bytes), hashing, the worker observation handle, Bedrock
Image admission and Program selection. It excludes spawning and
confirmation. These are cold VMs on a shared development machine.

The two selections retain 341,504 distinct executable bytes. A second
worker adds 69,298 bytes. Each graph adds eight bytes of masks and
one catalog flag to the counted checksum input. Even the full 16-entry
case fits the 1,280-byte header. Both preparations wrote 2,486,272 bytes.
The v4 disk reported 541 allocated pages after staging including store
overhead and both inline owners. After B's confirmation and collection
it reported 685 pages including the cells' Spaces and the previous
header. The existing three 2 MiB slots and previous index are unchanged.
There was no page saving to pursue with variable-length indexes here.

## What ran

Both siblings call each other and reach a self-referencing worker.
The starter drops its Program before the reports. Before accepting
further messages it checks the sealed backing has a live execution
hold and hashes those exact bytes. The two choices have byte-identical
parents and worker trailers and send identical values.

| Worker | SHA-256 |
|---|---|
| A | `8326c6be992842a610a910d7deb89f25d171498455226c71ae448ee15c26b024` |
| B | `14475c30f387e3d163ce7b706a86dcd2aa3ad05b46e9d25fc48170235a983e2e` |

A fixture-local compiled row named B while A ran. A survived its
deletion, collection, replacement and return. Changing a sibling edge
without updating approval kept every row reachable and stopped boot
before the first cell. An absent B spent both attempts and returned to
good.

For the separate compatibility check, build and keep the owner artifacts
from `81a7dba5`. On an empty disposable profile stage and activate the
packaged Bedrock, init and gateway. Restart management, import
`tests/fixtures/g4` with `src/sys/platform.g`, stage `system.main`, collect
and halt. Boot that disk with the new reader and build port disabled,
first normally and then with `system=<source hash>`. Both runs executed
the archived Bedrock `c7c930658b2ad268234aede771997a2b7881660e83ba086d13a7c21a7066bdbd`.
The v2 gateway answered and the v3 child printed its edition before
root readiness. This preceded switching the production writer.

# 2026-12-17, removing boot publication, NOP and retained boot costs

Apple M5 Max, macOS 27.2 with 16 KiB host pages. Virtualization.framework
with four vCPUs and 2 GiB RAM by default, Garden Linux 7.3.3 with 4 KiB pages, EL0 cells
and no nesting. Other builds and disposable Garden VMs shared the machine.

## Doorbell control

Removing operation 41 changes dispatch and the decision to hand off
a pending range. Build `c79220c0` and `da36f23a` with `gmake`. The
two builds used identical hello binaries. Alternate the following
command between the two build directories, before first, five pairs.

```sh
./run.sh incognito=1 _build/tests/hello.bin
```

Hello times a million synchronous NOPs and a million batched NOPs,
1,000 per doorbell. Times below are ns per operation.

| Build | Synchronous | Median | Batched | Median |
|---|---|---:|---|---:|
| Before | 1112, 1110, 1116, 1111, 1090 | 1111 | 5, 5, 5, 5, 5 | 5 |
| After | 1125, 1112, 1133, 1106, 1102 | 1112 | 5, 5, 6, 5, 5 | 5 |

A setup attempt stopped before launch because the baseline copy lacked
a disk. I added a blank sparse disk and ran all ten boots. The spreads
overlap. Hello does not exercise publication or selection.

## Reopening and sharing

On `da36f23a`, repeat the [retained graph control](retained-boot.md)
with `python3 -B tests/start/retained.py --measure`. Both formats again
read 543 pages and wrote 607 pages to prepare two choices. Each choice
opened 272,318 bytes. The two together kept 341,552 distinct bytes.
After collection, A and B read 657 and 713 pages respectively, wrote
none and took 3.37 and 3.59 ms to open. Returning to A and reopening
after confirmation read 703 pages, wrote none and took 3.36 ms.
Each is one cold VM. The observer hashed the running workers.

| Choice | Worker SHA-256 |
|---|---|
| A | `b2bdbedbd00ca0be6fe8007239a237852948e53c8b343942368f0eecc3a759d5` |
| B | `bd5f0a9e6b81debdaa2e703645c4b6da7355a5ace33c85f3f7faef455590a496` |

Run [Music Box](../../tools/share-study/README.md) with the v4 receiver.
A's builder and the blob store used the default configuration. A's trial
and B's cache, check and play VMs used two vCPUs and 512 MiB each.
One cold retrieval took five reads and 338,796 bytes. Changing Gain took
four reads and 275,656 bytes. With the same source and a different
Exporter build, B fetched just the 1,280-byte header and the 105,292-byte
worker. The test uses an existing boot header as its approved inventory.
The recipient keeps its own label, funding, Spaces and boot state.

# 2026-12-26, record lookups through the archive's own mapping, µs

**A lookup in a mounted archive takes 5 µs, where it took 0.4 to 4.9 ms.**
A project with 500 saves opens in 0.33 s, where it took 2.7 s.

## The cause

Each `recordread` of another key took a new snapshot of the record index, a
block at a time, and dropped it. Bedrock frees a clean block when its last
window goes, so the next lookup read 2 MiB from the store and hashed it
again for each block on its path. The index is a KV that writes changed
pages at its frontier. As it grows, the meta page, the branches and the
leaf of one path come to lie in different blocks.

The filesystem service is slow because its index is large. The test program
here has one archive, no sessions and no other objects, and shows the same
cost once its index is as large. The size of the service, its mapped objects
and its data stacks play no part.

Now the lookup reads the index through the mapping that the archive's one
writer keeps. Its blocks stay resident, and Bedrock can still evict them.

## Lookups

`tests/record-lookup.py`, 64 lookups a sample, records of 300 bytes, keys
spread by SHA-256. Ranges over three rounds, the two builds turn about.

| Records | No such key, before | after | First 8 bytes of a record, before | after |
|---:|---:|---:|---:|---:|
| 64 | 434–486 | 5–10 | 538–591 | 229–379 |
| 128 | 983–1,136 | 5 | 1,096–1,167 | 111–122 |
| 256 | 2,392–2,446 | 5 | 2,346–3,626 | 111–120 |
| 512 | 4,571–4,871 | 5 | 4,832–5,026 | 114–122 |
| 1,024 | 4,529–4,752 | 5 | 4,604–4,850 | 112–120 |

What is left of reading a record is opening the record itself. After a cold
start 256 lookups among 1,024 records loaded 656 blocks before and 138
after, 128 of them the records' own.

## A project's mount and its saves

500 saves of 64 bytes to 32 files through `/apps/fs.g.bin`, each with SYNC.
Then three cold starts a round, timed in the client from its start to its
first session, which the service grants once it has mounted.

| | Before | After |
|---|---:|---:|
| Open, median of nine | 2,689 ms | 325 ms |
| Open, range | 2,638–3,408 ms | 308–344 ms |
| Blocks loaded in that boot | 1,513 | 506 |
| One save, mean of 500, by round | 23.1, 28.2, 21.1 ms | 18.4, 18.9, 16.0 ms |

A service built with a timer around each `recordread` made 2,003 calls in a
mount. They took 2.51–2.61 s of 2.79–2.91 s before and 74–91 ms of 324–389 ms
after, over six opens each.

## Since data stacks belong to live values

On 2026-12-27 the open went back to seconds, from work in the service and
not from lookups. The blocks loaded are still 506. These are three cold
starts of the service at each commit of main, all with this change, on the
same kernel, init and client.

| Service from | Open |
|---|---:|
| `69e108694` | 295–305 ms |
| `d7de50391` | 294–298 ms |
| `fca2cc28c` | 301–307 ms |
| `68cd519ac`, [stacks claimed by live values](live-data-stacks.md) | 4,260–4,384 ms |

Main at `e8ea4ba39` took 5,723–5,908 ms without this change and
4,120–4,174 ms with it. The cause is not yet known.

## Setup and limits

[Garden VM setup](README.md#november-2026-mac-setups) with EL0 cells, 2 GiB
and four vCPUs, on a Mac mini, Apple M4 Pro, macOS 27.0.1, a fresh 256 MiB
unencrypted disk a run. Built from `c2d905eb7` without and with the change.
Other sessions' builds ran throughout, with a one-minute load of 27 to 30 on
14 cores. A round runs the lookup disk and the project disk at once.

`tests/hello` took 1,226, 1,263 and 1,288 ns a sync round trip before and
1,229, 1,233 and 1,257 after, and 6 ns a batched op in all six. Its binary
and Bedrock's are the same bytes in both builds.

A program that keeps records in its default store without `recordmount`
still takes snapshots and pays what it did. The branch study's
[cold reopens](fs-branches.md#cold-reopen) are of such a program, not of
the filesystem service. Not measured: an encrypted mount, the Raspberry Pi 5
and a tree near its limit of 4,096 files.

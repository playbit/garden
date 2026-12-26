# 2026-12-25, immutable batches of twenty small file assignments

For [M12–13](../file_system_plan.md#versioned-directories) the question
was how much of a long history has to be resident, and how much space
the store needs to retain every group. This disposable owner uses the
[inline project change](https://github.com/playbit/garden/pull/798)
at 89fbf0708. It runs in Garden with a private archive on new disks.

## Same history, different publication units

For 1,041 edits, both cases encoded 204,017 bytes. File 100 named Clock
has a 177-byte birth. Each subsequent replacement occupies 196 bytes,
including its 64-byte body, request, scope and one parent. The birth
commits alone. A batch contains 20 consecutive replacements in one
3,920-byte immutable record. Each record waits for synchronous completion.
No client runs during generation. Open the service only after the last
complete record. This models a bulk import with a known end.

| 1,041 assignments | One per record | Twenty per record |
|---|---:|---:|
| Synchronous records | 1,041 | 53 |
| Occupied bytes after shutdown | 22,306,816 | 1,028,096 |
| Generation time, seconds | 16.731 | 0.944 |
| Time per assignment averaged over the run, ms | 16.072 | 0.907 |
| Complete unit p50 / p95 / p99, ms | 15.028 / 21.037 / 37.849 | 18.101 / 26.376 / 27.978 |
| Node and data page bytes per assignment | 399,338 | 1,987 |

The average divides total time by assignment count. A client requiring
durability must wait for its whole unit. Even the 0.907 ms average
does not demonstrate sub-millisecond reads, commits or propagation.
Unit times sum the individual guest intervals for each complete unit
in the last 1,024 edits, including window rebuilds and the final barrier
of each unit. Nearest rank, 1,024 singletons or 51 batches. No waiting
for an interactive author to fill the batch.

## Keep the bytes, bound the projection

One author writes consecutive serials and clocks. The file never moves.
Rebuild every 40 edits from the birth, retained edit 257 and current
assignment. The active table peaks at 43 occupied entries, including
the subsequent tail. The owner still allocates its 1,024-slot table.
The experiment separates the logical serial from the active slot and
maps that slot back to the packed bytes. It uses the ordinary local
publication, resolver, projection and body verification paths with
fixture-specific storage, replay and duplicate lookup.

| Groups retained | Occupied B | Encoded B | New edits | Build ms per new edit | Cold reopen ms |
|---:|---:|---:|---:|---:|---:|
| 1,041 | 1,028,096 | 204,017 | 1,041 | 0.907 | 26.32 |
| 4,101 | 4,321,280 | 803,777 | 3,060 | 1.241 | 381.26 |
| 12,001 | 12,861,440 | 2,352,177 | 7,900 | 1.457 | 1,801.38 |

Reopen includes mounting the private archive and scanning all consecutive
packs. Check the replacement bytes, receipt, scope, file, filesystem,
author, sequence and parent at every position. Rebuild the resident
projection and check it before admission. The scan stops at the first
missing pack and assumes a dense immutable prefix. It cannot detect a
missing suffix. Reopen time still grows with history.

A returning writer based on 309 initially failed admission. Reloading
that assignment alongside 257 and the current tip, then admitting and
committing the concurrent edit took 25.99 ms. A duplicate succeeded
and a changed duplicate conflicted. The old pin, both heads and the
derived revision survived another boot. That reopen took 1,822.85 ms,
including the scan and five resident groups. A separate client read
the selected bytes and mapped the old and competing versions.

## Two VM cuts

On two clones of the 1,041-group image, stop the owner just before
or just after the next full record. Kill the VM process on its marker.
With 19 assignments pending in RAM, recovery selected 1,041. With the
twentieth assigned and the synchronous publication returned, it selected
1,061. Both disks passed store verification before and after reopening.
One trial per position, host still powered. A partially filled batch is
volatile. Never confirm its individual edits as durable.

## Method and limits

M4 Pro, Darwin 27.0.0, 16 KiB host pages, Garden Linux 7.3.3, 4 KiB
guest pages, EL0 without nesting, four vCPUs and 2 GiB. One growth
sequence per configuration on a shared machine under varying build
load, packed first. Time from the guest monotonic clock. Fresh 256 MiB
disks. Occupancy uses 65,536 minus free pages from storeverify, times
4,096. Node and data page bytes use the whole boot's store counters,
including unrelated activity. They measure store work and omit device
write amplification. The last growth phase reached 21,262 such bytes
per edit. Do not extrapolate the first phase's write cost.

To repeat the experiment, use a private test owner on a copy of the
inline tree. Set the record key to SHA-256 of ASCII WEATHPK1 and the
little-endian 64-bit record number starting at one. Record one contains
the birth. For generation g starting at two use record
2 + floor((g − 2) / 20) and offset 196 × ((g − 2) mod 20). Change the
width to one for the control. For the packed case, reboot between
growth targets in the table, then append one competitor as a terminal
record and reboot again. Use the original writer epoch across boots
and request (17, g). Store g and the eight bytes of ASCII retained
at the start of the zero-filled body. Use a distinct writer and
request (17, 999999) for the competitor. Building the regular image
alone does not enable this owner.

The dense chain and terminal competitor are deliberate restrictions.
No general grant changes, live readers during window replacement,
arbitrary old receipt lookup, deletion, pruning or multi-author
checkpoint verifier. Keep the ordinary mount bound. A production
checkpoint needs to authenticate its coverage and retain every
required receipt, branch, offline base, tombstone and alternative.

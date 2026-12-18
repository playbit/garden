# G4 managed child lifetime, 2026-12-17

**One hundred starts of a live revision added no seals or rows.** Bedrock
kept the executable chosen for each worker, even when another selection
on the same receiver used the same code identities and a different worker.

[Milestone 12 toward 13](../project.md#6-milestones-after-m0) ·
[Workloads and optional counters](../../tools/lifetime-study/README.md#managed-spawns) ·
[Prototype control](prepared-lifetime.md)

## Revisions and reuse

A root started by hash decodes program identities (P) from data.
Its first two managed spawns keep an early parent and revision zero
running. It starts each remaining revision, awaits its exit and checks
the return value. It starts revision zero 100 more times and collects.
The parent first starts its worker
**after** collection removes the worker's cache row. It returned 47 in
every trial. No compiler job ran after setup.
The wrong-direction request accounted for one additional Image hit and
no selection. This checks that a correct P cannot override a wrong boot type.

Three boots per row, each from a clone of a halted prepared profile.
Times are ranges of the three medians. The new starts exclude revision
zero. Each boot includes the 100 repeats.

| Revisions | New starts | New, ms | Repeat, µs | Seals and releases | Selections created |
|---:|---:|---:|---:|---:|---:|
| 30 | 29 | 1.11–1.24 | 219–320 | 32 | 31 |
| 40 | 39 | 1.01–1.34 | 249–294 | 42 | 41 |
| 1,000 | 999 | 0.59–0.90 | 173–207 | 1,002 | 1,001 |

Times run from just before G spawn to its return, excluding send and
await. The [original experiment](prepared-lifetime.md) measured 525–1,363 µs
for a repeated launch in the long case. Host load varied, and the boots
were not paired. The counters establish reuse independently of timing.

The three held images cost 327,680 bytes, peaking at 458,752 when a
fourth was live. A selection row and an Image each cost one 441-byte
object charge. Together with its Memory, each of the three retained
executables therefore added 1,323 bytes of object charges. The public
font used the image catalog. No publication copy is needed. Init hands
off the frozen object and skips its payload entirely on a live hit.

Init held 7,243,337 bytes in the two shorter cases both before starting
revision one and after the last repeat. The 1,000-entry driver
needed 65,536 more bytes. Init held 7,308,873 at both checkpoints.
After collection the listing itself added a 1 MiB Memory and one
object. Subtracting the listing, exit freed exactly 327,680 + 9 × 441
bytes in every boot. The two digest indexes use a fixed 2 KiB per
instance. Mapping and cell charges follow ordinary admission.

In the long trials Bedrock spent 22.95–25.12 ms in 1,002 seals and
25.4–28.4 µs in 101 live Image hits **in total**. Selection checks,
lookup and creation together took 316–486 µs per trial. The longest
individual preparation call under the lock took 164 µs. These times
exclude lock acquisition, the init cache lookup and the private reply.
One additional boot without the counters gave medians of 692 µs for
the 999 first starts after zero and 174 µs for 100 repeats. It also
passed the delayed-worker check.

## Overlap, cycles and release

The second workload exercises the staging fixture's recursive worker,
two mutually referring programs and a shared child. A parent starts a
worker by a received P and hands its child's Cell to another owner.
The child can still reach its own worker and refuses the parent's other
dependency. At parent exit Bedrock retained all four immutable rows
and released the two images outside the survivor's reach.

One pending sleeper selection was also live at both checkpoints.
The driver reopened the parent under a second name with the first
child still waiting. Bedrock restored two images, reused two and
reused the same four rows. Both children started the worker twice
after collection, once by received P and once directly. All four
starts returned 47.

| Checkpoint | Images | Rows | Charged backing bytes |
|---|---:|---:|---:|
| Two pending references to one sleeper | 1 | 1 | 65,536 |
| Parent present | 5 | 5 | 458,752 |
| First survivor | 3 | 5 | 262,144 |
| Both survivors and 18 more starts across 17 revisions | 20 | 22 | 2,490,368 |
| Two sleepers started after collection | 20 | 22 | 2,490,368 |
| All owners gone | 0 | 0 | 0 |

The last transition returned 2,517,710 bytes to init's share, including
62 objects. The native caller also dropped 100 requests before receiving,
dropped 100 replies without starting, filled a capability table while a
reply was pending, stopped 100 ready cells and left a Program for exit
cleanup. The full receiver got `SYS_E_FULL` and continued. This run
released all 897 images. The number of seals can vary with the ordering
of abandoned requests.

In that boot 100 native start-and-wait cycles averaged 1,007 µs with
fresh preparation and 936 µs holding one Program. Preparing and
immediately dropping a leaf averaged 279 and 321 µs in two groups of
25. Between those groups, preparing a root with eight unused children
averaged 2,264 and 2,251 µs per preparation in two groups of 25,
reaching nine rows and 655,360 bytes. Eager loading still costs time and
memory on a cold choice. These native times include guest console traffic.

The [Music Box fixture](../../tests/start/programs.c) gives one receiver
two approved tables differing only in the exporter binary digest (B). It hashes
each image and checks that the two exporter trailers agree on P and boot type.
Both workers return 1320. Each one waits after sending the result.
The inspector saw the running-cell holds on the two exporter Memory
objects move from (1, 0) to (1, 1), then to (0, 1) on release and
(0, 2) on a new start from the surviving selection. The two players
held the same backing object. After exit only the fixture's original
Memory handles remained. These are object checks. The
[earlier page check](prepared-lifetime.md) used Linux pagemap.

The [asset case](../../tests/resource-launch.py) stopped the filesystem
while a selected parent waited to launch its worker. The two Images
kept 262,144 backing bytes and one private asset table alive. After
recovery the child read byte 111 from the three-byte blob. Both Images
and both rows were released. Init Memory fell by 327,680 bytes,
including the 65,536-byte asset allocation.

## Scope and environment

The measured path starts with a managed miss and follows its descendants.
Boot publication, direct independent roots and persistent slot encoding
are unchanged. A selection owns charged resident resources until its
last applicable release. Recreating it after all owners leave still
requires preparation.

Measured on `2657549b` with the optional counters, except where noted.
Apple M5 Max, Darwin 27.2, 16 KiB host pages, Linux 7.3.3 with 4 KiB
guest pages on Virtualization.framework, EL0 without nesting.
One uninstrumented Hello before and after measured 2,233 and 1,213 ns
per synchronous NOP. Both measured 6 ns per batched operation and
exited zero.
These are smoke checks under concurrent builds.

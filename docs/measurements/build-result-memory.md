# 2026-12-29, a build's result as one Memory from compiler to init, ms, MiB and bytes

**From the end of the compiler to init having committed Home takes 5.1 ms
instead of 6.7, and init holds 1 MiB less for the whole boot.** `garden src build` itself
did not measurably change: compiling takes seconds. Before, Source copied the
compiler's Memory, then passed it to init a megabyte at a time through a
buffer they shared. After, Source and init read that Memory where it is.

## Setup

"Before" is `d0d845d72`, the compiler as a program. "After" has two changes:
Source [reads the result in place](compiler-result.md), and init gets the same
Memory. Mac mini (M4 Pro, 14 cores, 48 GB, 16 KiB pages), EL0, Linux 7.3.3
with 4 KiB pages, no nesting, network or GPU, and the VM's default CPUs and
memory. Other work ran on the Mac. The trees took turns and swapped which
went first. The first round of each series is not counted.

## Work for one build

For a binary of *n* bytes that is *p* megabytes, rounded up:

| Until init has committed it | Before | After |
|---|---:|---:|
| Copies of the binary | 3 | 1 |
| SHA-256 passes | 3 | 2 |
| Messages between Source and init for the result | 1 + 2*p* | 1 |
| Memory both hold for the whole boot | 1 MiB | 0 |

Init still hashes the bytes it commits. A first launch then reads them back
from the store, and Bedrock hashes them once more, as before.

A pool hit that is exported was copied into a new object for each request.
Now Source gets a handle to the pool's frozen object, so it copies nothing.
For Home that object was a charge of 4 MiB while the client read it.

## The step that changed

From Source seeing that the compiler has ended to init having committed the
binary, medians of eight rounds, seven for Home, at a load average of 6 to 13.
The last column is the median paired difference and its range.

| Program, bytes | Before | After | Difference |
|---|---:|---:|---:|
| One line, 62,220 | 0.48 | 0.42 | −0.06 (−0.10 to 0.49) |
| Clicker, 126,820 | 0.63 | 0.57 | −0.04 (−0.17 to 0.86) |
| The compiler, 2,159,284 | 6.09 | 4.67 | −1.46 (−5.98 to 1.08) |
| Home, 2,428,188 | 6.66 | 5.11 | −1.76 (−2.38 to −1.32) |

For Home 1.4 ms of the 1.8 are gone before Source has checked the result,
which is the first change. The second removes init's 1 MiB, the piece loop
and the copy for an exported hit.

## Whole builds

That series had the new version 13 to 55 ms slower from the command line,
even for cache hits. A second one added a copy of the old tree in another
folder as a control, on a busier Mac with a load average of 156 halfway.
Medians of eight paired differences, in ms:

| `garden src build` | Old copy − old | New − mean of the two old |
|---|---:|---:|
| One line, miss | −11 (−115 to 228) | −74 (−167 to 249) |
| Clicker, miss | 18 (−59 to 398) | −55 (−326 to 170) |
| Home, miss | 300 (−981 to 867) | −20 (−1,314 to 1,735) |
| One line, hit | 24 (−54 to 108) | −13 (−89 to 54) |
| Home, hit | 20 (−47 to 235) | −14 (−153 to 70) |

The control moves as much as the change does, so neither series shows a
difference in whole builds.

## Memory

| MiB charged at rest | Before | After |
|---|---:|---:|
| Init, after boot and an import | 10.5 | 9.5 |
| Init, after a hit on Home | 14.5 | 13.5 |
| Source, after an import | 260.0 | 260.0 |

The highest resident memory of Source during a Home build was 167.6 MiB
before and 166.7 after, medians of three. The compiler's was 118.3 and 118.2.

The compiler's output is 4 MiB whatever it holds, charged to the share the
compiler ran in. It used to go once Source had copied it. Now it stays until
init has committed, about 4 ms later for Home. For an explicit build it stays
until the gateway has taken the last bytes. No new root starts in that slot
before then.

Mappings are never reused in a cell. Init had none for a build. It now uses
6 MiB of its 256 GiB of window addresses for each, room for about 43,000
builds in one boot. Source already used as much for a build, and uses more
for each exported hit, so it runs out first, as before.

## A result used once and discarded

A program of Home's size, whose start also prepares six programs that it can
start, was built, run in two cells, unpinned and collected while they ran.
Three such cycles in one boot, on the merge with `b75e0276c`, gave the same
numbers:

| | Init, MiB charged | Binaries collected |
|---|---:|---:|
| Before | 10.5 | |
| One cell runs, then two | 17.0 | |
| Both unpinned, then one stopped | 17.0 | 0 |
| Both stopped | 14.5 | 7 |
| 16 other programs started since | 11.5 | |

The last stop released the six prepared programs. The 4 MiB that stay are the
binary in init's pool, which the 16 others evicted. Each cycle compiled all
seven again. The Spaces in the store and the handles of Source and init were
the same after each.

## A client that does not read

Source serves one request at a time, so a stalled client holds one result
or one pool object. A test version of Source kept the handle of a hit on
purpose while 24 programs were built and then all read as hits:

| | Handles init's pool gave out | Init, MiB charged |
|---|---:|---:|
| Before the builds | 1 | 9.5 |
| After 24 builds | 1 | 9.5 |
| After 24 hits, the pool full at 16 | 1 | 10.5 |
| Handle dropped, 20 more hits | 0 | 10.5 |

The kept object was never evicted, others were. An exported build does not
use the pool.
Only a Source that kept all 16 objects made the next hit fail, with
`SYS_E_FULL`, and hits worked again once it dropped them.

Two more faults were tried the same way. Init gave up on a result after
50 ms: Source's late reply was refused, neither side kept a handle and the
next build worked. Source sent a Memory it could still write: init refused it.

## Repeat

[The job test](../../tests/compiler/jobs.py) checks what jobs leave behind,
including builds whose client is killed. The timings and faults came from
private patches to Source and init.

# 2026-12-17, installed Bedrock and a selected G root, store I/O

[Reproduce the G4 study and read the proposed sequence](../../tools/foundation-study/README.md).
One metered control and a final pair of compatible prototype builds at
1649da74. Mac M5 Max, Darwin 27.2.0, 16 KiB host pages, Virtualization.framework
without nesting, Garden Linux 7.3.3. Each offline launch used one vCPU,
256 MiB RAM and the same 512 MiB disposable store for both prototype images.
The control had its own fresh 512 MiB store. These are I/O samples, with
no elapsed-time claim.

## Which executable reached readiness?

The control reproduces the problem. With the compiler disconnected, the
ordinary loader started as `177f8e0f`, found a different Bedrock in the
v3 slot, executed it and reached readiness as `d6b8732a`. Checking the
first boot line alone would have credited the wrong foundation.

In both designs the meter watches the trusted init cell's own readiness
line. At that point Bedrock opens the file named by its current AT_EXECFN
and hashes it again. The harness requires exactly one such digest matching
the expected ELF, the selected root and a successful child reply. The
prototype also checks the exact launch binding and verifies the installed
init object against the archive manifest before starting it. This is local
instrumentation. The console is unsuitable for authenticated firmware
confirmation.

| SHA-256 prefix | Foundation A | Foundation B |
|---|---|---|
| Bedrock measured at readiness | `0f73c40aafefa024` | `33f90cbba77c60b7` |
| Installed C init | `6ce9987c91ef6b9e` | `6ce9987c91ef6b9e` |
| Native Source | `76b96fed67741f50` | `76b96fed67741f50` |
| First G root source | `686e134e60cd8559` | `686e134e60cd8559` |
| Root code | `d9c4daae40d137a7` | `d9c4daae40d137a7` |
| Executable | `bf097326db9fa1d6` | `bf097326db9fa1d6` |
| Prepared binding | `3289fe8dafe9eea8` | `058612d285824b02` |
| Desktop graph source | `36fb15d3ad300a7a` | `36fb15d3ad300a7a` |

B was recompiled with 32 KiB reads for its self-hash in place of 64 KiB,
the same size ceiling and a distinct diagnostic. The kernel, SDK, runtime,
init and Source stayed fixed. Changing the declaration check in Source
itself changed its native digest between control and prototype. The
experiment retains that dependency, so a Source change can still change
desktop identity. Graph source hashes come from `garden src hash` or
`lang graph … hash`. The first output of plain `lang hash` is a text hash.

## Store cost

The [meter](../../tools/foundation-study/meter.py) counts calls to
`ostore_host_read` and requested bytes at the Linux block device interface
for the whole guest. This includes store opening, tree metadata and
executable reads. Linux caching, physical device traffic, the initramfs
and reading the running file are outside these counters. Each restart
resets them. [report.py](../../tools/foundation-study/report.py) sums the
two lives for return, ending at readiness before shutdown housekeeping.

| Operation | Current slots | Installed init |
|---|---:|---:|
| Cold first confirmed start, requests / bytes read | 38 / 2,433,024 | 30 / 638,976 |
| Cold confirmed start after collection, requests / bytes read | 40 / 2,494,464 | 33 / 671,744 |
| Both confirmed starts, bytes written through ready | 0 | 0 |
| Second selection, bytes written | 102,400 | 61,440 |
| Count before second launch, bytes written | 102,400 | 61,440 |
| Confirm second launch, bytes written | 196,608 | 86,016 |
| Return after collection, requests / bytes read | 143 / 8,232,960 | 122 / 3,772,416 |
| Return including count and confirmation, bytes written | 380,928 | 184,320 |
| Reverse return, requests / bytes read | 144 / 8,282,112 | 123 / 3,731,456 |
| Reverse return, bytes written | 380,928 | 184,320 |
| Whole store in use at open after collection | 4,440,064 | 1,900,544 |
| Listed cache payload after collection | 2,003,924 | 1,429,940 |
| Minimal offline archive | 409,600 | 565,760 |

The second selection is the last synchronous commit of the setup
ACTIVATE before restart, excluding preparation. It also validates the
target in the prototype. Count and confirmation are successive flush
deltas in the new life. A return isolates the previous-build choice
without a gateway. The extra validation reads the target before restart
and again at launch. A smaller selection still writes a page, trees
and flush metadata. Existing live CHOOSE already edits a header only.
These measurements do not estimate a 2 MiB device write per choice.

A fresh export repeated the cold start after collection at 40 reads
and 2,486,272 bytes for the control and 33 reads and 667,648 bytes for
the prototype. The activation, attempt and confirmation flush sizes
matched the table. The meter counted 40,960 additional bytes between the
prototype confirmation flush and observing the readiness line. The
report counts this interval separately. Request totals through readiness
can vary with store layout and when the console drains.

Store usage is total pages less free pages at the next open, times 4,096.
It includes graph, cache, indexes and allocator state. Both runs had
second confirmed, first previous, pending prepared and an unsuccessful
attempt to prepare a different native content leaf. The 2,539,520-byte
difference includes effects of collection and differing graph contents.
The 573,984 fewer listed cache bytes equal one 405,568-byte Bedrock and
one 168,416-byte init. In addition the original three logical 2 MiB blocks
each held those two binaries and a header. The previous entry held a
33-byte key and 1,280-byte value. Sparse pages make the six MiB logical
extent a poor measure of retained storage.

One new sparse block holds a 10,656-byte directory. Each of two foundations
has a 208-byte mutable record and room for four 1,280-byte manifests.
Programs, Source and assets live in their existing private Spaces. After
both owners had used the disk, B's sweep removed two abandoned binaries,
left 10 listed binaries totaling 1,565,406 bytes and retained A's choice,
previous and pending candidate. At B's fallback the store used 539 pages
(2,207,744 bytes). Each offline archive grew by 156,160 bytes to carry
the bootstrap and manifest. A real installation retaining two foundations
also pays for its two boot images.

## Failure and return

- The headless root checked the retained 78,776-byte font and a native
  Source reference, then awaited 7 from its child before signaling.
  The offline archives omitted the compiler, network setup, gateway,
  Source executable and system asset bundle. Preparing an incorrect
  Source digest failed and left the choices unchanged. Substituting
  hello for the installed first cell in B's archive without changing
  the manifest stopped boot before hello ran, even with no build port.
- A confirmed the first build, then the second, and prepared a third.
  After collection A returned to first, ran the third explicitly without
  promotion, restarted first and returned to second. B started empty
  and independently confirmed first. The two images alternated on one
  disk. Each selected its own binding.
- B's failing entry reached its child and faulted before readiness on
  attempts 1 and 2. A booted second between attempts. B then booted its
  confirmed first build with the exhausted count intact. A's pending
  build still ran offline and A returned both ways around another B boot.
- The offscreen installed desktop exercised Source, gateway, clipboard
  and vault, conditional staging and choice, a personal revision and
  a newer draft. Replacing candidate X with Y and staging X again
  invalidated the original approval even though X's binding matched.
  The editor and checkout retained their existing data identities.
  The known distinction between checkout and installed Home data remains.
- A copied control disk booted its v3 root through the original reader,
  ran a v2 packaged trial and returned to the previous v3 build offline.
  The experimental reader refused the three-block disk and the disk's
  SHA-256 remained unchanged. No migration or mixed-generation collection
  was attempted. The original checkout and export both built with
  warnings as errors and ran guest hello through exit 0.

## Complexity that remains

The source transformation counts removed and added lines against the
metered control, excluding the desktop test and study harness. It removes
1,013 and adds 351, a net reduction of 662. Bedrock boot.c accounts for
438 fewer lines, and init.c for 181. The metered ELF shrank by 9,160 bytes
and init by 3,528. No production code was deleted. These savings include
dropping support for packaged slot launches in the export. Production
must carry the original reader while it serves existing installations.

The first cell still implements preparation, asset verification, private
build admission, service routing, collection, rollback and supervision.
The experiment retains the 16-pair limit and gateway header views. It
shares a single corruption domain and conservatively retains build rows.
Two owners are a test bound. No foundation retirement, mixed SDKs,
migration, sudden power loss, injected full disk, hung root, firmware
watchdog, Pi or web startup was qualified. A bad record can stop both
owners. Recovery before init runs must stay outside this directory.

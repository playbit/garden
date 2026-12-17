# 2026-12-17, keeping the checked opening function through launch

G4, milestones 12 and 13. [Experiment](../../tools/checked-launch/README.md)
on 0c631bb4, Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages,
Virtualization.framework without nesting, four vCPUs, 2 GiB, Linux
7.3.3, 4 KiB guest pages, EL0 cells. Each Home had its own 1 GiB disk,
service=0, network=0 and no executable preloads on measured boots.
Only the volume seeding fixture supplied the volume program.

**Keep the checked source association with the pin.** At retention,
Source already has the checked root, resolved argument and asset
inventory. Use that model for preparation before borrowing the workspace
for something else. A second Home cache is unnecessary.

## Three ways to the same admission

```mermaid
flowchart TD
  H[Home selects a file revision and entry H] --> S[Check caller, live pin and expected declaration D]
  S -->|Already admitted for this target| G
  S -->|Ordinary preparation| T{Authenticated row for P and T?}
  T -->|Miss| C[Compile the selected root and commit the result]
  C -->|Committed metadata| A
  T -->|Hit| A
  S -->|Exact choice supplied| E{Local approval matches this result?}
  E -->|Yes| A[Verify B and publish against expected P and boot type]
  E -->|No| X[Refuse, preserve current view]
  A -->|Missing or incompatible| X
  A -->|Held| G[Fresh file grant and ordinary typed spawn]
```

The small [probe](../../tools/checked-launch/probe.g) checks the received
file, entry and revision and deliberately returns Denied. This makes
a successful start distinguishable from refusal before a grant.
The same 83,188-byte program ran through all three routes.

| Opening the probe | Full probe walks during open | Compiler jobs | Result |
|---|---:|---:|---|
| Local miss on the donor | 1 | 1 | Committed result |
| Donor after offline restart | 0 | 0 | Authenticated local hit |
| Fresh recipient, decision only | 0 | 0 | Missing bytes, no child |
| Same code and declaration, comment changed H | 0 | 0 | No matching approval |
| Same layout and code, different declaration | 0 | 0 | Declaration refused |
| Exact approved result and pushed bytes | 0 | 0 | Started and checked file |
| Recipient repeats | 0 | 0 | Held publication |
| Ordinary recipient export of that H | 2 | 1 | Independently reproduced B |

The recipient used a new volatile key. The donor had stopped. Source
was retained and verified independently on each disk. There was a local
compiler for the volume and the export control. The experiment skips
compilation for the selected entry. Compiler-free boot remains untested.

## What evidence was sufficient?

* **Bytes.** B is the payload hash. PUSH verified and stored the bytes.
  In the earlier two-instance Sketch control, pushing 492,196 identical
  bytes still left a 10.17 s checked export with one compiler job. The
  next export took 106 ms with no job. Neither proved which source
  revision the sender had selected.
* **Result.** The restricted study uses an aarch64 G leaf, the default
  recipe and runtime, zero dependency edges and no special foundation
  requirement. Under that domain the result ID is SHA-256 over the
  domain string and six fixed-width digests in order. H is the entry
  source, D the named argument declaration, P the code, A the structural
  boot type, T the Source and SDK toolchain, and B the payload. B covers
  the runtime digest in the executable header. The argument's resolved
  token and full name still have to match the caller's request.
* **Local decision.** The receiver already knows H, D, P and A from its
  own verified selection and T from the active target. Given B, one
  locally trusted 32-byte result ID sufficed in this fixture. The owner
  chose it out of band. A sender supplying that same digest alongside
  the binary would provide no independent evidence. The
  [approval fixture](../../tools/checked-launch/approve.py) trusts only
  the controlled donor run and compiles the decision into the test init.
  The logs are measurements, never a proposed credential.

This is a sufficient bound for this case. No portable certificate,
shared cache key or global lookup was needed. If a recipient already
holds an authenticated exact choice, carry that reference. Otherwise
require evidence for the same statement from a builder authorized for
that job. A general result must also bind its target, recipe, foundation
requirements, runtime and complete selection of child builds and content.
The fixture rejects Sketch as a leaf. Its code edge 09beae47 names no
exact child bytes. This study makes no choice of storage, transfer,
signature format or reference lifetime.

The caller still needs permission to start. The recipient takes no
writer identity, boot choice, grants or data names from the result.
A missing exact choice fails even if a compatible local build is
available. The separate ordinary export shows that an approved
association never minted a general authenticated cache row. After that
export, the same-code revision was still refused for the exact request.

## Sketch measurements

Pairs overlapped on one host. Times vary with compiler load. The
endpoint is Home's first scene message, excluding driver polling.
Warm values are medians and ranges over five closes and reopens.
The volume timer includes polling for its actual named child.
Worker times overlap launch times. Count rows give Sketch closure
walks / probe walks / code searches / compiler jobs per opening.
Explicit collector reads and the preceding boot are separate.

| Request or interval | Persistent before | Persistent checked | Volatile before | Volatile checked |
|---|---:|---:|---:|---:|
| Cold to volume, s | 42.19 | 42.63 | 41.10 | 41.24 |
| Cold volume worker, s | 40.80 | 41.24 | 39.62 | 39.60 |
| Cold Sketch worker, s | 12.74 | 12.38 | 13.91 | 13.78 |
| Cold Sketch to first scene, ms | 13,141.22 | 12,570.12 | 14,399.76 | 14,021.15 |
| Restart to volume, s | 0.63 | 0.67 | 36.67 | 36.80 |
| Restart volume worker, s | 0.00 | 0.00 | 35.32 | 35.40 |
| Restart Sketch worker, s | 0.00 | 0.00 | 11.97 | 11.88 |
| Restart Sketch to first scene, ms | 72.27 | 26.43 | 12,199.67 | 12,038.20 |
| Warm source request, ms | 43.59 (42.81–44.48) | 0.37 (0.28–0.54) | 45.02 (43.61–47.39) | 0.38 (0.33–0.52) |
| Warm spawn, ms | 3.66 (3.31–3.88) | 3.15 (3.13–3.56) | 3.50 (3.25–3.91) | 3.45 (3.08–4.03) |
| Warm to first scene, ms | 62.58 (57.37–65.76) | 13.16 (12.04–14.27) | 61.71 (58.09–65.49) | 14.02 (13.27–14.69) |
| After main moved, ms | 61.86 | 13.46 | 60.58 | 47.93 |
| Comment only, ms | 63.14 | 13.71 | 64.24 | 13.32 |
| Changed dependency, ms | 12,124.72 | 11,663.83 | 12,183.85 | 12,082.22 |
| Create counts | 5 / 4 / 3 / 1 | 1 / 2 / 0 / 1 | 5 / 4 / 3 / 1 | 1 / 2 / 0 / 1 |
| Each warm reopen counts | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 |
| Restart open counts | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 | 2 / 2 / 3 / 1 | 1 / 0 / 0 / 1 |
| After main moved counts | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 |
| Comment only counts | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 | 1 / 0 / 0 / 0 | 0 / 0 / 0 / 0 |
| Changed dependency counts | 3 / 2 / 4 / 1 | 1 / 0 / 0 / 1 | 3 / 2 / 4 / 1 | 1 / 0 / 0 / 1 |
| Collection gap counts | 2 / 2 / 3 / 1 | 0 / 0 / 0 / 0 | 2 / 2 / 3 / 1 | 1 / 0 / 0 / 1 |

The [earlier baseline](retained-launch.md) took 60.60 and 59.69 ms
warm. On ce071c76 a first prototype that deferred compilation until
after file creation took 11.71 and 14.07 ms, with two cold Sketch walks.
The new experiment uses the checked model immediately. Cold creation
now walks the 1,602-object, 552,024-byte entry once. It also moves
compilation failure ahead of file creation. Keep two walks if saving
before a failed build is required. The compiler still canonicalizes and
checks emitted input and verifies P and T.

* Creation skips a second asset walk for the selected H, the duplicate
  pre-create and open queries, and the search through unrelated pins.
  The baseline miss hashed 14 candidates in the matching unit alone.
  The two remaining probe walks maintain asset holds. A successful
  build passes committed metadata directly to admission without reading
  the cache row again.
* Reopening queries the live pin and expected declaration. There is no
  graph walk, init cache lookup, publication or compiler job. Each open
  uses a new owner and grant. The saved 512 × 512 canvas matched byte
  for byte across reopen, moving main and reboot.
* Restart still reads the run pin for recovery and checks Sketch while
  restoring asset holds. On a volatile key the separate volume also
  searches the pins and main. Its P-only path remains necessary.
  A persistent key authenticates the local row after Source recreates
  the association. The local row alone makes no claim about H.
* A comment changed H d1005972 to 72933239 and kept D ab92698d,
  P 141cd983 and B b9330b75. Each extra H was verified separately in
  setup, including the ordinary asset refresh. The dependency edit
  changed P to ba0c0ba0 and B to d4c9965e and showed Sketch 2.
  The selected file still opened its own H after another ref change
  to Sketch 3 between preparation and spawn.
* Both collectors ran in a 4.5 s pause before granting access. Source
  marked three roots. The persistent baseline lost its cached Sketch
  and compiled again. Checked preparation had already published the
  immutable bytes. Neither key policy needed another job after the
  pause. Dropping the pin during a delayed checked open refused at
  revalidation. The previous scene and pixels survived the drop,
  the incompatible declaration and the valid probe's refusal.

## What to keep

Share the existing declaration check between pinned HASH and preparation.
Keep one bounded result per live selection. The prototype uses six
32-byte values for each of 16 pins, 3,072 bytes of transient state.
Production can associate those facts directly with a pin and hold an
admitted reference for the matching target generation. Remove the
side table, private test envelope and creation-only round trip.
Preserve P-only discovery for callers without a selected H.

The hold here is today's boot-wide immutable catalogue. Publication
is globally visible, takes one of 32 slots and cannot release an
abandoned choice before reboot. This experiment assumes one binding
per P for that boot. A production reference must handle competing
selections and abandonment. The delayed caller rechecks before use.
This provides no atomic revocation between independent calls.

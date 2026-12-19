# M4 scene compatibility and retained drawings, 18 December 2026

**Keep every existing operation. Ask for the minimum additional
capability once, in INFO.** Use zero for the current scene, including
single outlines, and one for indexed collections. Keep the 40-byte
kind 4 state body and its image source semantics. Shrink storage
independently. Defer a shorter state record until an application
demonstrates a need for it.

This follows [#515](https://github.com/playbit/garden/pull/515) and
tests the [revised M4 plan](https://github.com/playbit/garden/blob/cde90c6c2/docs/m4.md#opening-a-connection)
and [retained program criterion](https://github.com/playbit/garden/blob/cde90c6c2/docs/source_plan.md#acceptance).
The [prototype](../../tools/scene-compat/) builds private trees at
`d7e5ef7cc` with the collection sources from
[#526](https://github.com/playbit/garden/pull/526) at `8038a50fe` (the same five files as `0f2cff9c7`).
It changes no production source, saved file format, launch ABI or artwork.

## Where to check

```mermaid
sequenceDiagram
    participant V as View or independent client
    participant H as Host
    V->>H: RING with shared memory
    V->>H: INFO requiring level 1
    alt Original host
        H-->>V: Ordinary INFO
        V->>V: Report incompatible display and stop
    else Checked host below level 1
        H-->>V: Refused
    else Host supports collections
        H-->>V: Supported with size and period
        V->>H: Full ring of boxes and PRESENT
        H-->>V: FRAME with tail
        V->>H: Two shapes, select index 1 and PRESENT
    end
```

The [patch](../../tools/scene-compat/level.patch) puts the requirement
in the existing `Up.cell` of INFO. A writer that **might** use an
extension, even much later, must get the distinct `MsgSupported` tag
(17 in this build) before sending any resource or publishing a single
record. Use a fresh connection with one outstanding initial request.
An ordinary reply, including a resize, can never confirm an extension.
Zero retains the original bytes in both directions. A host compares
once and retains no level. No registry, program metadata, OpenFile
change, extra round trip or per-record choice of protocol is needed.
Keep validating every resource and record. The check coordinates
cooperating peers and provides no transaction guarantee for arbitrary
streams. A client that starts at zero cannot upgrade in mid-scene.

The writer chooses the level in G. The existing kit entry stays at
zero. The supplied-window experiment returns no window on mismatch,
allowing the owner to handle it. Local Home and its kit share an
implementation and apply descriptions directly. No check is needed
between them.

## Crossed binaries

Each row ran via `garden load … client` after boot on each of three
hosts, with slot reuse. The zero-only control has the new opening
code and the old operations. Level 1 includes the revised collection
reader. Level 2 is an unsupported request. All three hosts keep
kind 4 and its existing interpretation.

| Independent writer | Original | Zero only | Level 1 |
|---|---|---|---|
| Retained original | Frame | Frame | Frame |
| Recompiled original pin | Frame | Frame | Frame |
| New, zero required | Frame | Frame | Frame |
| Requires indexed outlines | Stop | Stop | Frame |
| Requires level 2 | Stop | Stop | Stop |
| Original native badring, skips INFO | Frame | Frame | Frame |

All 18 outcomes matched. Nine boot pairs of levels 0–2 and the same
three hosts agreed. The [supplied kit window](../../tools/scene-compat/supplied.g)
required level 1 on each host. It returned incompatibility before
its first frame on the first two and received a frame on the third.
The native fixture showed its rectangle and then got the expected
drop on deliberately corrupting its ring. Native scenebench exercised
the ordinary size request.

- **Stop** means a zero ring head and no resource or PRESENT sent.
  The original host ignored the minimum and replied normally.
  The checked host explicitly refused. The writer detected both.
- **Frame** required the expected consumed tail. The ordinary G
  writer sent one singleton (first word 14,339), a box, a transparent
  press and an outline, 480 ring bytes. The [extension writer](../../tools/scene-compat/indexed.g)
  first filled the ring with 5,040 puts and waited for a frame. Only
  then did it send the two-drawing resource (first word 3), use
  index 1 and check the final tail, 1,048,992. A late refusal would already have applied
  the first frame. The tail proves consumption. This test does not
  compare the shapes pixel by pixel.

## Attachment and layout

**On the original standalone host, attachment alone can resize a
neighbour.** With one live box, a second BootClient changed the first
tile from 1,280 to 640 before RING. By the time the writer can ask for
INFO, [init](../../apps/init.c) has already told the host to attach
it. There is no message a new writer can send to undo that layout
decision. Independent starts requiring an undisturbed display must
target a host known to defer layout. Matched old systems still work
offline.

The small change is to reserve the slot, generation, channel and
forwarder immediately. Keep counting the attachment for capacity and
shutdown. Exclude it from tile count, rank, CELL lookup and the visible
snapshot until a supported INFO or the first ring-backed PRESENT.
Remember a pending Home designation so it cannot hide other clients
early. Both flags fit in the current client. No protocol level survives
the reply. Delaying all admission until PRESENT would leave an INFO
caller waiting for the size it needs to produce its first frame.

```mermaid
stateDiagram-v2
    [*] --> Pending: BootClient
    Pending --> Pending: RING
    Pending --> Dropped: Unsupported INFO
    Pending --> Participating: Accepted INFO
    Pending --> Participating: First PRESENT with ring
    Participating --> Participating: Ordinary resize
    Dropped --> [*]: Gone
    Participating --> [*]: Gone
    Pending --> [*]: Gone
```

The [opening test](../../tools/scene-compat/open.g) queued a valid box
and PRESENT behind a refused INFO. The host discarded that generation's
messages. No new node, resource or tail appeared. The existing tile kept
its width and node lifetime. On success, both clients got width 640.
After a display resize to 1,000, a pick at (510, 10) reached the new
tile. A size-only request without a ring got ordinary INFO. A writer
that sent only RING remained outside layout until it presented. Its
first reply was FRAME, and a pick at (760, 10) reached it. The first
client received ordinary resizes in order, 640, 500, 333, 250.

This gates connection compatibility. A zero-level or INFO-less
client can still submit malformed operations. Validation and the
existing refusal rules remain in force. The first ring-backed PRESENT
admits a legacy client before draining its records.

## Showing a replacement

**A displayed snapshot can establish placement and identity. It
cannot identify the end of the writer's description.** Keep this
decision in the display owner, separate from INFO.

The [replacement fixture](../../tools/scene-compat/replace.g) ran on
the Garden image with real ring writes, drain, embedding, composition,
FRAME delivery and picking. It simulated the display completion at
[the point where the desktop advances the visible snapshot](../../src/sys/desktop.g).
The display tick and composition id were deliberately different. It
used a single input box under a Home CELL, with the old client still
alive. These are controlled host snapshots, not GPU pixel tests.

| Evidence | Counterexample or result |
|---|---|
| A FRAME arrived | Hidden client got one after 5,040 puts, tail 1,048,320 |
| Visible, receives input | Deliberately showing that partial flush made it hittable before the final put |
| Final tail consumed | Hidden client got another FRAME at 1,048,720 including wrap padding |
| Snapshot says showing | A mounted CELL at x = 1,400 on a 1,280-wide screen had no visible content |
| New frame composed | Input still hit the old client until the displayed snapshot changed |
| Intended view displayed | Visible box and input moved to the new client, with no new ACK owed |
| Stale candidate | Wrong mount lifetime or a reused client generation failed the check |

```mermaid
sequenceDiagram
    participant O as Owner
    participant V as Candidate
    participant D as Display
    O->>V: Fresh connection and subscription
    V->>O: Complete publication through tail T
    O->>D: Compose intended CELL with candidate
    Note over O,D: Input still follows the previous shown snapshot
    D-->>O: Frame shown
    O->>O: Check generation, placement and tail T
    O->>O: Retire old view only on success
```

The smallest missing fact is a successful first description boundary.
[The kit](../../src/std/ui.g) can flush and wait for FRAME in the
middle of a description. The test supplied the final head explicitly,
kept the candidate still, and checked the snapshot tail for equality.
A refused record can also advance the tail. Require successful
application through that boundary, including resources. A reader
cannot infer success from the cursor alone. For a cooperating candidate,
report the complete submission through the session and track refusals
while staging. If that information is unavailable, keep the old view.

Do not wait for visibility while keeping the candidate hidden. A hidden
client's later presents may not schedule a draw. Allow any required
flushes to progress, stage the complete candidate in the intended CELL
and inspect the actual displayed snapshot. Use its generation, drawn
rows, mount identity and clip. Inspection may append hidden rows after
the drawn prefix. The one-box input check is specific to this fixture.
A general view can contain many rows or no input. A nonempty clip
alone cannot prove a pixel survived occlusion.

Keep the old client available on shortage, refusal or failure. Switch
input with the displayed snapshot, then retire the old scene. This
experiment isolates the evidence needed for
[live replacement](https://github.com/playbit/garden/blob/cde90c6c2/docs/system.md#replace-a-view).
It does not implement a session signal, hidden flush scheduling,
rollback of an in-flight frame or a full Sketch handover.

## Retained programs

I saved a source graph, moved main to compact ink, exported the
original commit by hash and rebuilt the opener, named view and probe.
All three matched their retained binaries byte for byte. The original
opener (`789c5c5a03b2…` SHA-256) and standalone compositor also
matched the normal build. A rebuild of pinned source retains its
writer.

On a private 1 GiB disk I used the [drawing test](../../tests/home-drawings.py)
to save a five-point stroke in Pine. With networking and the build
port off, I supplied the pinned opener and view binaries explicitly.
Both the retained pair and its rebuild reopened Pine offline on the
original system and the level 1 Home. Each on level 1 showed and
cleared the palette hover three times. The 512 × 512 canvas hash
stayed `d2f7662b5b5c…`. An [audit](../../tools/scene-compat/audit.g)
compared file identity, revision digest, saved entry and all 84 bytes
of each test file before and after. All three matched. This isolates
display compatibility from finding or compiling a missing closure.

I also started an independent level 1 client on the original Home
while Pine was open, and a client requiring level 2 on the level 1 Home
with the retained and rebuilt views. Both stopped before publication. The working canvas
kept cell 2147483648, origin (74, 125) and the same pixel hash.
Three more hover cycles worked in each case. The subsequent file
audit matched. The embedded view here has no standalone tile.

Separately, the original Gallery on the level 1 compositor passed
four repeated hover and press cycles. In the 16 × 16 image at
(202, 76) the RGB range went from grey 2–221 on hover to 0–253
on press, with a light mark on black. Preserving the raster crop
operation is necessary even after new kits change their artwork.

## Rejected alternative, exact formats

Before [#525](https://github.com/playbit/garden/pull/525) preserved
singleton bytes, I tested an incompatible singleton starting with 2
and a colour-only reader. Both the original kit and a simple native
client begin with the same unmarked RING. Rejecting all unmarked
writers breaks usable clients. Accepting them all while deleting
old operations permits failures after earlier mutations.

The [comparison patch](../../tools/scene-compat/admission.patch)
stamped RING, required a distinct full-writer reply, and added a
format word to OpenFile. This deliberately changes the argument
declaration for the experiment. The additive design keeps RING and OpenFile unchanged.
The [negative test](../../tools/scene-compat/admission.g)
also tried a valid ring and PRESENT after a failed admission.
No refused client advanced the tail or changed the existing tile.

Numbers below are consumed ring bytes. Each G pair ran twice, once as a boot client and once through
`garden load … client` on an already running compositor. The latter
reused slots after disconnects. “Gate” uses the new check with both
old payloads and deliberately rejects unmarked peers as a control.
“Both” combines the two independent experimental changes. No host
chooses a decoder based on the writer.

| Writer ↓ / host → | Legacy | Gate | Directory | Compact | Both |
|---|---|---|---|---|---|
| Legacy probe | 480 | Refused | Refused | Refused | Refused |
| Rebuilt legacy probe | 480 | Refused | Refused | Refused | Refused |
| Gate | Refused | 480 | Refused | Refused | Refused |
| Directory | Refused | Refused | 480 | Refused | Refused |
| Compact | Refused | Refused | Refused | 448 | Refused |
| Both | Refused | Refused | Refused | Refused | 448 |
| Unmodified native badring | Shown | Refused | Refused | Refused | Refused |
| Common native badring | Shown | Shown | Shown | Shown | Shown |

The native rows ran at boot. “Shown” includes the expected rejection
after deliberately corrupting the ring on the second present. On an
early refusal the old native binary fails its expectation of a first
frame. The host reports the incompatibility. It cannot upgrade the
client's error handling. A further six boots used singletons starting
with 2 and index zero. Directory and Both showed their matching
singleton and each writer stopped on Legacy and Compact.

The directory rows here use the earlier #526 at `2212d0128`.
These wire shapes are superseded.

### Why an OpenFile match is insufficient

With three source revisions on the private disk, I checked the
bound declaration using a compiled `sourceof` expression. Hashing
the outer declaration text alone misses nested type changes.

| Drawing | Exact entry prefix | Bound OpenFile prefix | Writer |
|---|---|---|---|
| Pine | e11fd85b4d78 | ab92698d3d44 | Legacy |
| Oak | 72a32095c356 | 0af99ab25bb0 | Compact |
| Elm | ab14b2cc8238 | 0af99ab25bb0 | Gate |

Oak and Elm are the important crossing. The argument matches in both
directions. Preparation rebuilt the pinned opener and named view, then
Sketch reported incompatible scene protocol before starting the view.
Home displayed its existing unavailable-program message. It kept the
previous scene ID and the same canvas pixel hash with no new client
attachment. Pine was refused at the earlier declaration check.
A production UI should distinguish incompatibility from a missing
program. Reinstalling the same code cannot cure this failure.

## Storage independent of the wire

These earlier storage controls are included for comparison.
No storage change is proposed here.

Apple M5 Max, macOS 27.2, Darwin 27.2.0, 16 KiB host pages.
Virtualization.framework, four virtual CPUs, 2 GiB, Garden Linux
7.3.3, 4 KiB guest pages, EL0 cells, nesting off. Generated AArch64
ELF section and symbol sizes from LLVM size and nm. Initial 2 MiB
blocks read at byte 8 of the flat binary. All five variants of the
[1,000-box test](../../tools/scene-ink/scene_ink.g) have 40 blocks
(80 MiB). Each boot exercises 100 measured cycles of grouped quiet
hover, press, release and leave following five warmups. Each change
submits 2,000 records, each repeat submits none.

| Variant | Bytes per change | Whole .bss bytes | Resident pages |
|---|---:|---:|---:|
| Shipping representation | 128,000 | 83,009,328 | 8,998 |
| Omit three explicit zero initializers | 128,000 | 83,009,328 | 8,459 |
| Split colours and source rectangles | 128,000 | 82,550,576 | 8,447 |
| Ink only inside, wide kind 4 outside | 128,000 | 81,174,272 | 8,407 |
| Ink only inside, compact kind 7 outside | 64,000 | 81,174,272 | 8,407 |

Five boots per row gave identical page counts. A diagnostic image
used [the same mincore method](scene-ink.md) over the 78 MiB after
block zero in the start grant at exit. This measures guest backing
still resident, excluding shared objects such as the 1 MiB ring.
It is neither peak RSS nor an estimate of host physical memory.
Omitting the clears saves **539 pages** without changing declared
storage. The split saves a further 12 pages here. Going from wide to
compact records after shrinking the arrays saves none in this range.

- The [split](../../tools/scene-compat/split.patch) retains all
  existing records, source switching and validation. Per-state
  storage drops from 32 to 24 bytes (8 colour, 16 source). Two
  two-bit masks fit in a u16 in each node. Using u32 grew the node
  from 920 to 928 bytes, losing half of the 458,752-byte saving.
  The original state tests passed, including the image swap, quiet
  input, 11 refusals and a 3,800-node tree. A second run replaced
  the pressed colour with explicit transparent black while held,
  then removed the press. The node showed zero, then the hover
  colour, while its sibling stayed pressed.
- The [wide experiment](../../tools/scene-compat/wide.patch) moves
  the 40-byte kind 4 body to serialization. It supports **only
  colour** and needs its own compatibility check. Unchanged record
  size does not keep a source-switching writer working. The outgoing
  array still takes 8,192 × 16 bytes, looks take 8,194 × 8 and inks
  57,344 × 8. Presence is independent of all 64 ink bits. The compact
  state tests checked transparent black, grouped precedence, removal,
  interrupted transitions, quiet input and image crop validation.

The linked applications show why declared storage, allocation and
pages need separate checks. Values below are whole .bss bytes.

| Application | Original | Implicit zeros | Split arrays | Start grant, all three |
|---|---:|---:|---:|---:|
| Standalone compositor | 95,850,416 | 95,522,736 | 95,063,984 | 94 MiB |
| Home with drawings | 108,708,592 | 108,708,592 | 108,249,840 | 108 MiB |

Without the explicit initializer the standalone ELF loses the unused
327,680-byte outgoing array. Home retains it. Splitting saves the
same 448 KiB of style storage in both. Neither crosses a 2 MiB
allocation boundary. The page counts above belong to the grouped test
alone. Sharing storage between glyph bytes and image crops remains a
separate [node payload experiment](https://github.com/playbit/garden/blob/cde90c6c2/docs/scene.md#node-payloads).

**Take the implicit zeros first.** Judge the split separately
against a declared storage constraint.
Keep the [optional ink](scene-ink.md) model for colour users.
A new kit after the artwork change can expand optional ink to kind 4
at serialization. Keep reading the full operation, including source
switching, in the compositor. Do not use the wide colour-only reader.

## Cost of admission

The level patch adds 42 lines and deletes 12 across three files,
including deferring layout. The usual two requests and single
reply retain their sizes (128-byte Up, 24-byte Info). No additional
handle, page or ring byte. The two lifecycle flags fit in the existing
seven client records, 1,008 bytes total. All three standalone hosts
have 95,850,416 bytes of .bss and a 94 MiB start grant.

| Host | Linked .text bytes | Warm opening µs |
|---|---:|---:|
| Original | 821,604 | 108 (74–170) |
| Zero only | 820,280 | — |
| Level 1 with collections | 823,984 | 122 (82–196) |

Opening is the median and range of 25 independent loads after one
warmup on each host. The same retained client timed RING through
decoding INFO. Whole-program code generation can move code size
in either direction.

An earlier, discarded level 2 control added 312 linked bytes for
a distinct kind 7 and saved 32 ring bytes per changed definition.
That run ended at tail 1,048,960. The current additive experiment
defers this record. Kind 4 checks a minimum length, so shortening
it in place would leave the meaning of longer bodies ambiguous.

Three alternating boots each of unmodified native scenebench,
20 frames per scene, 1280 × 800 memory display, median and range
of boot means for 1,000 rectangles gave the following results.

| Host | NODE_PUT ns | Composite ms | Present to shown ms |
|---|---:|---:|---:|
| Original | 40 (39–48) | 4.748 (4.287–5.437) | 14.966 (14.916–16.207) |
| Level 1 | 40 (38–44) | 4.447 (4.310–13.821) | 15.846 (14.682–21.243) |

Both medians exceeded the 4 ms budget under concurrent builds.
The ranges overlap. Before the pending Home check, two other sets
of three boots each gave median composites of 2.966 and 2.192 ms,
and 12.762 and 2.566 ms under different load. No speed claim or
budget change.

For the grouped storage test, medians in µs across five boots are
below. Write and apply cover the 2,000 changed definitions. Point
and compose are per phase. Each phase repeats the same pointer
state and checks that the second call has no effect.

| Variant | Write | Apply | Point | Compose |
|---|---:|---:|---:|---:|
| Original | 308 | 1,599 | 871 | 522 |
| Implicit zeros | 191 | 1,268 | 764 | 549 |
| Split arrays | 161 | 1,686 | 1,156 | 674 |
| Wide ink | 246 | 1,287 | 931 | 386 |
| Compact ink | 416 | 1,228 | 930 | 589 |

The ranges overlap. The record saves
32 bytes each time a state definition changes. Repeated pointer
motion on an unchanged description sends no definitions. There is
no evidence here for shipping kind 7.

### Hello control

The regular build and hello passed. On the same unmodified image
with variable host load, synchronous round trips took 9,945 ns
before, 7,385 after the exact comparison, 1,362 after the level
tests and 1,424 at the end of that series. Batched operations
took 9, 7, 7 and 7 ns. The final pairing and replacement series
measured 1,331 → 4,674 ns synchronous and 7 → 16 ns batched on the
same image. These are smoke checks under varying load.

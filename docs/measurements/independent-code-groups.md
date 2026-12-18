# 2026-12-17, independent native builds, bytes retained by text groups

[Milestone 14, A9](../lang_plan.md#share-physical-pages-where-it-pays) ·
[Step 1](../shared-code.md#plan-after-n7) ·
[Experiment](../../tools/executable-pages/groups/)

**Yes, with a cut at program-specific stack slots.** Sketch and Home
independently produce the same 48 functions and diagnostic names in
13 pages. Sharing those pages would save **35.75 KiB** between them
under the assumptions below. Splitting a single Image costs **8.125 KiB**
even if it uses every function. Keep flat output available.

This is a static measurement of native compiler outputs and a model of
retained bytes. No grouped program ran. The compiler makes the choice
for one Image at a time. Comparing completed choices is the only step
that sees the population. A linked call creates no start dependency.
Any shared range would belong inside the [prepared Image](../system.md#retaining-a-selection).

## Why the first group failed

The [earlier experiment](native-shared-code.md) found 19 pages using
three inputs together. This time start from operations a text client
uses. Require all roots of a group in the current job, otherwise leave
the Image flat.

- **Font** starts at `std.text.truetype` operations `open`, `glyph`,
  `advance` and `flatten`.
- **Text** adds `std.text.opentype.plan`, `std.text.substitute.apply`
  and `std.text.position.apply` for shaping.

First follow every generated direct call from Text. Sketch and Home
agree on the identities, sizes and order of all 50 functions. Only
one word differs, 676 bytes into `std.text.truetype.readpoints`.
The instruction loading the first argument to `app_stack` is
`0xd2800100` in Sketch and `0xd2800120` in Home. It selects slot 8
or 9 for a temporary buffer. The [compiler](https://github.com/playbit/garden/blob/0488ed340e411df6cadde81d0dce1b4162d408c3/src/sys/compiler/ssa/aggregate.g#L174-L178)
bakes in the program's stack assignment. Even the exported plan and
relative base are both zero here. UI Demo also omits `app_claim_push`
and has a 48-byte shorter body. Treating the whole closure as one
object loses 16.25 KiB on the Sketch and Home pair.

Repeat with one local rule. Stop before any function that calls
`app_stack`. This leaves `readpoints` and its helper `coord` in the
Image's private code. The shared caller now reaches `readpoints`
through a private branch stub. Calls back into the group work like any
other incoming call. The rule came from inspecting the mismatch.
It names no client or exceptional function, and each build applies it
alone. It cannot guarantee that other program-specific constants will
agree. Require exact equality after placement.

```mermaid
flowchart LR
    S["Sketch Image"] -->|"114 calls"| T["Text · 13 identical pages"]
    H["Home Image"] -->|"168 calls"| T
    T -->|"BL to same relative slot in Sketch"| A["Private B to readpoints · slot 8"]
    T -->|"BL to same relative slot in Home"| B["Private B to readpoints · slot 9"]
    A -->|"BL to be"| T
    B -->|"BL to be"| T
```

Each Image binds its own six slots, in sorted order one page before
the group. Five lead to `app_failure`, `app_range`, `app_unpack`,
`memmove` and `memset`. The sixth leads to the local G function.
The branches take 24 bytes and leave **4,072 unused bytes per Image**.
A call via a stub executes one additional branch. No cycle cost was measured.

| Choice | Functions | Code B | Copied names B | Group padding B | Pages | Code B left as slack per Image |
|---|---:|---:|---:|---:|---:|---:|
| Full Text in Sketch | 50 | 54,928 | 265 | 2,151 | 14 | 1,680 |
| Text | 48 | 51,840 | 250 | 1,158 | 13 | 2,688 |
| Font | 28 | 30,900 | 144 | 1,724 | 8 | 2,228 |

## Count whole Images once

Use the actual flat N7 output, including its SDK, constants, assets
list and trailer. Count each distinct binary once even across repeated
starts, as in [today's cache](executable-pages.md#what-already-shares).
Count a group once per distinct result, including concurrent versions.
No credit for partially matching pages across groups.

1. Round each flat file up to 4 KiB. For each participating Image,
   remove only whole pages of group instructions from its private file.
   Retain all original pools and the subpage remainder as slack so later
   sections can keep their alignment. Charge one full private branch page.
2. Add each distinct page-rounded group with its own diagnostic names.
   Assume two packed 64-byte records per participating Image for its
   additional ranges. This 128-byte budget is a sensitivity assumption.
   No descriptor format exists. Calls are bound ahead of time with no
   retained per-call lookup table.
3. For Text this releases 12 pages per participant, spends one on
   stubs and adds 13 per version. For two users of the same version
   the saving is `(2 × 11 − 13) × 4,096 − 2 × 128 = 36,608` bytes.

Use the G roles from the [mixed desktop](executable-pages.md#live-samples).
Idle includes Home, compositor, Gateway, GPU, Vault, QUIC, FS, AP,
Clipboard and Replicator. Working adds Sketch. Mixed adds UI Gallery,
Color Atlas and UI Demo as well. The eight services have no group.
For a single-purpose installation use [World Text and GPU](../running.md#world-space-text-and-depth)
with World Text owning the display. Totals cover these G binaries only.
Unchanged C programs, runtime page, blobs, writable memory, mapping
structures and build caches are outside the comparison.

All sizes below are KiB. Grouped totals include metadata. Positive
savings mean fewer retained bytes. Users count distinct participating
Images. Versions count distinct groups.

| Installation | Users / versions | Flat | Grouped | Saved |
|---|---:|---:|---:|---:|
| Idle desktop | 2 / 1 | 5,748 | 5,712.25 | 35.75 |
| Working desktop | 3 / 1 | 6,292 | 6,212.375 | 79.625 |
| Working plus new Sketch with changed callee | 4 / 2 | 6,836 | 6,764.5 | 71.5 |
| Mixed desktop, full closure | 6 / 5 | 8,148 | 8,140.75 | 7.25 |
| Mixed desktop, Text | 6 / 1 | 8,148 | 7,936.75 | **211.25** |
| Mixed desktop, Font | 6 / 1 | 8,148 | 8,036.75 | 111.25 |
| World Text and GPU, require Text roots | 0 / 0 | 412 | 412 | 0 |
| World Text and GPU, Font | 1 / 1 | 412 | 420.125 | −8.125 |
| World Text and GPU, force Text | 1 / 1 | 412 | 440.125 | −28.125 |

The mixed desktop's 14 flat files total 8,323,636 B before rounding.
Text saves **2.59%** of the rounded total. Its six clients have
114–168 incoming call sites each to 21–24 distinct members. None takes
a member's address. Sketch alone has 1,573 literal, one function and
1,700 global address pairs across the object. Only diagnostic names
are needed as data inside Text.

**Unused code.** World Text and GPU total 418,256 B flat. World Text
uses Font without the shaping roots. To measure a fixed larger bundle,
compile another World Text with an extra `std.text.shape` call. Verify
that Font is unchanged, the stub bindings agree and none of the 20
extra checked members was in the original program. Price only this
larger group's bytes against the original installation. The 20,940 B
of unused instructions and 106 B of extra names consume five more
pages after padding. No other scenario forces unused members.

**Allocation matters.** As a sensitivity check round each Image and
each group separately to 64 KiB, the [small reservation unit](executable-pages.md#what-already-shares).
Keep the same packed metadata allowance. With stubs in each private
Image's allocation the mixed desktop saves 319.25 KiB. Put each stub
page in its own allocation and the same desktop **costs 64.75 KiB
extra**. These are two accounting scenarios. Neither predicts actual
charges, page residency or startup time. The next compiler experiment
should test whether private stubs can live in the existing backing
without losing the fixed relative positions.

## Edits and simultaneous selections

Add a Sketch-only call to a new function before its original calls.
The flat file grows from 554,368 to 554,464 B. The job-local ID for
`std.text.truetype.be` moves from 229 to 230 and the group stays
byte-identical. Separately change that shared reader to reject
`n <= 0` and rebuild Sketch and Home independently. This changes 14
of 48 checked hashes. Text grows by 28 instruction bytes within its
13 pages. **No complete page matches the old group.** Both clients
choose the same new bytes. These are simultaneous retention scenarios,
without executing the revisions.

| Retained Images | Versions | Flat KiB | Grouped KiB | Saved KiB |
|---|---:|---:|---:|---:|
| Sketch once or twice | 1 | 544 | 552.125 | −8.125 |
| Sketch and Home | 1 | 2,412 | 2,376.25 | 35.75 |
| Sketch and its local edit | 1 | 1,088 | 1,052.25 | 35.75 |
| Sketch before and after reader change | 2 | 1,088 | 1,104.25 | −16.25 |
| All three Sketch revisions | 2 | 1,632 | 1,604.375 | 27.625 |
| Sketch and Home on both reader revisions | 2 | 4,824 | 4,752.5 | 71.5 |

| Group | SHA-256 of all padded bytes, excluding private stubs |
|---|---|
| Text | `3c6876e0ff965f1c8baa44c9925b24d0513ec841f55f738d5ffc0dccccaa54d3` |
| Text after reader change | `c0069b17f43125e4a50f5977754937f5ac3e254ea12729473ea83c8eb30f3c44` |
| Font | `f2ac86778c83cf2611bcb23e0a502208cc3bce8857399c248e42e855078959e3` |

## Reproduce

Two complete runs of 19 builds in separate compiler VMs gave identical
inputs, identities, objects, flat binaries, symbol tables and reports.
Mac17,7 M5 Max, macOS 27.2, 16 KiB host pages, Clang and LLD 23.1.5,
Python 3.14.7. Garden Linux 7.3.3, EL0 without nesting, four vCPUs,
2 GiB, 4 KiB pages. No timings or Pi sample.

On an Apple silicon Mac with the [Garden build dependencies](../running.md#build-dependencies)
and Python 3.10 or later, start at the root containing this probe.
Use a disposable tree named `garden`. The pinned N7 commit includes
the relocation separation and checked-instance notes. A branch tip
can change the measurements.

```sh
set -eu
study="$PWD/tools/executable-pages/groups"
rev=0488ed340e411df6cadde81d0dce1b4162d408c3
git fetch origin "$rev"
scratch=$(mktemp -d)
mkdir "$scratch/garden"
git archive "$rev" | tar -x -C "$scratch/garden"
cd "$scratch/garden"
gmake -j8
python3 -Bu "$study/collect.py"
python3 -B "$study/report.py"
```

[Collection](../../tools/executable-pages/groups/collect.py) builds a
private copy of the host test exporter. After emission it reports the
job-local body ID, qualified definition, stack plan, relative base and
checked instance code hash. Require stock and instrumented streams to
agree byte for byte, and the checked root to match P in the trailer.
The pinned [N7 test driver](https://github.com/playbit/garden/blob/0488ed340e411df6cadde81d0dce1b4162d408c3/tests/compiler/linker.py#L101-L142)
requests the flat link and pre-fixup object separately in Garden.
It checks the flat binary against LLD with relaxation and string merging
disabled and verifies the header, runtime and trailers. Files stay
under `_build`.

[Placement](../../tools/executable-pages/groups/report.py) joins body IDs
to object symbols within each job. It checks addresses and sizes against
the control and sorts members by checked identity. Accept direct calls
and the pinned encoder's short diagnostic name sequence. Reject other
literals, global references or function addresses in the group and
taken addresses of members outside it. Encode and decode internal
references. Check incoming calls against flat instructions and check
branch reach for a hypothetical group just beyond the control, using
its private addresses. No new addresses are reserved. Compare target
ISA and runtime digest, member identities and extents, stub order,
private G binding identity and every group byte. Only the pinned SDK
and compiler are in scope.

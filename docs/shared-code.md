# Sharing native code between Garden programs

[Milestone 14, A9](lang_plan.md#share-physical-pages-where-it-pays) ·
[G4 prepared programs](system.md#prepared-programs)

I edit line breaking in `std.text` and restart Sketch. Home keeps the
old implementation. I can run both Sketch revisions side by side or
take either to a compatible instance and start it offline. The two
revisions can still use exactly the same Unicode tables.

**Keep one complete, statically linked executable per build.** Remove
repeated instructions during compilation. Give immutable data that has
its own useful identity an ordinary G blob constant. Reuse an Image
across starts. Keep Bedrock's mapping of the immutable prefix unchanged.

```mermaid
flowchart LR
    S[Sketch Image] -->|Eligible immutable pages| A[Sketch cell]
    S -->|Same pages| B[Second Sketch cell]
    T[Unicode properties] -->|Declared blob ID| S
    T -->|Same ID| H[Home Image]
    H -->|Own linked instructions| C[Home cell]
```

The linker resolves calls using only that build's inputs. B covers the
final flat bytes, including asset IDs. Retain the selected runtime,
asset bytes and [checked child bindings](system.md#retaining-a-selection)
for offline use and rollback. Two builds can reuse a blob while choosing
different code. A linked call adds no child edge or grant. A reachable
`prog` reference still contributes its checked requirement.

## Plan after N7

The [N7 test image](native_compiler_plan.md#keep-placement-separate-from-relocation)
lets us measure real flat links before changing the installed compiler.
The studies below compare alternatives. Their estimates overlap and
do not measure resident memory.

| Study | Result | Decision |
|---|---|---|
| [Native instructions](measurements/flat-text.md) | Six private branches produced 12 matching pages between Home and Sketch, 13 with padding. Separate private allocations could increase this pair's reservation by 64 KiB. Padded glyph traversal was about 4% slower in two noisy runs. | Keep ordinary calls and flat placement. Defer split mappings, branch stubs and cross-program page matching. |
| [Immutable data](measurements/linked-data.md) | Generated blobs removed 489,775 bytes from the mixed desktop's files including the catalog. The model predicts 488 KiB less backing versus about 315 KiB for sorted suffixes. | Use [generated blobs](measurements/generated-ui-data.md). Keep ordinary strings inline. |
| [Generated instructions](measurements/native-returns.md) | Sharing restores within larger frames removed 63,664 bytes from Home and 26,432 from QUIC. Sketch timing varied with the observer. | [Qualify the emitter change](native_compiler_plan.md#smaller-native-functions) against direct guest events. Address repeated generic code in G first. |

### Generated data

The [Unicode generator](../tools/ui-assets/text-properties.py) writes
five independent blobs of little-endian records. The compositor reaches
only the property table. Its first 128 bytes hold ASCII line classes for
direct lookup. The [icon generator](../tools/ui-assets/gen.swift) writes
one byte per run with four bits of alpha and four of length minus one.
See [generation and formats](../tools/ui-assets/README.md).

Publish changed bytes with their new IDs. Each managed selection retains
its own union of required assets. The general checkout and packaged
loader also carry a public catalog. A dedicated installation can omit
unused assets. [World Text and its GPU](measurements/generated-ui-data.md)
run with only Inter and the outline shader.

**M4 and A9 target.** Generate [outline collections](scene.md#outline-collections)
once with Garden's [G preparation code](../src/std/outline.g). Convert
normalized closed SVG fills to lines and quadratics offline. Preserve
winding, holes, frame origins and optical margins. Bound cubic conversion
error as in the [geometry study](measurements/icon-outlines.md). Use the
floating-point control unless a reproducible benefit justifies another
rounding step. Publish the packed geometry as one reachable blob with
its matching G names, design box and per-shape padded bounds. Write a
single shape at word zero. Include the offset directory only for a set
of two or more. Check that a regenerated singleton matches the existing
vector sender for the same path and padding.
The [standalone generator and placement example](../tools/ui-assets/README.md#outline-collections)
produce this pair for review before the kit switches.

[The same 36 drawings](measurements/icon-art.md) cost more stored bytes
prepared than as compact paths, but saved first-use work and client code.
Ship only the prepared representation. A display-only client should
reach neither the SVG reader nor the path builder through an icon call.
An app using only its own symbols can omit the stock collection.

Regenerate when the prepared layout changes. Check reproducible bytes
and IDs, and count metadata, selected catalog and linked clients with
the final artwork. Reopen old and new selections independently offline.
Remove the raster generator and decoder with the [kit switch](home.md#icons-as-outlines).
Retained programs keep their own dependencies.

### Reuse between revisions

**Keep ordinary flat placement.** The [revision replay](measurements/revision-layout.md)
reproduced the effect of the [small reader edit](measurements/flat-text.md#revisions)
with a 3% padding cap. Two fixes to Home's source viewer each kept
474 of 488 immutable pages. A Sketch fix grew by 80 bytes with only
60 spare. It kept none. Across 12 merged updates that changed the
executable, neither layout kept a single page at an equal offset.
Three other updates kept the whole Sketch binary.

Keep using B over the complete executable, including the ordered
asset list. Retain the same offline selection. Reconsider padding
only with evidence that enough updates fit and that a consumer can
use the matches after paying for larger complete files.

Revisit physical sharing only if repeatable gains survive the smaller
builds, actual allocation granularity and extra mappings in both
[Bedrock](../bedrock/cell.c) and the [cell](../bedrock/task.c).
Require identical final bytes, compatible permissions, no writable
aliases, independent accounting and reclamation, and a measured net
resident saving. Keep the current ABI, store and transfer formats.

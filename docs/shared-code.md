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
run with only Inter and the outline shader. [First use in the kit](scene.md#icons-on-first-use)
is a separate change to when the expanded image exists.

### Reuse between revisions

**Experiment only.** A 28-byte change to a text reader fit in the
padded group's slack. At the same offsets 440 of Home's 469 immutable
pages and 112 of Sketch's 135 stayed identical. The corresponding
stock counts were two and zero. One edit cannot predict typical reuse.

Try deterministic placement with a small, explicit padding budget.
Build each revision independently. Require byte-identical output for
identical inputs regardless of build order, installed programs and
previous revisions. Preserve specialization, dead code elimination,
function addresses, diagnostics, asset order and relocation checks.

Compare stock and experimental links across real Home and Sketch edits,
including an added function, a changed shared callee, a large literal
and an edit that exhausts the slack. Run each version alone and both
together. Report matching pages at equal offsets, contiguous runs,
new padding, full and compressed bytes, build cost and execution time.
Separate opportunities for storage, transfer and live sharing. Keep
the same offline selection and full verification of B in every case.

Revisit physical sharing only if repeatable gains survive the smaller
builds, actual allocation granularity and extra mappings in both
[Bedrock](../bedrock/cell.c) and the [cell](../bedrock/task.c).
Require identical final bytes, compatible permissions, no writable
aliases, independent accounting and reclamation, and a measured net
resident saving. Keep the current ABI, store and transfer formats.

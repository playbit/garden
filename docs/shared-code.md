# Sharing native code between Garden programs

[Milestone 14, A9](lang_plan.md#share-physical-pages-where-it-pays) ·
[G4 prepared programs](system.md#prepared-programs)

I edit line breaking in `std.text` and restart Sketch. Home keeps the
old implementation. I run both versions of Sketch side by side, then
take the new one to a compatible instance and start it offline. Neither
instance needs to install a particular version of a text library.

**Keep each executable complete and statically linked.** Two Images may
use the same physical memory for identical immutable bytes. Either must
work alone. Sharing across distinct executables is an experiment.

## One image, two ways to hold it

Each build links without knowing what else is installed. The linker
resolves every call, including any branch through a private stub. A
change in layout that changes the flat bytes gives a new executable
digest B. Reusing backing for those exact bytes leaves B unchanged.

For example, Sketch and Home can put the same text routines at different
page-aligned offsets. One routine needs a temporary buffer. Its stack
slot differs, so each Image keeps that routine and a short branch to it
in its own code. The shared caller sees the same relative displacement.

```mermaid
flowchart LR
    S[Sketch flat image] -->|Matching bytes| R[One frozen range]
    H[Home flat image] -->|Matching bytes| R
    S -->|Stack slot 8| A[Sketch private code]
    H -->|Stack slot 9| B[Home private code]
```

- **Link.** Preserve specialization, inlining and dead code elimination.
  Namespaces organize source. They impose no placement boundary. Keep
  ordinary direct calls where possible. Place immutable literals with
  the code that uses them when this helps. Keep globals and writable
  state private. Preserve function address identity and asset order.
- **Prepare.** Verify each complete executable against its own approved
  result. A hash can find a candidate. Require equal final bytes over
  the entire range, page alignment, compatible permissions and no writable
  aliases. Keep the original virtual offsets in each Image. A missed
  match needs no repair. Never patch approved bytes to create a match.
- **Start.** Map the Image's chosen backing and synchronize instruction
  caches before entry. Spawn has no symbols to resolve, providers to
  choose or pages to search. The [selected runtime](source-build.md#selecting-a-runtime)
  and declared assets retain their existing contracts.
- **Retain.** Store, transfer and recover the [complete selection](system.md#retaining-a-selection)
  as usual. A linked call runs in the caller. Only a reachable program
  reference such as `prog` contributes a child requirement. Physical
  ranges add no selection rows, approvals, grants or durable dependencies.

A desktop can share a range while a single-purpose device holds the
same B contiguously. Neither needs a shared-library ABI, separate
provider graph, global page scanner or per-function mappings.

## Plan after N7

The [live census](measurements/executable-pages.md) found sharing
between starts of one binary and no equal resident pages across 16
different programs. The [joint layout](measurements/native-shared-code.md)
produced 19 matching pages using three programs together. The
[independent text study](measurements/independent-code-groups.md)
found 13 across six clients after excluding functions with program-specific
stack slots. A separately allocated stub page can erase the modeled
saving.

The [complete flat links](measurements/flat-text.md) ran independently.
Putting the six branches in the preceding private page preserved 12
matching pages across six desktop programs. Padding the end preserved
13 and kept later addresses stable across a small callee edit. Neither
layout changes what a program needs at start. Physical reuse and the
cost of splitting a live mapping remain unmeasured.

Use the [qualified N7 test image](native_compiler_plan.md#keep-placement-separate-from-relocation)
and the ordinary flat link as the control. Run these studies independently
before changing the loader. Keep experimental placement information in
test output. Count each distinct Image once, even across repeated starts.

1. **Link the text group.** [Measured with complete binaries](measurements/flat-text.md).
   Neither the closed subset nor ordinary direct calls yielded a matching
   desktop page. Compare both stub layouts with the other studies before
   deciding whether to try one shared middle range. Retain ordinary flat
   placement for installations with no second user.
2. **Lay out immutable data.** Compare [ordering literals by size](measurements/literal-suffix.md)
   with existing blob constants for large tables. Test one complete
   matching range and the longest matching suffix of whole pages.
   Preserve the stack table, namespace metadata and writable boundary.
   Price alignment, blob retention and mapping, and the work of finding
   the match. Check real linked bytes and rendering.
3. **Remove duplicate work.** Attribute [native image size](measurements/native-qualification.md)
   to instructions, support objects, tables and padding. Look for
   repeated generated sequences and unreachable bodies. Measure one
   reduction on its own, including its effect on a single program.
   Recompute the remaining sharing opportunity against the smaller build.

Compare a mixed desktop, simultaneous revisions during development and
a dedicated application with only its required services. Include unused
code, private tails, stubs, metadata and actual allocation granularity.
Report build cost, retained bytes and transfer size separately. Overlapping
savings from alternative layouts cannot be added.

## When to try a live mapping

Advance only if the net estimates justify it. In a disposable image,
try **one additional contiguous frozen range**. Today's [initial region
list](../bedrock/task.c) already fills with the immutable prefix,
writable RAM and stack. Count splits in both the cell and
[Bedrock views](../bedrock/cell.c), including any metadata after the
candidate. Keep literals valid as cell buffers. Check bounds, overlap,
permissions and cache synchronization before entry.

Have each Image hold the range independently. Release duplicate physical
backing. A surviving Image must neither pin the rest of another binary
nor lose its bytes when that binary exits. Preserve independent charges,
refusal cleanup, fork, restart and [movement](concurrency.md#2-what-a-cell-is-so-that-it-can-move).
Exercise cache eviction, both exit orders, last release, offline recovery
and rollback with different child selections. Check private writes,
diagnostics and unchanged grants.

Follow the [measurement procedure](measurements/README.md#adding-an-entry)
including Hello before and after. Verify guest frame identity. Count
unique resident frames, backing retained elsewhere, mappings, page
tables and metadata. Measure cold preparation, warm start to first
frame and hot calls. Require a net benefit on the intended workload
and separate human review of any mapping or ABI change. If the savings
disappear, keep today's mapping.

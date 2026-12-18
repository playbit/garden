# Sharing native code between Garden programs

**Proposal for [milestone 14](project.md#6-milestones-after-m0), [A9](lang_plan.md#share-physical-pages-where-it-pays).**
Can Sketch and Home call the same compiled text routines, pay for one
copy of the instructions and still choose their revisions independently?

The idea is a **vDSO for G namespaces**. Like the existing runtime page,
it would give a cell direct calls into immutable code mapped at startup.
Each prepared program could choose its own version of that code.

Keep static binding. Let the compiler emit the app's own code, including
inlined bodies, and exact references to other compiled definitions.
During [preparation](system.md#preparing-and-starting-software), resolve
those references and retain the executable pieces together. At spawn,
Bedrock maps the selected bytes. A first start must work offline after
the compiler exits.

**Recommendation for N7.** Keep producing one flat binary. Preserve the
[information needed to choose a layout](#what-to-keep-in-n7) until the
linker writes it. Decide whether to change the executable format or
mapping interface only after a live comparison.

## Why try this before linking?

The [desktop census](measurements/executable-pages.md) found no equal
resident RX pages across 16 different programs. A direct call embeds
the distance to its target. Moving either function changes the caller's
bytes. Even identical functions get different neighbors on the page.
Looking for matches after linking misses both opportunities.

In a [native layout experiment](measurements/native-shared-code.md),
Sketch, Home and UI Gallery had zero equal pages in their linked images.
Giving 90 common functions, their diagnostic strings and seven SDK call
targets the same relative positions produced **19 identical 4 KiB pages**
from each input. That experiment used all three programs to find matches.

The [independent builds](measurements/independent-code-groups.md)
found a smaller group of 13 identical pages by starting from text
operations in each app. Sketch and Home encode different stack slots
in the same checked function. Keeping that function private makes the
rest match. The modeled saving depends on the number of distinct Images
using the group and how we allocate the private stubs. No cell has run
either layout.

Ueyama and Shinagawa's [Faster Program Loading on Linux, §§4–5](https://arxiv.org/pdf/2612.23814)
separates three costs in a dynamic loader. Its Linux speedups compare
against dynamic ELF loading on x86-64. Garden's baseline is a statically
linked image with an already shareable immutable prefix.

| Paper | Consequence for Garden |
|---|---|
| Record the defining library for each import | Bind the exact provider and export during preparation. Eliminate name searches and interposition at startup. |
| Apply page-local pointer fixups on first access | Keep shared instructions and constants free of per-cell writes. The paper's chains patch aligned words in private mappings. They would not preserve shared ARM64 instruction pages. |
| Map libraries and resolve symbols concurrently | First reduce the number of ranges and eliminate startup lookup. Measure independent builds and verification during preparation before adding concurrency. |

## What to keep in N7

The [N7 acceptance criteria](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/docs/native_compiler_plan.md#n7-link-flat-binaries-and-qualify-a-guest-build)
stand. Most of what a later experiment needs is already present.

1. **Keep function boundaries and symbolic targets.** The encoder's
   [File, Symbol and Reference](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/src/sys/compiler/arm64/object.g#L20-L57)
   give each body an offset and size. Keep call sites, function addresses,
   literal references and global references distinguishable through layout.
   Keep their offsets, addends where applicable and the original instruction
   templates. A single input text section is fine.
2. **Keep placement separate from encoding.** Today
   [mark and layout](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/src/sys/compiler/linker.g#L437-L499)
   select sections and assign output offsets. [fix and write](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/src/sys/compiler/linker.g#L581-L661)
   patch a private output buffer. Only the linker needs to assume that
   all G bodies move together. In particular, compute the target
   address and the call site's PC from placement before encoding a branch
   or an address pair. Keep range, alignment and template checks.
3. **Keep a way to identify a checked instance.** The private names
   [g2, g3, …](https://github.com/playbit/garden/blob/be30376cb1bff81ec09a84b013f20e3a8216d1ed/src/sys/compiler/program.g#L1-L17)
   depend on traversal order. Use them within a job only. Preserve the
   correspondence with the checker's concrete instances while emitting.
   When the first census consumes it, record the namespace and instance
   code hash alongside each body in test output. Leave this out of the
   shipped binary.

**Check with the existing N7 tests.** For the same inputs, retain the
flat layout and byte comparison with the host linker. Exercise direct
calls, taken function addresses, literals and globals. Invalid targets
and out-of-range encodings must fail before publication. Keep the existing
header, runtime, assets, namespace access and trailer checks. No second
linker, persistent object format, reserved addresses, loader mode or new
N7 qualification gate is needed.

## One call from Sketch

Suppose Sketch and Home both reach the same checked text routine. Sketch
inlines a small helper and calls the larger routine directly. Its own
instructions include the helper. The remaining call names a particular
export of an exact compiled provider. The linker knows where both sides
will be mapped, so it can encode the call once.

```mermaid
flowchart TD
    S[Sketch and inlined helper] -->|Checked call to text routine| P[Prepare Sketch]
    H[Home] -->|Same checked call| Q[Prepare Home]
    T[Compiled text routines and constants] -->|Digest and export offsets| P
    T -->|Digest and export offsets| Q
    P -->|Verified ranges and entry| A[Spawn Sketch]
    Q -->|Verified ranges and entry| B[Spawn Home]
    A -->|Map RX| R[One frozen backing object]
    B -->|Map RX| R
    A -->|Initialize| X[Sketch globals and stack]
    B -->|Initialize| Y[Home globals and stack]
```

For example, suppose a call inside the shared routine at group offset
`0x120` needs `app_failure`. Give its stub offset `-0x1000` relative to
the group in both cells. Each `BL` encodes the same displacement of
`-0x1120` bytes. Each stub can tail-branch to that program's own SDK
implementation, preserving the caller's return address. Only the stub
bytes depend on where the app placed the SDK. The private stub page
costs space even if it contains just one instruction.

### What a hash selects

Keep the [source and code identities](source.md#3-identity-text-code-and-source-hashes)
and [prepared program](system.md#prepared-programs) separate.

| Stage | What must be known |
|---|---|
| Source | Keep entry source hash H for retrieval and Show Source. Program code hash P covers reachable definitions, including inlined dependencies. |
| Compilation | Use concrete function instances. Include the relevant compiler, target, calling convention, runtime and code generation inputs when reusing a build. A namespace name or source hash alone cannot select machine bytes. |
| Binding | Resolve each import to an exact provider and checked export offset. An export index is local to that provider. Pin every outgoing binding, including SDK calls. |
| Preparation | Keep B as the digest of the exact entry bytes. Authenticate the complete choice, including every additional byte digest, placement, length, permission and binding. B alone cannot identify a split executable. |

Keep ranges and their bindings [inside the Image](system.md#retaining-a-selection).
An imported routine runs **inside** the calling cell. The call creates no
child program edge or grant. A `prog` reference reachable through that
routine still contributes its checked requirement. Keep the existing checked child selection,
asset order, persistent namespace declarations and argument contract.
An edit to an inlined body invalidates its callers. A separately compiled
callee may allow reuse of the caller's unrelocated body, but preparation
must still check and bind the new selection. A running cell keeps its old
choice.

### What can occupy one range

Use namespaces to explain dependencies. Choose mapping boundaries by
reachability, stability and cost. One namespace may have several groups
of functions. Several small namespaces may fit in one group. Start with
a deterministic group of routines that call only each other and a few
known SDK entries. Keep dead code elimination and specialization. Count
any unused code that grouping brings back.

For a first independent trial, choose one text routine as a root and
follow its outgoing calls after specialization. Stop at the agreed SDK
exports. Order the remaining bodies by concrete instance hash and the
literals by bytes. Fix the root's compilation inputs independently of
the app's traversal order. A second client can reuse that group only
if it selects the same closure and bindings. Check this by adding an
unrelated function to one client and by changing one shared callee.
The first edit should preserve the group. The second must invalidate it.

* **Inside the group**, place functions and immutable literals together.
  Relative branches and page-relative addresses stay valid when the whole
  group moves by a page multiple. Keep ordinary direct calls where they fit.
* **Across groups**, a call from the app can vary between builds. A call
  from shared text must encode the same displacement for every user of
  those bytes. Use a common relative position for the target or for a
  short branch stub whose destination can differ per image. Verify both
  legs of the branch. ARM64 `BL` reaches −128 MiB through +128 MiB minus
  four bytes. Refuse an unrepresentable layout during preparation.
* **Keep mutable state private.** For example, [the CJK font](../src/std/text/cjk.g)
  has immutable font bytes and a mutable `family` cache. Leave functions
  requiring app-specific global offsets, asset slots, task entries or
  address identity in the app until their references can be represented
  and tested. Never patch shared RX pages at spawn.

The [selected runtime](source-build.md#selecting-a-runtime) already
uses a digest and three known addresses. Keep that page small. A proposed
extra range must respect the [cell map](../cell/sys.h), launcher, guards,
buffer validation and ISA checks. In particular, a literal passed through
the ring must still be a valid cell buffer. The current runtime address
is outside that domain. The first trial can keep such literals in the app.
Check diagnostic strings too. The experiment only decoded their addresses.

### Admission and lifetime

Preparation verifies the complete set before publication. Reject missing
or incompatible providers, invalid exports, overflow, misalignment,
overlap, excessive counts and writable aliases. Check exact bytes against
the approved build. Freeze the backing and retain it with the selected
entry. A digest alone grants no execution authority.

At admission, Bedrock checks bounded mapping descriptors, permissions,
resources and the existing grants. Install mappings and synchronize
instruction caches before entry. On refusal, release partial holds and
mappings with the existing argument and capability semantics. Keep each
cell's accounting independent of other users. Preserve the [movement
invariants](concurrency.md#2-what-a-cell-is-so-that-it-can-move) by naming
backing objects, offsets, addresses and permissions. No host pointers
belong in a prepared result.

Each admitted cell keeps its own [hold on the selected resources](system.md#executable-lifetime).
Evicting a cache row, replacing Home or stopping Sketch cannot invalidate
another cell. Collection can release the backing once the last live or
retained owner releases it. Keeping a populated flat copy for each app
would defeat the memory saving.

The existing [mapping measurements](measurements/executable-pages.md#costs-and-limits)
put a runtime page and a whole RX prefix at roughly the same cost per
task mapping. They also show that the current initial region list is full
with the shared prefix, writable RAM and stack. Try one contiguous extra
range first. Account for the stub page separately if it also needs a
mapping. This is a change to admission and the memory map.

## Plan after N7

| Step | Experiment | Advance when |
|---|---|---|
| 1. Count before fixing addresses | [Measured independent builds](measurements/independent-code-groups.md) with checked instances, incoming calls and outgoing references. | The desktop estimate warrants a compiler experiment. Keep single-purpose builds flat and price the private stub allocation explicitly. |
| 2. Link one group twice | Produce a flat control and an experimental layout from the same checked inputs. Try common text routines. Compare large immutable tables separately with existing blobs. Exercise different placements and SDK targets, changed inlined bodies, unknown imports and out-of-range branches. | Decode every reference against its intended target. Require equal final bytes for each shared range. Reject bad input before publication. Compare retained bytes, build work after an edit and transfer size separately. |
| 3. Run in a disposable image | Map one extra frozen range in two different programs. Run both revisions together, evict the cache, stop either user, collect and restart offline. Exercise a refused start, private writes, diagnostics, grants and rollback. | Verify shared guest frame numbers, independent state, unchanged results and reclamation. Require a net benefit on the target workload before proposing a production ABI. |

For step 3 follow the [measurement procedure](measurements/README.md#adding-an-entry)
including Hello before and after. Compare cold preparation, warm spawn to
ready, first frame and hot calls against the same flat build. Count unique
resident backing frames, private tails, stubs, mappings, page tables,
metadata and charges. Report the single-app cost as well as the mixed
desktop gain. Require separate review for any mapping, ABI or authority
change. If the gain disappears, keep the flat linker and publish the result.

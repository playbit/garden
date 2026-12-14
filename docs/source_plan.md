# Implementing the source graph and boot by hash

Garden builds graph revisions on a cache miss (G2) and replaces a running
app under its label (G3). A small system boots by G root source hash
(G4), including on a recipient that fetches its source. A local root
can start Home, Source, the gateway, vault, clipboard and GPU relay.
Packaged desktop conversion remains.

## Where it stands

| Shipped step | Contract |
|---|---|
| S1–S3 | Init assigns roles, caches binaries by hash and restarts into a staged boot slot with fallback. [Init](source.md#8-init-and-the-root-function) · [Cache and boot](source.md#9-the-binary-cache-boot-and-the-way-back) |
| L1–L3 (including L3c) | Namespaces and program hashes identify definitions. The graph stores them in trees, sessions and commits. [Identity](source.md#3-identity-text-code-and-source-hashes) · [Graph](source.md#4-the-graph) |
| L4–L5 | Three-way merge and the per-tree app index. [Merge](source.md#5-history-sync-and-merge) · [Apps](source.md#11-apps-what-a-person-or-an-agent-can-pick) |
| G1 | The source cell serves the graph with the shared compiler front end. [Operations](source.md#6-the-operations) |

## Sharing and boot from a source root

1. **Store direct source references (implemented).** Resolve each definition's references
   once for the edited tree and write their names and source hashes. Preserve
   existing immutable history. In the Pong acceptance test, walk from the hash
   of `main` alone into an empty store. Change only `handle_input`, repeat
   for the new hash, then build the old and new program using the copies.
   Both reach the same frame and system definitions. See the
   [Pong acceptance test](../lang/test/graph_test.c) and
   [object formats](store.md#the-source-graph).
2. **Publish and fetch (implemented).** The source owner fetches by main
   hash over a direct link or the Garden AP, resumes interrupted transfers,
   and pins verified closures for offline use. Clean-Mac release qualification
   is tracked in the [sharing plan](sharing_plan.md#first-acceptance-test).
   [Two-instance recipe](running.md#share-a-program-between-two-gardens)

3. **Publish a symbol.** Advance an owned name only after its target is
   available. Resolve it once for Add, and compare its head on a later pull.
4. **Boot by root hash (implemented) or symbol (planned).** The CLI selects a staged
   hash or prepares its verified closure on the target disk, using the compatible
   local Bedrock and trusted local builds. [Two-Garden acceptance](running.md#boot-a-shared-g-system)
   Once published names exist, resolve the selected name once and use its hash. Boot a root
   naming Home without supplying individual role arguments. Change Home,
   advance the symbol and show that the earlier root still boots by hash.

## Where they meet

### G2 Building inside Garden

On a trusted Mac boot, `garden src build <program> [<where>]` holds a
graph snapshot while the source cell checks the program and emits C.
Source uses the guest Linux worker on a miss and init admits the binary
to its authenticated cache. The CLI writes the verified bytes locally.
Home’s Run can export the same revision and start its binary by byte hash.
[Build protocol and authority](source-build.md) · [Measured builds](measurements/g2-build-workspace.md)

Init starts the requested P from the authenticated (P, T) cache or asks Source
to build it against a retained graph revision. Runtime A8g publication and
collection use the checked start identities. The build writes C binary leaves.
Run `python3 tests/build-cache.py --measure` on the Mac for a cold start, a
persistent hit, a changed source hash, collection, corruption and a boot
without a compiler. [Cache contract](store.md#the-binary-cache) ·
[Measured starts and builds](measurements/g2-init-cache.md)

### G3 The loop, end to end

An agent can list an instance’s app index, edit a definition, commit to
`main` and start the new hash at the same label. Init keeps the label’s
state and pins the last requested hash. Full names start unlisted G programs
and C binary entries. The Mac acceptance run exercised 100 edits, collection
and S3 trial, activation and return to the previous root with a graph-built
compositor. [Launch contract](source.md#9-the-binary-cache-boot-and-the-way-back) ·
[VM test](../tests/label-replacement.py) · [Measurements](measurements/g3-label-replacement.md)

### G4 The root function in the language

The packaged desktop still boots `apps/init.c` and its line of role
hashes, including `home=`. G can receive capabilities (A7) and name
a program in an app record (L5). The local G4 slice stages a G root,
selects its Bedrock and starts children with `spawn prog`. The
[desktop](../src/sys/desktop/root.g) selects Source, the gateway, vault,
clipboard, GPU relay and Home by program identity. Both boots share
session startup, grants and recovery. Home receives a fresh private port
on replacement and can paste from the surviving [clipboard](clipboard.md).
Home inspects live cells and reads the same source graph
as the CLI through the [gateway](source.md#8-init-and-the-root-function).
The gateway uses one entry for both desktops. A managed instance
with the verified gateway and Source can build, start and replace apps
by label. A matching vault supports retirement.
The root confirms an activated current after Home presents. The boot
runtime remains pinned to the selected Bedrock.
[Run the local acceptance](running.md#boot-a-local-g-system) ·
[Launch acceptance](../tests/desktop-start.py)
· [Local G boot measurements](measurements/g4-local-boot.md)
· [Desktop gateway measurements](measurements/g4-desktop-gateway.md)

Remaining desktop work:

1. Compose the remaining services as their program entries become
   available. Change a child, stage the new root, activate it and boot
   the previous desktop offline before switching the package.
2. Remove `apps/init.c` and the role line once the G desktop passes
   the packaged transcripts. Move the remaining contracts to permanent docs.

## Not in this plan

Later work includes replacing a
cell in place while keeping its capabilities, and native code generation
in Garden. [Source design](source.md)

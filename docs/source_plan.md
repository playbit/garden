# Implementing the source graph and boot by hash

Garden can build and run a graph revision. Init builds on a code-hash cache miss (G2). Remaining work replaces a running app by label (G3), and
boots from a G root function (G4).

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
4. **Boot by root hash or symbol.** With G2–G4, resolve the selected root,
   obtain compatible builds of its supervisor and reachable system programs,
   then try and activate it through the existing boot slots. Boot a root
   naming Home without supplying individual role arguments. Change Home,
   advance the symbol and show that the earlier root still boots by hash.

## Where they meet

### G2 Building through the host

On a trusted Mac boot, `garden src build <program> [<where>]` holds a
graph snapshot while the source cell checks the program and emits C.
The dedicated build port returns the SDK-built binary. The CLI writes
it under its verified SHA-256. Home's Run can also export a tree, build
on the Mac, push the binary to init and start it by byte hash.
[Build protocol and authority](source-build.md) · [Measured builds](measurements/g2-build-workspace.md)

Init starts the requested P from the authenticated (P, T) cache or asks Source
to build it against a retained graph revision. Runtime A8g publication and
collection use the checked start identities. The build writes C binary leaves.
Run `python3 tests/build-cache.py --measure` on the Mac for a cold start, a
persistent hit, a changed source hash, collection, corruption and a boot
without a compiler. [Cache contract](store.md#the-binary-cache) ·
[Measured starts and builds](measurements/g2-init-cache.md)

### G3 The loop, end to end

- **Available today.** `garden src apps <ref>` reads the instance's app
  index. In standalone and graph-only MCP sessions, `garden_apps` reads
  the index at `main`. In ordinary repository sessions it lists the
  checkout. A thread can edit, check and commit a definition, run a G
  program at its session or ref under `<program>@<where>`, and merge.
  [Home's threads](home.md#3-threads)
- **Remaining.** Resolve an app-index code hash or full name in
  `garden start` and `garden_start`, including C binary entries. Replace
  the running build under its label and pin its hash as `app/<label>`.
  In the repository MCP server, let `garden_apps` with an explicit
  `instance` select that graph. Update the server instructions for the
  completed workflow. S3 already supplies try, activate and fallback.
  Exercise them with the graph-built compositor, then verify collection
  after 100 edits and measure the full loop.
- **Observable:** acceptance 7, 8 and 11, by an agent editing the graph
  through `garden mcp`: a definition of
  an app found in `garden_apps`' list of the instance, started by the
  hash listed, changed, listed with its new hash and running under its
  label; a program with no record and a C program started by their
  full names (acceptance 11); a root whose line names a
  rebuilt compositor tried, activated, and the root before it staged
  and activated again; the cache after 100 such edits and a collection.
- **Measured:** acceptance 10's numbers that the steps above did not
  give, and the whole loop for a one-line change.

### G4 The root function in the language

The packaged desktop still boots `apps/init.c` and its line of role
hashes, including `home=`. G can receive capabilities (A7) and name
a program in an app record (L5). Executable `prog f`, `start` and
`supervisor` are still needed for a root written in G.

- **Builds:** `start` and `supervisor` (docs/source.md 8), over the
  `prog` of L5, and `prog` of an entry of the kind `binary`, which a
  root names its C programs by; the desktop's root as a function in
  `src/`; the words root of the tests as its twin; a slot without a
  line.
- **Observable:** a boot from a function's hash. A root that names
  another program: the root's hash changed with it, the new root tried
  and activated.
- **Deletes:** `apps/init.c`, once the twin prints its transcripts; the
  line of words in a slot; the specification and this plan, their
  content lifted into the permanent documents.

## Not in this plan

Later work includes storing binaries larger than one cache entry in
owned spaces, replacing a cell in place while keeping its capabilities,
and native code generation in Garden. [Source design](source.md)

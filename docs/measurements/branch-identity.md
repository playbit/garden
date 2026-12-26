# 2026-12-26, file identity across branches, bytes and lookups

For M12–13 [branch identity](https://github.com/playbit/garden/pull/808),
**keep FileRef inside a selected session**. Give the launcher an explicit
branch or exact revision on links that leave that session. A Sketch
owner belongs to a branch and the resolved FileRef. Keep the original
lookup ID too, so an alias can be rechecked after a yield.

```mermaid
flowchart LR
    L["Draft · alias 4"] -->|supplied Draft root| A["Lookup 4"]
    A -->|"project, 2"| D["Draft · owner 2"]
    B["Draft · alias 5"] -->|"same target"| D
    M["Main · alias 4"] -->|"project, 2"| O["Main · owner 2"]
    P["Base digest · file 2"] -->|verified prefix| R["Read one stroke"]
    D -->|save ink 3| W["Draft waiter"]
    O -->|save ink 2| X["Main waiter"]
```

The [G fixture](../../tests/fixtures/branch_identity.g) compares two
ways to select among roots already granted to a launcher. Both use the
same filesystem, one audience and the same ordinary aliases. Both
project back to the same 24-byte FileRef for comparing inherited files.
Branch names, grant handles, receipt numbers and open tokens never
participate in a durable address.

| Quantity | Explicit selector | Namespace per view |
|---|---:|---:|
| Follow one branch | 40 B | 40 B |
| Pin one exact base | 56 B | 40 B |
| Five following and two pinned links | 312 B | 280 B |
| Two live owner keys | 80 B | 80 B |
| Extra cached identity bytes for three views | 0 B | 96 B |
| Select Main, Draft and base once each | 3 searches, 6 probes | 3 searches, 6 probes |
| File LOOKUPs for those selections | 3 | 3 |
| Ordinary G client files changed | 0 | 0 |

The explicit field contains a 16-byte filesystem ID, a 16-byte branch
ID (zero for Main here) or a 32-byte prefix digest, then the eight-byte
file number. The enclosing record supplies the length. The namespace
field replaces the first two components with their full SHA-256 digest.
It costs one hash per view at admission. The table still needs the
underlying selectors to open the right archives and identify common
files. A namespace from elsewhere needs a directory or a search of
known views to recover that information. It saves 16 bytes per pin
and nothing per following link. For six pins the namespace saves 96 stored bytes while the three
views use 96 extra bytes of memory.

These are record payload lengths and live key bytes measured in G.
A pair of bare FileRefs takes 48 bytes, so either set of live keys adds
32 bytes. Both variants use the same launcher, scratch buffers and
three mounts. Counts exclude allocator overhead, record framing, archive
replication, editor heaps and VM memory. No latency claim. A probe
compares one candidate in a linear scan of the three roots. The lookup
sample ends after inspecting one file per view. Launch subsequently
rechecks the selection and Sketch validates it again on its scoped
grant. Neither scheme needs a directory lookup per file operation.

## API and compatibility

The trial adds one selection boundary in the test launcher. Both paths
leave `std.fs`, `std.session.Record`, Sketch, Text Editor, the cell ABI
and archive formats unchanged. A launcher with more than one root must
carry the view through selection, recheck, wait, reconnect and receipt
recovery. On the inherited drawing even the opener and file revision
match across branches. Checking only
[`drawings.matches`](../../src/sys/home/drawings.g) cannot detect a
switch while opening. Check the view first. An alias needs a fresh
authorized lookup before consulting a warm owner.

At the control commit, Home's [sheet lookup](../../src/sys/home/files.g)
takes only an integer. Audit 18 call sites in eight files if sharing its
table between views. These are sites to inspect. Neither trial rewrites them.
Reproduce the count from the repository root.

```sh
rg -n 'files\.attached |\battached ' src/sys/home -g '*.g' |
  grep -E 'files\.attached|/files.g:.*attached ' | grep -vE 'fn attached|--'
```

Keep existing stored references relative to their original filesystem
context. Neither trial assigns a branch retroactively. An external
link needs its own versioned envelope before storage under the
[compatibility contract](../store.md). The two 40-byte experiments
live on separate disks. Never infer one from the other. The namespace
experiment wraps the ordinary clients too. Substituting its digest for
the filesystem field would change FileRef width and the meaning of
alias targets, authority checks and saved references.

## Reproduce and retire

Run `gmake build _build/storeverify` then
`python3 tests/branch-identity.py` on the
[#806](https://github.com/playbit/garden/pull/806) stack. The
[driver](../../tests/branch-identity.py) builds two entries in a temporary
source tree and boots a fresh disk four times per entry. Each boot
checks the same sizes and lookup counts. Apple M4 Pro Mac mini,
macOS 27.0.1, 16 KiB pages. Virtualization.framework, four vCPUs,
4096 MiB, Linux 7.3.3, 4 KiB pages, EL0 cells, nesting off.

- Seed Main with one saved stroke and a note. Transfer the original
  records once into private test archives to run the single-writer
  services concurrently. [#802](https://github.com/playbit/garden/pull/802)
  forks the draft. #806 verifies the same prefix for preview.
  Each pair of readers sends WAIT on separate sessions before the first
  save. Save Draft first in Sketch and Main first in Text Editor.
  Check that only the changed side replies and reread its revision.
- Reboot after independent saves, two offline births from disjoint
  ranges and renames of the drawing and branch. Close the owners,
  retire the draft from the launcher and retain the pinned base.
- Fork a fresh branch from that base under the retired name. Reopen
  again. Old drawing, alias and text links must stay missing.

Selection deletion is local to the disposable directory. The retired
suffix remains on disk. The trial neither fences previously issued
sessions nor implements collection or sync. The prefix digest identifies
this local record order only. Distributed pins still need a canonical
revision identity and independent retention. The test runs the compiled
opener directly. It does not exercise Source installation or window UI.

**Deletion list for integration.** Drop the namespace cache, digest
derivation and reverse search. Replace the fixture directory, copied
seed archives and scripted ID ranges with the filesystem owner's
selection, retention and allocation paths. Remove the temporary
driver and fixture once their assertions run against those paths.
In a multi-view launcher retire integer-only owner matching and
view-blind delayed opens. Keep the existing FileRef, per-hop grant
checks, conditional saves, waits and birth ledger. This trial deletes
no production code.

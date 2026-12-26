# 2026-12-25, merging a move across two pinned revisions

For the [M12–13 trial in #808](https://github.com/playbit/garden/pull/808),
**ask for review when both heads drop the same definition and each
introduces a name absent from both the base and the other head**.
Show the deletion and both sets of candidates. Keep ordinary delete/edit
conflicts. This small check caught all three silent destination splits
in the trial at the cost of one extra decision about independent work.
It needs no stored identity. It cannot detect a replacement under the same
name or settle which addition, if any, is a move.

## Replay

Use a full Git checkout of this experiment with Python 3.10 or later.
It builds on [#800 at 20f24674c](https://github.com/playbit/garden/pull/800)
and its [structural editor](https://github.com/playbit/garden/pull/795).

```sh
gmake _build/lang _build/refactor
python3 tools/refactor.py
```

[The driver](../../tools/refactor.py) runs six graph controls in private
stores and then 37 three-way file merges per policy. [The host adapter](../../tools/refactor.c)
uses the planner's test reader. The experiment never publishes. Each pin
covers the sorted paths and contents and a fresh revision number, so a
second save with identical bytes gets a new pin. The trial supplies the
common ancestor. It models one structural move per side, possibly followed
by a save. Only direct moves carry evidence. Projected pins are temporary
inputs for a proposal. Any publication would still have to check the
original heads.

```mermaid
flowchart LR
    B["Weather 100 · read = 10"] -->|Anna moves| A["sensor.read = 10"]
    B -->|Ben fixes| C["read = 11"]
    A --> P["Compare names, bodies, move records and IDs"]
    C --> P
    B --> P
    P -->|Proposed match| M["Replay move on base and Ben, then run pinned merge"]
    M -->|Check bytes and bindings| R["sensor.read = 11 or review"]
```

## Outcomes

The oracle specifies the intended moves and either the expected resolved
definitions or a required decision. Score a clean result against **all**
names and stored full forms, including rewritten callers. Order, gaps
and formatting are outside this score. A clean result inconsistent with
intent counts as silent, even if it builds. Counts describe these cases,
including repeated inputs with damaged records, not rates in Garden history.

| Policy | Correct automatic | Review | Of which planner conflicts | Of which avoidable reviews | Silent | False move pairs |
|---|---:|---:|---:|---:|---:|---:|
| #800 names | 6 | 26 | 26 | 16 | 5 | 0 |
| Names with the check above | 5 | 30 | 24 | 17 | 2 | 0 |
| Infer from full forms | 17 | 15 | 5 | 5 | 5 | 3 |
| Optional move record | 11 | 23 | 11 | 11 | 3 | 1 |
| Stable IDs | 17 | 19 | 12 | 5 | 1 | 0 |

Automatic, review and silent sum to 37. All three matchers include the
check above. They can stop before the planner. Planner conflicts count
races reaching a name or rebound conflict. An avoidable review has a
known clean answer in the fixture. A false pair is a proposed old → new
mapping absent from the authored moves, counted separately even if a
later check stops the proposal. Same-name continuity makes no move pair.

- Both graph and planner stop on `weather.read` for move against fix.
  All three matchers carry the fix through a direct structural move.
  With only a text save, inference alone does. Identical moves collapse
  with or without `display`. Different ones conflict on that caller.
  Without it, both destinations survive cleanly. The three silent splits
  in the file trial are structural moves, text moves and moves with edits.
  With matching moves, independent `poll` and `trend` survive and changing
  `scale` differently still conflicts. The extra review is a real deletion
  on both sides with unrelated additions of `trend` and `poll`.
- Two identical functions moving together defeat unique body matching.
  A rename followed by an edit against the same rename needs the IDs to
  carry continuity through both revisions. Two different body edits still
  conflict. A move under a nearer `offset` must keep calling the original
  one. A record for the unqualified, rebound text failed replay. An
  unchanged call captured only after merge triggered #800's rebound check.
- Inference mistakes a fresh lookalike for a move twice, with and without
  a forged record. Its third false pair takes an unchanged decoy while
  the actual destination has an edited body. **Even exact replay cannot
  prove intent.** The forged record names the real pins and reproduces
  every file. Trusting it applies the fix to an independent definition.
  Missing evidence leaves the name conflict. Wrong pins on either end
  (even for identical files), contradictory records and a nonexistent
  destination all stop for review. A separate replay check changes CRLF
  to LF and supplies the correct pins. It must still refuse the record.
- Deleting and recreating `read` with identical text makes Ben's fix land
  on a replacement. IDs catch it only when the deletion was seen. With a
  single opaque save every policy misses it. This is an intent error
  under the trial's oracle even though ordinary name semantics permit it.

### Historical cases

The driver extracts exact before/after slices with `git show`. Ben's
concurrent edits are synthetic. These are four of the 37 races.

| Garden change | Result |
|---|---|
| [Scene #86](https://github.com/playbit/garden/pull/86), `host.between` to `store.between` | Only inference follows the plain text move. |
| [Home #203](https://github.com/playbit/garden/pull/203), `signin` to `sign_in`, two globals and `title` | Every policy stops on plain text. Changed qualified references prevent a complete inferred prefix. Replaying the namespace move produces the historical bytes. With that editor operation, records and IDs carry the title edit. |
| [Home #30](https://github.com/playbit/garden/pull/30), `look.base58` to `std.base58.encode` with `ALPHABET` | Both authors edit the function. All policies require review. |

## Cost and machinery

Measured at `6990c65fe` on an Apple M4 Pro, pbmini1, Darwin 27.0.0,
16 KiB pages, Python 3.14.8,
host only, nice 19 alongside a two-job build. Move `weather.f0` to
`weather.sensor.f0` in a generated file of N functions. Median [min, max]
microseconds per lookup over seven batches of 100 on already resolved
pins. The guard checks both heads. Other columns match one head, excluding
the common guard, parsing, projection and merge. The record column hits
the replay cache and compares files. The last column separately measures
seven fresh structural replays in **milliseconds**, including subprocess,
ASan, UBSan and reading the proposed files. These costs describe the Python
experiment and host fixture.

| N | Guard µs | Inference µs | Record µs | IDs µs | Fresh replay ms |
|---:|---:|---:|---:|---:|---:|
| 16 | 1.85 [1.84, 1.93] | 2.57 [2.53, 2.62] | 1.29 [1.29, 1.35] | 1.45 [1.43, 1.49] | 14.08 [13.25, 14.37] |
| 256 | 16.46 [16.41, 16.67] | 10.33 [10.31, 10.42] | 8.76 [8.68, 8.84] | 22.13 [21.94, 22.23] | 14.66 [14.22, 15.85] |
| 1,024 | 63.54 [63.43, 64.06] | 35.81 [35.70, 35.92] | 33.49 [31.85, 35.38] | 95.61 [93.40, 97.16] | 16.53 [15.90, 16.92] |

- **Guard** adds set differences over names, linear expected time and
  space. Zero extra stored bytes. It needs no move matcher or replay.
- **Inference** also stores zero bytes. It adds two indexes over removed
  and added definitions, linear in names and changed full-form bytes. It
  masks a leading function name, retains qualified references and refuses
  ties. It removes the need for an editor event and ID maintenance.
- **Record** costs 93 bytes here, two 32-byte pins and two NUL-terminated
  UTF-8 names. No record costs zero. It skips body indexing and persistent
  IDs. It checks both pins, expands the prefix over N names, checks the
  endpoints and replays the entire edit against the exact resulting files.
  A later save would need more evidence or a new review.
- **IDs** cost 477, 7,353 and 29,649 bytes for the three new snapshots.
  Each map has a 32-byte pin plus a terminated full name and 16-byte ID
  per definition. These are uncompressed payloads without framing or
  sharing. The model allocates from birth revision and name, carries IDs
  through structural operations and preserves surviving names on text
  saves. Rebuilding the inverse map and scanning the base are linear.
  IDs remove similarity search and move-record validation. They require
  continuity on every write, including imports, copies and deletions.

None replaces ordering, binding verification or review of competing
destinations. For a matched move the trial reuses `edit_move` and
`edit_merge`. For production, keep suggestions advisory and IDs
experimental. Identical G inputs with absent, valid, wrong, stale or ID
metadata beside them went through separate imports. The resolved caller,
tree root, source, text and code hashes and emitted C were identical.

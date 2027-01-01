# Implementing the source graph and boot by hash

**G4.** [Install the editable desktop](running.md#use-an-installed-development-desktop)
on a separate development profile. [Next steps](#the-installed-development-garden)
[Shipped boot contract](source.md#staging-and-boot)

## Where it stands

| Shipped | Contract and evidence |
|---|---|
| S1–S3 | [Init and roles](source.md#8-init-and-the-root-function), [binary cache](store.md#the-binary-cache), [staged boot and fallback](store.md#the-boot-space) |
| L1–L3 including L3b and L3c | [Namespaces](source.md#2-the-language-namespaces-and-files), [identity](source.md#3-identity-text-code-and-source-hashes), [graph](source.md#4-the-graph) |
| L4–L5, G1 | [Merge](source.md#5-history-sync-and-merge), [finding programs](source.md#11-finding-programs), [Source operations](source.md#6-the-operations), [Mac acceptance](source.md#12-acceptance-and-open-questions) |

## Versioned project directories

**M12–13 target for new projects.** I open Weather station, change
`display/icon.svg` in a vector editor and run `display.main`. Yesterday's
revision still shows yesterday's icon. My teammate can edit a definition
in `display.g` with a text editor or by name. We see the same file.

Choose a directory as the root of an activity. The filesystem owns the
[files and their history](file_system_plan.md#versioned-directories).
Source interprets a pinned revision as G, edits it and derives immutable
[public source identities](source.md#sharing-source-by-hash). The compiler
builds the selected program. No project node type or second editable tree.

[Build Weather station](running.md#build-weather-station) currently uses
a stable Mac directory. Replace that capture with one scoped filesystem
reading. Keep the [selection digest](source.md#a-directory-selection)
for verifying the supplied bytes and the source hash for running the
program. Neither identifies the history being reviewed. Two different
merges can produce identical inputs.

### From ordinary files to a program

1. **Open.** Supply a directory grant. Names are relative to that root.
   Moving the enclosing project cannot rename its G definitions. Pin
   the language selection and exact external bindings with the revision.
   Try one ordinary document for these inputs. Updating a dependency
   is a reviewed edit. Never consult today's `main` to rebuild yesterday.
2. **Save.** Keep a namespace in one byte-exact file. Save even malformed
   text without a placeholder definition, whole-tree check or second
   Source commit. Show diagnostics. Selecting an earlier runnable
   revision is explicit. A file save alone publishes no public source.
3. **Resolve.** Bind symbolic artwork within the same revision. Include
   its immutable descriptor in the consuming definition's dependencies.
   The vector editor needs only its file grant. Keep explicit
   [Blob IDs](lang.md#blobs) exact. Test the binding before choosing
   syntax. No editable asset table or path lookup at launch.
4. **Select.** [Load namespaces on demand](source-build.md#load-namespaces-on-demand)
   from the pinned inputs. Materialize immutable objects as programs
   need them. Keep installed and published objects independently of
   the project and any temporary indexes.

### Editing a constant in one file

**M12–13 target.** In my copy of an editor I press **+** beside font
size. **View Source** shows the same change I could have typed in G.

```mermaid
flowchart LR
    P["Font size +"] -->|"14 to 15"| D["Personal draft"]
    S["View Source"] -->|"Edit FONT_SIZE"| D
    D -->|"Check exact revision"| T["Try editor"]
    T -->|"Use this revision"| R["Running editor"]
    U["Upstream update"] --> M["Review together"]
    D --> M
    M -->|"Check candidate"| T
```

1. Start from the running program's exact source. Customize a shared
   project revision on a personal branch. A source hash alone supplies
   no project ancestry. Bind the control to a known declaration in
   the project the person authorized the editor to change.
   A program receives no write access to its source just by running.
2. For `const FONT_SIZE int = 14`, replace only the checked literal.
   Preserve comments and spacing. For a computed value, show the
   expression and offer to edit it or explicitly replace it. Recheck
   the draft and save against its base. On a race keep the draft,
   reopen and locate the declaration again. Never reuse stale offsets.
3. [Try the exact result](#run-a-draft-locally) with separate data.
   Keep the current program usable through failure. Saving, publishing
   and choosing a replacement remain separate actions.
4. [Review an update](#keeping-personal-work-across-updates) that fixes
   a bug and changes the same default. Keep my size and take the fix.
   Reopen after restart. The control and source must agree without a
   second preference store or a settings merge path. If the update
   removed the definition, show that change instead of recreating it.

An [example outside Home](source.md#changing-constants-with-controls)
does this for one file: the control and the text are one draft, the
frontend gives the checked value and exact range, and a draft can be
tried, saved against its base or merged with an update. In Home the
[text editor](home.md#several-versions-of-one-project) has the same
controls for a file on a branch, **Try It** tries the saved revision and a
review takes a branch's sizes into Main. Left are using a kept revision in
place of the running one, and a way from a running program's window to the
constant behind what it shows.

The [host test](../lang/test/edit_test.c) already replaces a checked
range in a pinned palette. [Project review](source.md#reviewing-two-revisions)
has the text and the checked value of each constant that a change touched,
in all four revisions. Home does not show them yet.

| Edit | What review shows |
|---|---|
| Change [`ACCENT`](home.md#trying-g-constants-in-home) from `0x2F6FD0` to `0xFFD400` | `HIGHLIGHT` changes value too, though its text stays the same. That is a consequence, and no extra edit or conflict. |
| Rewrite `14` as `7 * 2` | The expression changed. The checked value stayed the same. The expression is kept. |

Use the checked values for display. Keep text review available when
a value cannot be checked.

### Preserving a reference across a structural edit

In `x.g`, define `fn a -> int = 1`. In `x/mine/sub.g`, define
`fn e -> int = a ()`. Add `fn a -> int = 9` in `x/mine.g` through
Source. The existing call must still return 1.

```mermaid
flowchart LR
  A["Add x.mine.a"] --> S["Source preserves the existing call to x.a"]
  S -->|"Create x/mine.g"| G["One filesystem edit group"]
  S -->|"Qualify the call in x/mine/sub.g"| G
  G --> R["Pin the new directory revision"]
  R --> H["Rebuild with the original caller hash"]
```

Resolve against the original tree. Write `x.a ()` in the caller, as
[today's export](source.md#2-the-language-namespaces-and-files) does.
Check the base and grants for the whole edit. On a stale base, denied
caller edit or interrupted publication, expose no partial refactoring.
A standalone text save adding the nearer declaration can instead make
the unchanged spelling call `x.mine.a`. Show that change in the semantic
diff. An index cannot secretly give identical inputs different meanings.

The [host model test](../lang/test/edit_test.c) exercises the
[edit planner](../lang/edit.h) against immutable files. Run
`gmake _build/graphtest.ok` on the Mac. The reader must supply a complete
resolved unit and be able to read it again with proposed bytes overlaid.
A partial read cannot prove that every caller was considered.

```mermaid
flowchart LR
  P["Pin with e calling x.a"] -->|add x.mine.a| T["Try the new file in memory"]
  T -->|"a now names x.mine.a"| E["Splice x.a at the call"]
  P -->|"original full form of e"| V["Compare every old definition"]
  E -->|read both files again| V
  V -->|same bindings| G["Two replacements conditional on the pin"]
```

The planner copies byte ranges from the original files, including free
comments and whitespace. It uses the graph's move rules to compute the
expected full forms. An in-place rename keeps its position. A definition
moved to a different file takes its attached comments and goes last.
A namespace move includes nested G files and binary leaves. If a local
hides a new qualifier, retry with `@`. Refuse an edit whose result cannot
be verified. A semantic diff compares full forms by name, so it shows
`@x.a` changing to `@x.mine.a` even when the caller's file did not change.

Only the fixture currently supplies pins and simulates publication.
The filesystem must map paths at that pin to the observed entries,
check grants and publish the whole group conditionally. The planner
keeps no session, ref or binding table between calls.

### Branches and checkpoints

**A review proposes a change to a particular revision. Its result is
ordinary work.** Customize forks the selected revision. A checkpoint
keeps it fixed. Use [one filesystem history](file_system_plan.md#branches-in-one-history)
for both. The filesystem retains the inputs and publishes the result.
Source proposes G edits. [Home](home.md#3-threads) lets people decide.

Anna and Ben both start at Weather 100. Both move `weather.read` to
`weather.sensor.read`. Anna adds `trend`, Ben fixes `poll` and they
change `scale` differently. Main advances to A3. While Ben reviews B2
against it, Anna continues to A4.

```mermaid
flowchart LR
  W["Weather 100"] --> A["Anna A3"]
  W --> B["Ben B2"]
  A -->|"Main advances to A3"| R["Review A3 and B2"]
  B --> R
  A --> L["Anna keeps editing A4"]
  R -->|"Resolve scale and run"| C["Checked candidate"]
  C -->|"Main still selects A3"| M["Main includes A3 and B2"]
```

Pin the source and target heads. If the target already includes the
source, finish without a write. If the source includes the target,
fast-forward to that exact revision without rebuilding it. Otherwise
use a verified common base. Stop for missing or ambiguous ancestry.
Preserve both inputs. Apply the [file rules](file_system_plan.md#editing-and-resolving)
and [three-way G merge](source.md#5-history-sync-and-merge).

Keep the common move once, take `trend` and `poll`, and ask about
`scale`. A clean result can publish directly. For work requiring a
decision, open an ordinary editable branch. Retain the base, both inputs
and outstanding decisions outside the program tree. Bind decisions to
the exact alternatives and recheck the candidate after edits. Keep
conflict markers out of G. Incomplete text stays editable.

Ben can run the candidate, ask an agent to change it, share it or resume
on another machine. Running it settles no decision. Record both inputs
as parents of the resolution even when choosing one side's bytes.
Only after all decisions are settled can Main advance to the exact
reviewed result. Check the reviewed target heads at publication.
Repeating the merge of B2 does nothing. A4 remains for later review.
If Main has advanced, keep the candidate, compare it to the new Main
and review again. Reuse decisions only where the reviewed inputs
still match. An offline advance learned later remains an alternative.

#### Matching refactorings

Use names. If both sides remove the same definition and each adds a
name absent from both the base and the other side, show the deletion
and both sets of candidates for review, even without a caller. Keep
ordinary delete/edit conflicts. Identical moves collapse. A person can
confirm a proposed move and the editor can replay it and verify bindings.

The [move study](measurements/refactoring.md) found that even exact
replay can apply a fix to a lookalike. Treat similarities and editor
hints as suggestions only. Avoid permanent definition IDs and a move
log. An opaque save that replaces a definition under the same name
with identical text leaves no evidence of that intent.

#### What the planner does today

The [three-way planner](../lang/edit_merge.h) takes the common ancestor
and two complete pinned readings. The filesystem supplies ancestry and
retains the pins. A missing ancestor stops the merge. Match definitions
by full name and free comments by bytes and occurrence. Compare both the
original spelling and the full form. The spelling keeps formatting edits
visible and the full form catches changes in lookup. Merge the namespace
comment and spaces between entries separately. Use the graph's
[order merge](../lang/order.c) with the lower revision first.

```mermaid
flowchart LR
    B["Base a = 1, b = 2"] --> L["Left a = 10"]
    B --> R["Right a = 11, b = 20"]
    L --> C["Conflict on a"]
    R --> C
    C -->|choose left a| M["a = 10, b = 20"]
    B --> T["Late a = 12"]
    T --> N["Reopen a with both alternatives"]
    M --> N
```

The planner handles one conflict at a time. [Review](source.md#reviewing-two-revisions)
reruns it to list all questions and bind decisions to their alternatives.
Clean changes survive recomputation. Check every selected full form,
including callers in untouched files. Resolve a rebound by disambiguating
the caller and reviewing again. Changed binary leaves require a file-level
decision first. Show [changes saved together](file_system_plan.md#what-must-stay-together)
as context. A storage transaction alone cannot decide which edits to take.

### Develop Garden as a project

For [D0](system.md#d0-one-change-through-garden-alone), seed the Garden
project once. Include the tracked source, documentation, assets, fixtures
and build definitions. Exclude credentials, host build products and
personal state. Bind the G source root, language, dependencies and asset
paths to one directory revision. Keep the distinction between the review
revision, the [selected inputs](source.md#a-directory-selection) and
the program's source hash. A test result stays with the revision it ran
even if an agent saves again. Run the reviewed revision before accepting
it if the merge changed the inputs.

[`garden project import`](home.md#agents-in-a-projects-branch) does this from
a directory, and `garden thread export` writes an exact revision back.

**Review in Garden.** An agent [asks for review](home.md#agents-in-a-projects-branch)
from the branch's conversation. Keep the request with its base, proposed
revision, target, explanation and test evidence. The unit of review is
the whole project change, including assets, documentation and deletions.
Use the source graph to show changed definitions and callers. A function
hash alone cannot identify the change. [Garden's own tree](measurements/project-review-tree.md)
can now be reviewed through **Apply Changes** in Home.

**Target.** Let another person with access open the proposal by link,
comment on the exact change, try it and request a revision. Keep earlier
comments and results attached to what they saw. A new save can supersede
a proposal without silently moving its approval. Retain the inputs and
discussion through restart and independently of an agent's permission to
keep working. Check the [target heads at publication](#branches-and-checkpoints).
Only a person with authority on the target can accept. Reuse project
history, conversations and review. Once collaborators can do this across
Gardens, the entire review and merge can stay in Garden without any text
export, Git hosting or second review database.

**While GitHub holds upstream**, use a single integration checkout. Import
a known commit as the project base. Edit only the Garden branch. [Carry the
reviewed revision to Git](running.md#send-a-garden-revision-to-git) with
[garden-git.py](../tools/garden-git.py), which commits the exported files
as they are, on the commit they started from. If upstream moved, keep
the proposal, take the merged candidate back into Garden, and review and
run it there. No live two-way mirror or Git credentials in a test.

The [wrapping pilot](https://github.com/playbit/garden/pull/1112) reached
a review request through `garden mcp project`. Next demonstrate a person
starting and completing the [whole exchange in Home](home.md#daily-work-in-a-project).
Retire the Git handoff for projects whose upstream moves to Garden.

### Acceptance and retirement

- Review Weather on two installed Gardens. Interrupt the review, resume
  on the other replica and run the exact candidate with its edited icon
  without a Mac directory. Check a late source save, a changed target,
  a third offline head and a repeat merge after restart. Recover both
  parents. Neither preview nor merge changes the installed boot choice.
- Start with Weather station. Have `display.main` use the icon,
  `const FOO int = 123` and an exact library. Include an unused definition
  and a private sibling. Changing the icon must preserve unrelated
  definition hashes. Drop indexes, restart and compare
  bytes, diagnostics and hashes on another instance. Check
  [function and namespace publication](sharing_plan.md#share-a-function-or-namespace).
- Exercise the shadowing case, a move with callers and two offline edits
  within one namespace. Compare with the existing graph operations.
  Repeat on a real [installed Home](#the-installed-development-garden)
  change before moving the editable system over.
- As each project moves, stop advancing a parallel Source ref, meeting
  per-replica refs and writing a Source working root or namespace tree
  solely for draft recovery. Retire dedicated Source merge sessions
  once an ordinary branch can resume an interrupted review after restart.
  Use branch history for log and merge bases.
  Retire Home's fixed project-ref list as ordinary entries take over.
  Keep structural merge, published symbols, existing pins, boot choices,
  the host mirror and [stored readers](store.md#the-source-graph) for
  their callers.

## Sharing and boot from a source root

Shipped by hash. See [direct references and retrieval](source.md#sharing-source-by-hash),
the [Pong test](../lang/test/graph_test.c), [two-instance transfer](running.md#share-a-program-between-two-gardens)
and [shared boot](running.md#boot-a-shared-g-system).
[Clean-Mac qualification](sharing_plan.md#first-acceptance-test) remains.

- **Publish a symbol.** Advance an owned name only after its target is
  available. Resolve it once for Add and compare its head on a later pull.
- **Boot by symbol.** Resolve the selected name once and use its hash.
  Boot a root naming Home without individual role arguments. Change Home,
  advance the symbol and show that the earlier root still boots by hash.

## Keeping personal work across updates

**Milestone 12.** [Walk through an update](source.md#updating-garden).
The [development profile](running.md#keep-a-development-garden-on-this-mac)
and [checkout import](running.md#update-development-source) work locally
without an account. Keep the mirror and its `.base` separate. The
[guest test](../tests/source-update.py) exercises interruption and
recovery with compatible source.

[Structural commits](source.md#structural-commits) let a personal caller of a
[retired builtin](source.md#when-the-language-changes) merge with an update.
Check the saved revision to find the missing target. The guest test also
covers a draft that the new head fixes and a resolution across restart.

1. **Try the customized desktop.** Use the [G4 acceptance test](#g4-the-root-function-in-the-language).
   Test a host upgrade separately from a ref change. A store can
   open even when the new compiler rejects old source. Do not assume a
   previous build can read data after an incompatible write.
2. **Obtain published history.** Replace checkout import with an owned
   [published name](#sharing-and-boot-from-a-source-root). Fetch the
   reviewed commit and the history needed to find the common base.
   Check identical commit identities on two machines, a moving name,
   missing ancestry and [independent activation](machines_plan.md#one-garden-across-many-instances).
   Stop on missing history before merging unrelated trees.

### Structural commits

[Discovery](source.md#11-finding-programs) checks only the chosen function.
[Measurements](measurements/source-programs.md)

1. **Expose source identity independently.** When a named definition
   fails to type-check, reuse the source hash in the graph listing.
   Exercise a broken shared dependency, an unaffected program and an
   older pin. Keep sharing editable history separate from publishing
   a runnable program.
2. **Measure named builds** alongside the directory reader below. A
   stored definition already has a source identity and recorded edges.
   A directory of editable files still needs name resolution.

### Measuring namespace loading

Run three independent comparisons toward
[D0](system.md#d0-one-change-through-garden-alone). Keep the
[existing reader](source-build.md#preparing-source-in-g) as the control.

| Comparison | First input | What to establish |
|---|---|---|
| G preparation | Existing immutable frames | Discover files on demand. Compare file-local syntax with extending one selected unit. Test alias chains, nearer names appearing or disappearing, cycles, constructors, implicit edges and [error scope](source-build.md#load-namespaces-on-demand). |
| Project reads | One pinned filesystem revision | Supply ordinary scoped lookups and reads. Run a small root from a project beyond the current whole-tree limits without framing the project. Exercise external bindings, changed artwork, a concurrent save, a conflicted read and restart. |
| Stored names | A ref or draft pinned once | Walk namespace entries to the selected source hash and reuse the [verified closure reader](../lang/share.c). Compare with [whole-tree reads](../apps/source.c), including missing or inconsistent records, older pins, retired builtins, persistent initializers and children. Establish which stored forms support direct lookup. |

The project reads have [measurements](measurements/pinned-namespace-reads.md)
and [rules for the caller](source-build.md#reading-from-a-pinned-folder). The
prototype pins external bindings as names and hashes. It does not fetch
their definitions or build the prepared program.

Compare canonical records, source and code hashes, requirements, diagnostics
and executable bytes under the same compiler and target. Account for the
intentional change to unrelated errors separately. Check Hello, Sketch,
Home, the compiler and a full batch. Record bytes actually read, tokens
retained at peak, peak memory and elapsed time cold, repeated and after
an edit. Add unrelated files while holding the requested program fixed.
Count capture and transport separately from parsing.

**Stored names, measured.** A direct lookup gives the same programs from sound
records and [cuts Hello's build after an edit from 1,338 to 23 ms](measurements/stored-names.md).
Refusing every inconsistent record takes the G frontend's own name lookup,
written again in C. The prototype's copy still missed two kinds of record.
Keep whole-tree reads for named builds until the G
frontend can resolve names in a stored tree, then delete them with it.

#### G preparation, measured

[The prototype](measurements/demand-preparation.md) built the same binaries
as the whole-tree reader for all 381 programs of `src/`. Extend **one
selected unit**. A file is parsed once into it, and its numbers stay.

```mermaid
flowchart LR
    W["Walk a definition of sketch.main"] -->|"std.ui.windowon: std not listed"| Q["Queue the directory and go on"]
    Q -->|"end of the walk"| S["List and parse all that was queued"]
    S -->|"walk it again"| W
    W -->|"nothing queued"| R["Write its record"]
```

What a walk finds after its first unknown name is a guess. It may queue a
file, and binds and refuses nothing. A chain of types is followed to its end
before the next walk, so that a long body is not walked once for each file.

A lookup asks for a directory's names or one file's bytes, and nothing else.
It asks before it can take a name for absent, so it never reaches an outer
name past a namespace that is unread or refused. A caller that reads one
pinned revision can answer the same two questions. It lists a directory as
a namespace only when somewhere below it is a `.g` file whose path spells a
[name](lang.md#namespaces-and-files). A folder of only notes or artwork would
otherwise hide an outer name. Such a reader has to look below each folder to
know. The prototype cannot ask that about one folder when a lookup reaches
it, which would be cheaper.

| To land it | |
|---|---|
| Change | `prepare.g`, the lookups in `snapshot.g`, `bind.g` and `unit.g`, the notes of `resolve.g`, how the compiler cell holds the records in `guest.g`, and the fresh unit in `tools/compiler/batch.g`. The format of the records stays |
| Remove | The pass that parses, declares and types the whole tree before the first root. Its tables with an entry for each token stay, now as large as the limits |
| Size | 663 lines added and 218 removed in the compiler and `/batch`, without 519 added and 29 removed in tests |
| Decide first | A build with `tools/native-build.py` alone no longer reports an error in a file that it did not read. `gmake`, `tools/programs.py` and the host tests in CI still run `lang check`, which reads every file. Should `shop.art.main` be refused when `shop.g` is broken or has a definition `art`? It is as soon as it uses any name from outside, such as `print`, since that lookup reads `shop.g`. A `main = {}` builds |
| Fix first | An empty program needs 184 MiB and not 104, since the tables are sized for the limits. Types and aliases in chains through many files take about 2.5 times as long as before, 33 to 47 ms in the worst cases made |
| Leave | The framed capture and its 40 MiB, until project reads replace it |

**Remove with the last caller.** A local run should need no whole-directory
copy, global token numbering across unrelated files or project-sized
parser tables. Retire whole-tree reconstruction for named builds when
verified direct lookup covers them. As directory editing replaces graph
editing, remove the retained browse tree and its reparse and invalidation
paths once browsing and review no longer use them. Preserve the stored
data contract, whole-project operations and explicit transfer formats.

### Reading a whole tree file by file

**D0 and M14 design.** I add games to Garden's tree for years. Importing
it, renaming a function and asking who calls it keep working on a 2 GiB
machine. The tree is never too large because of the code in its functions.

[Loading on demand](source-build.md#load-namespaces-on-demand) lets one
program run from a tree of any size, and [a prototype does it](#g-preparation-measured).
Some operations must still visit every file: an import, an edit,
`find --refs`, a merge, a whole check. Today each of them [holds the whole tree at once](source.md#a-write-is-an-import) as
tokens and syntax, which is what the [tree limits](source.md#4-the-graph)
bound.

**Hold what every file declares and the body of one.** In `src/`
[declarations are 12 % of the tokens](measurements/source-declarations.md).
With the largest file beside them the most in memory is 442,000 tokens,
against 2,452,458 for the whole tree.

```mermaid
flowchart TD
    F["Files of the tree"] -->|"1. one at a time, bodies dropped"| T["Declarations<br/>names, kinds, constructors, signatures"]
    F -->|"2. one at a time, in full"| B["Bind this file's definitions"]
    T --> B
    B --> W["Text, its hash, direct references"]
    W -->|"text written, file dropped"| R["Reference table of the whole tree"]
    R -->|"3. hash groups, callees first"| O["Objects and namespaces that are new"]
```

For example, `games/pong.g` calls `physics.speed ball`. Pass 1 leaves
`fn speed b Ball -> f32` in memory. Pass 2 reads Pong again, binds the call
to `games.physics.speed` and writes the definition. Pong is dropped before
the next file is read. `speed` may itself call something in Pong. Pass 3
needs only the table for that.

1. **Use the resolver as it is.** It asks the other files for a name's
   kind, its owner, its constructors and a callee's parameter types, and
   never for a body. Parse a declaration into the ordinary nodes without
   its body. After each file go back to the mark where declarations end.
2. **Keep the stored bytes.** Definitions, groups, namespaces and their
   hashes must equal today's for every tree that fits. Report diagnostics
   in the same order. Move the session only after pass 3 has succeeded.
3. **Keep the import stream's text, not its syntax.** Both passes read the
   staged pieces. Refuse a file that changes between them.

**An edit starts from the records.** A [stored definition](source.md#4-the-graph)
has its text's hash and the name and hash of everything it refers to. Its
text names definitions from the root, so adding a nearer one cannot change
what it means. Nor can a changed parameter, since a stored text spells every
constructor. Read the records of the working root into the reference
table, without their text. Then parse the edited text with the heads of what
it refers to, and only the stored texts whose references can have changed:

| The edit | Stored texts to read again |
|---|---|
| Changes a body, a signature or a value | None |
| Deletes a definition | None. Its callers keep their text and lose the reference |
| Adds a name | Those with an unresolved word spelled like it, or a builtin it now hides |
| Changes an enum's constructors | The direct referrers of that enum, and unresolved words as above |
| Moves a name or a namespace | The direct referrers of what moved |

Then run pass 3 over the whole table. It hashes the 5 MB of records that
`src/` has, so there is no second rule for which hashes an edit reaches.
Finding the unresolved words scans the stored text a definition at a time.
Add no index until that scan is measured and too slow. The table is made
from the store on each operation and can be dropped at any time.

**Records alone do not prove a tree.** A prototype that built programs from
them [accepted some that leave out a name their tree defines](measurements/stored-names.md),
and an older definition kept as text only records no references. So the first
use of a tree that this Source did not write itself binds every text once,
a file at a time, and compares the references it finds with the records.
Step 2 takes that prototype's cases for its acceptance. Named builds keep
their whole read until the G front end can look names up in a stored tree, as
[decided there](#measuring-namespace-loading).

**Other whole-tree operations.** `find --refs` reads the table, then the
text of each match. A merge compares two sides and a base by name and
hash, and parses only what it changes. A review holds three whole readings
beside the graph's own today. It is the first to run out of memory in 2 GiB,
[by estimate](measurements/source-limits-doubled.md#a-review-of-gardens-own-tree)
once Garden's tree has a quarter more G. A whole check takes one program at
a time through the verified closure, then each definition no program
reaches. Keep [what it verifies](source.md#structural-commits).

**What still bounds a tree.** The names it declares and their signatures
stay in memory. On 2026-12-31 `src/` had 16,929 of the 65,536 names a unit
can hold and 720 of 2,047 namespaces, and gained about 560 definitions a
day. With their constructors, names run out in the second half of March
2027. Raise both limits in step 1, as far as the memory of a 2 GiB machine
allows. A name costs an entry in a few tables and no syntax. A file still
has to fit beside the declarations.

| Step | Done when |
|---|---|
| 1. Import in passes | The same root hash and objects as today for `src/`, its earlier revisions and the language fixtures, and the same refusals. Four copies of `src/` under separate names, 68,000 names, import on a 2 GiB VM. Cut an import at each stage and find the old session. |
| 2. Read from records | `list`, `show`, `find` and `hash` print the same bytes. Remove the kept tree. |
| 3. Edit from records | Random puts, deletes, moves and places give the root that importing their export gives. Plant a mistake in each row of the table above and see the test fail. |
| 4. Merge and check by program | The same conflicts, merges and diagnostics. |
| 5. Remove the whole-tree unit | No operation makes one. The source cell stops [setting tables aside](source.md#a-write-is-an-import) for the largest tree when it starts, so its memory follows what a person works on. |

Measure import, one put, a rename with many callers and `find --refs` at
each step, with their peak memory, on `src/` and on the four copies. An
import parses every file twice. Accept that cost if the time an edit takes
goes down.

Share the first pass with [loading on demand](#g-preparation-measured) where
it fits. That prototype keeps each file it reads whole, bodies included, which
is 603,949 tokens for Home and all 1.7 million for a batch. The
[G reader](source-build.md#preparing-source-in-g) holds the whole tree too,
so the build outside Garden needs step 1 as well.

**To decide before step 1.** Source reads with the C front end and the
build with the G one. Building step 1 in both keeps one behavior and costs
the work twice. Building it in G alone first needs Source to import
through the G reader. Start in C, where the limit is met first, unless
Source moves to the G reader before then.

## Run a draft locally

**G4 acceptance.** Boot Home with `service=0` and the guest compiler.
Edit a graphical program, save the draft and run it alongside the
original without committing. Select the entry from the exact draft
tree or report that it changed. Move the ref while preparation is
in flight. Verify [Show Source](system.md#developing-garden-in-garden)
opens the selected revision. Introduce a compile error, show the
diagnostic in Home, fix it, run again and reopen the draft after restart.

Reuse [checked preparation](#preparing-the-selected-function) and the
caller's typed launch. Preserve existing funding, permissions, data
identity and completion for managed clients. A preview gets separate
data. Keep external CLI and MCP starts working. [Home’s Run](m6.md#3-the-gateway)
now uses a checked guest START. Keep the exact tree for a draft preview.
Named starts still use labels for navigation and targeted runtime restarts.
Compare the [runtime editor](home.md#editing-the-shared-runtime) with
the same selection and targeted restart before keeping a separate workflow.

## Launching an unfamiliar program

**G4 and milestone 13.** Compile a launcher first. Give it the source
hash of a function written later. It can [construct a whole argument](system.md#what-a-program-needs)
of a type it already knows. Keep that path independent of the spelling
and delivery of [entry parameters](lang.md#cells).

### Establish what the caller can supply

Follow [the binding rules](system.md#bind-a-shared-program). Exercise
real messages as well as type matching. An attached comment can change source
identity while an opcode defined elsewhere can change without affecting
it. Support a reviewed equivalent explicitly or write an adapter in G.
Refuse an unsupported contract.

### Preparing the selected function

**G4 and milestone 13.** Open [Sunday Morning](sharing_plan.md#opening-software-received-from-another-garden)
in an unchanged Home. [Prepare explicitly](system.md#preparing-and-starting-software)
before acquiring the file grant. Carry the exact choice from the checked
source through typed spawn. Retain the same result to boot or reopen offline.

```mermaid
flowchart LR
    H["Entry H and expected declaration"] --> S["Check selected source or reuse verified evidence"]
    S -->|"Code P and toolchain T"| K["Reuse or build from this snapshot"]
    K -->|"Exact bindings and dependencies"| A["Verified selection"]
    A -->|"cap prog OpenFile"| F["Recheck file, revision and opening hash"]
    F -->|"Fresh scoped OpenFile"| M["Start Music Box"]
    A -->|"For a root"| B["Retain for boot on this instance"]
```

**Today.** The [Home walkthrough](../tests/home-drawings.py) starts
the named volume and opener without preloads. The [pinned query](source.md#sharing-source-by-hash)
reuses the declaration and P checked for H on the live pin. On a later
[spawn miss](source-build.md#where-a8g-and-g2-meet) only P may reach
[Source](../apps/source.c), which can search pins, main, drafts and
old commits to rediscover the function Home just chose.

**Return the chosen entry.** [Build the pinned snapshot](source-build.md#selecting-a-runtime)
on a miss. Check pin validity, authority, expected declaration and
target even on a hit. Bind H and the approved result to the same
reply. Home borrows the [program capability](system.md#program-capabilities-in-g)
for each start with fresh grants and can drop it immediately afterwards.
Keep reusable preparations with the service. A source pin alone need
not keep executable RAM resident.

Both the [live pin measurements](measurements/live-pin.md) and the
[checked launch study](measurements/checked-launch.md) show zero full
walks and compiler jobs on warm reopen. Preserve that result and the
previous view on refusal under both cache key policies.

### Acceptance

1. Open a photo from Home and from Files with the same editor. Test a
   cancelled selection, a revoked grant and a renamed file. Move the
   publisher's ref during selection. Run the approved revision or stop.
2. Give the unchanged launcher a second editor with private resource
   types and the same public entry protocol. Run both by source hash.
   Keep a prepared [checked START](source-build.md#selecting-a-runtime)
   to one turn and a warm hit to zero builds.
3. Try an unrelated same-shaped declaration and an incompatible
   executable. Check recognition and admission separately. A changed
   binding must never inherit a grant just because two fields fit.
4. Give the launcher an unfamiliar `Drawing`. Explain the missing
   protocol. Then launch [standalone Sketch](running.md#sketch)
   by its own hash. Supply only a scene connection. Its verified
   closure brings the drawing code along. Check independent launches
   and offline replay without preloading another Sketch program,
   adding a provider to Home or introducing a special display role.
5. Exercise an empty entry, a live byte stream and a known request
   containing optional endpoints. Distinguish absence from a required
   empty message. Refuse unsupported transfer shapes explicitly.
6. Run the [two-Garden opening test](sharing_plan.md#opening-software-received-from-another-garden).
   Change the file during preparation and refuse a mixed revision.
7. Reopen a saved drawing across a [scene protocol change](m4.md#outline-and-state-changes).
   Exercise the retained build and a rebuild of the pinned closure on
   the newer display. Check Sketch palette hover and, separately, the
   original Gallery's image crop on press. Try a collection writer on
   the older display. Check [refusal and handover](system.md#replace-a-view)
   without changing the program hash, artwork, file contents, revision
   or working view.
   Reopen the matched earlier system offline without rewriting the drawing.

**Scope.** Keep application-specific assembly in authored G. A generated
intermediate program can add a build, change the data identity of the
child and require delegation the original caller lacks. Keep it out
of the normal launch path. Defer field enumeration, an opt-in argument
wrapper and dynamic packing until a concrete use cannot be served by
a conventional entry or an ordinary G adapter. No parallel manifest,
provider registry or protocol identifier scheme is needed for this trial.

## Retiring the executable catalog

**G4 production sequence.** Implement [executable lifetime](system.md#executable-lifetime)
for ordinary launches and [installed roots](#separating-the-root-from-the-foundation).
Capacity should depend on live resources and the size of a selection,
independent of how many programs have run since boot.

**In place.** [Staging](../apps/init_build.h) and
[managed starts](source-build.md#where-a8g-and-g2-meet) resolve checked
requirements to direct indexes. Bedrock can borrow a Program for a
[child](../bedrock/program.c) or an [independent root](../bedrock/cell.c).
The handle alone selects the entry. Supply the structural argument hash
and leave the code field zero. Bare P lookup for selected callers is
limited to reachable entries. [Live ownership](system.md#executable-lifetime)
already handles a surviving child and different workers under identical
entry bytes. [Managed boot](system.md#managed-boot-v4) retains the
checked masks, opens Programs and projects a separate selection for each
service. Both first cells [open the approved selection](../cell/selection.h)
and borrow a Program for independent start. [Measured v4](measurements/retained-boot.md)
retains direct masks in the existing header with P beside B for the
collector and privileged recipients. The packed catalog stays outside
the graph. Archived v2 and v3 owners still run their original choices.

The [G interface](lang_plan.md#starting-a-prepared-child) borrows an
exact Program. The [guest test](../tests/start/typed.g) covers transfer,
refusal, repeated starts, cancellation and a surviving child.

[Bare launches](../tools/selection.py) use the checked requirements
for each host root. The [two diamonds](../tests/start/bare.py) can bind
different workers. Native fixtures with the same test P get separate
self edges. An installed root refuses test inputs.

**Remaining work**

1. **Move dynamic callers to explicit preparation.** Start with
   [Home's opener](../src/sys/home/drawings.g). Return a live entry
   from checked preparation instead of converting H to P and searching
   again. Keep the service out of the transfer of the file grant.
   Open two unfamiliar editors, cancel during preparation and exercise
   a changed file. Supply the desktop supervisor with
   `opt cap prog rchan llm.Grant` in place of the configured model hash.
   Keep the weights outside the desktop closure. Test both configurations
   and Home replacement. Stop preparation before starting a declared child.
   Preserve explicit CLI starts by code hash as caller-requested lookups.
2. **Replace indexed setup in init.** Move service, resource and raw
   load fixtures that still supply numbered programs to prepared starts.
   Keep public asset binding with init. Delete the remaining catalog
   cache pins, indexed asset masks and retries, `PROGRAM_ASSETS` and
   the global program array and lookup with their last callers.
3. **Delete privileged resolution with its last caller.** Remove
   `PROGRAM_RESOLVE`, `SYS_BOOT_PROGRAM_REQUEST`, Bedrock's reply
   allocation, init's `target_request` handlers
   and the [compiler and runtime wait](lang_plan.md#starting-a-prepared-child)
   together. Drop any miss status used only for retry. Keep explicit
   staging and build requests. [Global exits](cells_plan.md#23-retire-global-exit-reporting)
   and their reserved queue slot can retire independently.

**Collection.** Mark every digest in a saved selection directly, plus
its runtime and asset backing. No walk of child edges is needed for a
complete saved table. Live resident holds can survive eviction of
the build rows. Managed boot no longer needs a publication mirror
or marking rule for permanent catalog holds. Keep marks for ordinary
pins and legacy readers. Before deferring image loads, prove the
backing remains available after collection without a running service.
Compare the charge of unused children against first-use cost before
adding paging or a cache of otherwise unused selections.

**Release checks.** Use the [lifetime study](https://github.com/playbit/garden/pull/419)
as a control. Keep two early cells while starting 30, 40 and 1,000
distinct revisions in succession. Collect, then check the delayed
worker's actual result. Exceed 16 concurrent images with sufficient
resources. Run two approved choices with identical entry bytes and
different workers side by side. Test a received P, refusal outside the
reachable set, parent exit, cancellation, abandoned replies and
collection between preparation and start. Check every final charge.
Measure cold and repeated starts, copies, seals, lock time, peak and
final bytes and compiler jobs. Compare [offline boot](measurements/g4-install.md)
and verify asset access after filesystem recovery.

## Finding programs

**Milestones 12–13.** [Open a program or a drawing](home.md#opening-work-and-programs)
without registering an application. A namespace's `main` is its default.
Allow explicit selection of another entry such as `paint.open`.
Resolve a moving name once, hold the chosen revision through launch
and [supply the argument in G](system.md#what-a-program-needs).

1. **Browse definitions.** [Home](../src/sys/home/real.g) uses
   `find` for names and `--refs` for incoming references on inspection.
   [Guest measurements](measurements/source-find.md). Try showing a
   namespace's default entry in its parent listing.
2. **Inspect without building.** List installed pins by stored identity
   and name without checking every program in [the list](../lang/share.c).
   [Installed browsing](source.md#sharing-source-by-hash) now does this
   even beside a broken pin. [Measurements](measurements/source-installed.md)
   For running cells prefer the entry source hash
   captured at launch. Retire path guesses and Home's global list of
   program names as their last consumers move. Show unknown provenance
   honestly.

## Where they meet

### G2 Building inside Garden

Shipped. [Build protocol](source-build.md) · [Cache test and measurement mode](../tests/build-cache.py)
· [Workspace](measurements/g2-build-workspace.md) · [Cold and warm starts](measurements/g2-init-cache.md)

[Image programs](running.md#g-programs) come from the same compiler. Extract [validation without C output](native_compiler_plan.md#1-check-without-emitting)
for checking, sharing, review and asset discovery. Preserve the program
and argument identities that Source checks independently.

### G3 The loop, end to end

Shipped. [Label replacement](source.md#replacing-an-app) ·
[100-edit MCP test](../tests/label-replacement.py) · [Results](measurements/g3-label-replacement.md)

### G4 The root function in the language

**Milestone 12, toward milestone 14.** In Home I change
`sys.home.frame.BAR` from 24 to 36 and [run the draft](#run-a-draft-locally).
Only the preview changes. I commit, choose **Use this system on…**
and select **This instance**. I keep working. After restart the real
desktop has the taller bar. I can return offline to the previous
compatible desktop and reopen my newer document, source edits and
unfinished draft.
Drive the UI on one store without host commands between steps.
Run this with the native-built image, including a direct child needed
only after restart. Verify that the image and a local rebuild supply the
same direct requirements without invoking the C backend.

Choosing **RPi5-a** instead changes only [that installation](machines_plan.md#managing-an-instance).
Sharing source or advancing my personal branch leaves every boot choice alone.
If I already prepared the reviewed root for RPi5-a, send its
[exact result](sharing_plan.md#reusing-a-build-from-another-machine)
with the request. The Pi must be able to return to it offline after
the builder and all its cache entries disappear. Retain each complete
executable, selected runtime and reachable assets, including any
[generated data](shared-code.md#generated-data). A dedicated build
should omit unused desktop assets. Reopen without unrelated programs.
Check that rollback restores the old asset versions. Exercise the first
[delayed start](system.md#retaining-a-selection) after collection
and rollback. Check the worker's actual digest and refusal of a
sibling outside the caller's reach.

**Today.** `./run.sh dev` boots checkout binaries and bypasses the slots.
[`./run.sh dev installed`](running.md#use-an-installed-development-desktop)
seeds a separate profile once and reopens its selected system.
A [verified desktop](running.md#boot-a-local-g-system)
on confirmed current can [stage and choose a reviewed build](../tests/live-stage.py)
while applications run. Home can [request local review](running.md#boot-a-local-g-system)
of a commit on main. The operator approves preparation and selection
through the CLI or on the [Pi's local review screen](running.md#edit-and-restart-the-pi-desktop-locally).
First installation uses management.

#### The installed development Garden

**First personal installation.** Give the person one stable, signed
[Garden.app](vzrun.md#9-gardenapp-by-itself) and a dedicated profile outside
all checkouts. Keep earlier disks and development profiles intact. Point
the Dock, bundled CLI and agent service at the same installation. Verify
[vault access](vault.md#unlocking) with the provisioned app identity.
The person signs in through Home. Check restart online and offline.
Account presence alone does not restore files. Seed Garden's own project
from one known revision and reopen it without a checkout.

**Next compatible update.** Today a changed bundle disk version offers
replacement. Keep the same profile directory, disk and device identity
when installing a compatible update. Use the existing trial, confirmation
and previous-system path. Check compatibility and approval before writing.
Test interruption and failed startup on disposable copies first. Return
to the working system with new work intact. If either version cannot
read the data safely, refuse the trial and keep the previous app usable.
Verify account access, settings, an unfinished conversation, a branch,
review and files across both upgrade and return. A backup followed by a
fresh desktop fails this test.

Use the installed compiler and target inputs for the
[daily development loop](system.md#d0-one-change-through-garden-alone).
First exercise an isolated source draft through [MCP](m6.md#developing-through-garden).
Then run the same edit on an [assigned project branch](#develop-garden-as-a-project).
Restart offline with the checkout unavailable. Reopen both the unfinished
change and the working system. Trying a revision must never choose a boot.

1. **Ship a real root.** [`sys.garden.main`](../src/sys/garden.g) is editable
   source in the distributed graph. The build supplies [two native
   identities](source.md#c-content-leaves). The entry selects
   [Home with Drawings](running.md#drawings-in-home). It keeps the Home
   grant and the `sys.home` entry namespace for conversation continuity
   with the checkout.
2. **Seed once.** [The installation test](../tests/installed-garden.py)
   imports the full graph, starts `main` and `upstream` together and confirms
   Home. It reopens a personal choice after a compatible rebuild and checks
   that personal source and drafts survive.
   Keep the foundation and approved build inputs compatible for this test.
   Retain the reviewed source revision for Show Source.
   Once [the compiler is separate](source-build.md#selecting-the-compiler),
   evict disposable builds and restart offline. Build a draft, try a broken
   compiler, return to the working one and reopen the draft. Preserve
   the installed root and its prepared children throughout. On a separate
   copy keep the [installation grants](source-build.md#verified-installations)
   and approved identities but omit the compiler. Restart offline, check
   gateway, vault and clipboard eligibility, collect and start a retained
   program with zero jobs. A genuine miss must leave the desktop usable.
   Repeat with a different key and verify that old bindings confer no
   management authority.
3. **Run from that desktop.** [The Home walkthrough](running.md#running-a-draft-in-home)
   changes `sys.home.frame.BAR` on a confirmed G desktop. Home commits
   the edit and requests local review. After the operator approves and
   restarts, the test checks the taller bar and returns offline with a
   newer conversation and unfinished draft on the same store. The
   [checked draft preview](m6.md#3-the-gateway) has a window, a budget
   and fresh data. The operator retains named starts and boot selection.
4. **Make `./run.sh dev` reopen the installed choice.** The
   [installation and drawing tests](running.md#boot-home-from-a-local-g-root)
   exercise the original independent starts and data grants on a
   disposable profile. Before switching, verify the selected programs,
   their grants and data compatibility before any mutation. Account for
   earlier named-child data. Keep a supported way back to the checkout.
   The [optional model](running.md#an-optional-model-on-the-installed-desktop)
   starts separately under the G supervisor. Its GPU stream survives
   Home replacement. Before switching, account for checkout profiles
   that already use local weights. Preserve their choice of agent.
   Move the optional start to its own retained selection as the
   [executable catalog retires](#retiring-the-executable-catalog).
   Retire the checkout's desktop role list and
   separate packaging recipe as each adopts the installed root. Keep
   explicit binary boots for tests and platform development. Test
   [target-specific media](machines_plan.md#boot-media-by-target)
   independently of switching the development profile.

#### Choosing a system build

Keep G4 choices within the running foundation. In this example the
[boot Space](store.md#the-boot-space) holds two builds of the root.
A is running and confirmed. After the choice, `current`
names B for the next boot while `good` still protects A. Report the
running build from the launch itself, even after `current` changes.

```mermaid
flowchart LR
  A[Running A] -->|Prepare B| P[A running, B retained]
  P -->|Choose B and commit| N[A running, B next]
  N -->|Restart now or later| T[Boot B with A as fallback]
  T -->|First useful result| B[B confirmed, A retained]
  T -->|Attempts spent| F[Boot A]
```

1. **Prepare.** Resolve the reviewed entry once. Use [ordinary preparation](#preparing-the-selected-function)
   and retain the exact root and dependencies through collection.
   Verify any native Source dependency independently. Keep the
   foundation's first cell and boot content readable before any
   service starts. Require approval to replace the observed trial.
   A ref move cannot change the candidate. Leave the next boot alone.
2. **Choose.** Only the installed boot owner writes the selection.
   Check authority and compare the running build, next selection and
   prepared candidate with what the caller reviewed. Refuse stale
   approval even for two builds of the same source. Check completeness,
   Bedrock compatibility and grants before atomically writing `current`. Keep `good`
   intact. Acknowledge the durable choice while A still runs. Never let A
   confirm B. Home can present the choice without holding the boot writer.
3. **Restart separately.** Use the existing restart or the next power-on.
   After a lost reply inspect running, requested and confirmed builds
   before acting. Never replay a selection or restart automatically.
4. **Confirm or recover.** The owner confirms only the eligible running
   build after [readiness](system.md#two-handoffs-and-one-confirmation).
   Preserve atomic confirmation, bounded attempts, offline fallback and
   non-promoting explicit trials. Keep the previous compatible build for
   intentional return after confirmation. [Returning leaves data in place](source.md#updating-garden).

Interrupt each transition. Lose the reply after commit, keep using A,
then verify the next power-on boots B. Try a missing dependency, a
failed start and a hang followed by reboot. With B confirmed and C prepared, collect,
disconnect the network, omit the compiler and return to A. Preserve
C and the newer work. Exercise recovery without Home, a gateway or
a host-supplied installer. Test incompatible data on an isolated copy.

#### Making build results disposable

**Decision for G4.** Keep persistent build reuse, the installation key
and the current collector. Privileged service admission reads no
compiler lookup. A cache miss may cost a build. It must never
decide which services a selected system receives.

| Evidence | Consequence |
|---|---|
| [Restart trace](measurements/build-reuse.md) | In one edit trace, confining reuse to a boot cost six extra jobs and a median 4.4 s per restart. A kept app lost its encoder after its draft was discarded. Keep persistent hits. |
| [Collection](measurements/retained-selections.md) | Exact selections kept the right bytes through compiler replacement. The prototype added code and saved no reads or memory. [Saved programs](store.md#saved-programs) replaced it. |
| [Approval](measurements/approval-study.md) | Authenticating the whole choice survived empty compiler rows and caught a changed child. An external digest required a second durable write and crash ordering. Reuse the installation key. The Pi and hosted installation were simulated. |

**1. Authenticate the [owner's choice](system.md#approving-a-system-on-one-instance).**
Init admits the gateway, clipboard and vault by a tag over the whole
selection, *prepared* at stage and *chosen* at `CHOOSE` or `ACTIVATE`. It
reads no compiler row to do so. Activation and `system=` refuse a source
hash that names two builds.

```mermaid
flowchart LR
    A["A running and good"] -->|stage checked B| T["Trial B + prepared tag"]
    T -->|owner chooses reviewed B| C["Current B + chosen tag"]
    T -->|explicit trial only| P["Run B without promotion"]
    C -->|charge attempt and verify B| R["Run B with local grants"]
    R -->|eligible B ready| G["Good B, previous A"]
    C -->|attempts exhausted| F["Recheck good A"]
```

[Live staging](../tests/live-stage.py) covers changed edges and children,
deleted rows, refused commits, interrupted choices, missing keys and older
slots in a VM on a Mac. Still open:

- Test both banks on a shared Pi store, including panel recovery.
- Test loss of a device flush, which killing a VM does not exercise.
- Decide what may admit a [packaged root](system.md#approving-a-system-on-one-instance)
  on an installed Pi. Garden.app names the one it ships.
- Preserve the last verified fallback across two different builds
  activated in a row without the key. Today the owner stages and activates
  again with the key.

Do not add a fallback that grants access on a cache hit. Preserve the
[stored-data contract](store.md#the-boot-space).

**2. Make retained choices self-contained.** A named app start now
[saves its exact programs, delayed children, blobs and runtime](store.md#saved-programs)
and collection keeps them from that record alone. Give a saved drawing
the same hold. Pins made before this name only a P or a B, so they keep
the rows of every toolchain. Retire that traversal once no supported
store has such pins.

**3. Reconsider reuse separately.** Repeat the restart trace with real
retained choices, including after collection. Include a changed gateway
and a clean halt that commits its rows. Count jobs for fresh source
requests separately from exact opens. Keep authenticating every durable
row used for reuse or traversal. Retire row tags only with their last
reader. The installation key still authenticates selected systems.

#### Separating the root from the foundation

**Target.** The [foundation](system.md#reusable-boot-media) supplies
Bedrock and the trusted first cell. Choosing a root cannot replace
either or expand its grants. Keep today's [generated platform inputs](source.md#c-content-leaves)
and [same-owner checks](../apps/init.c) until the transition is proven.
[Foundation upgrades](machines_plan.md#upgrading-a-foundation) require
separate approval.

1. Verify the actual running Bedrock and first cell through readiness.
   The [foundation study](measurements/foundation-root.md) ran the same
   G root on two compatible foundations. Move the Bedrock dependency
   from ordinary G declarations into checked preparation. Preserve the
   native Source pin and independent checks for privileged recipients.
2. Once offline boot uses the [same selection](#retiring-the-executable-catalog)
   as ordinary start, store that immutable result independently of the
   foundation. Refer to it from each approved choice alongside H.
   Keep confirmed, next and previous choices
   and the attempt count with their foundation. A candidate survives
   review and collection until selected or abandoned. Recheck approval
   against the complete result even when the entry image is unchanged.
3. Preserve [v2 and v3 recovery](store.md#the-boot-space) and offline
   return. Where older verified records lack direct edges, conservatively
   retain the complete recorded choice for its users. Do not invent
   edges or grant new access. Verify old readers and rollback before
   changing any durable layout. Measure reads, writes and retained bytes.

#### Supervise each launch once

[Init](../apps/init.c) keeps up to 64 launches, each with its owning
Cell, full target and role. A can finish in slot 0 and B can reuse it before
init collects A. A ceases to be a control target. Init retires a
slot-addressed scene attachment before announcing B. B's ENDED can
then arrive first. Each notice carries its own code and READY flag.
[Measurement and regression](measurements/g4-launch-results.md)

The [desktop root](system.md#one-display-attempt) owns Home's Cell.
Init drains the [remaining boot reports](cells_plan.md#23-retire-global-exit-reporting)
locally. A watched launch gets its result from the owning Cell.
[Live executable holds](system.md#executable-lifetime) end with ordinary
teardown, including cancelled preparation and abandoned replies. Preserve
independent durable pins. Transfer a child to another owner and verify
it can still start its own dependencies after the first supervisor exits.

#### Remaining work

Remove each path with its last caller. Keep the [packaged desktop](vzrun.md#9-gardenapp-by-itself)
working during the switch. Freeze the desktop `Services` record.

| When this works | Delete |
|---|---|
| An installed Home change survives a [project branch, merge and cold rebuild](#acceptance-and-retirement) | Duplicate project history and Source ref updates for that path. Keep the installation's explicit boot selection. |
| Both foundations start their own verified bootstrap and the same G source | Ordinary roots' `bedrock` declarations and generated Bedrock constants, inline foundation copies and [slot-driven Bedrock replacement](../bedrock/boot.c) as their last callers retire |
| Retained builds cover preparation, selection, confirmation and return | Whole-slot copies, special header-only writes, the separate previous-header index and fixed trial storage |
| A second installation [starts the exact result offline](sharing_plan.md#two-installation-experiment) | Rediscovery and recompilation of an already approved build on the destination. Keep explicit binary export for its own callers. |
| The running owner chooses the reviewed build and acknowledges it before restart | Routine activation boots, activation-specific receipt and retry logic, and gateway polling for confirmation as each caller moves |
| The installed Garden can [prepare a missing root](system.md#reusable-boot-media) on demand and cold boot with an asset absent from the image | [Mac composition of preparation VMs](../host/macos/cli/sourceboot.swift) and the requirement to ship the full compiler and asset bundle in ordinary boot. Keep first setup and independent recovery reachable. |
| G callers [launch and reopen](system.md#replace-a-view) packaged clients and `garden start … client` across display loss | C init's desktop snapshot, stop-all loop and client replay. Keep shared filesystem recovery. |
| The launcher keeps the checked H through admission | Repeated closure walks and history searches for an already selected function |
| Managed and offline starts hold [verified program references](#retiring-the-executable-catalog) | [Publication, the boot-wide table and privileged resolution](#retiring-the-executable-catalog) as each loses its last caller |
| The installed G first cell delivers restricted grants directly and the desktop wires its own services | Special desktop handoffs, role lines for new boots, obsolete fixtures and finally [C init](../apps/init.c) |

- **Desktop.** Repeat [draft launch](#run-a-draft-locally) and
  [display recovery](source.md#desktop-recovery). Keep the counter,
  clipboard and client data. [Replace Home](scene.md#who-manages-windows)
  with two clients alive. Boot a game or [map](machines_plan.md#deploy-a-facility-map)
  directly with only the grants it needs.
- **Ownership.** Verify [typed arguments](system.md#desktop-grants) at
  preparation and boot. Preserve independent funding, labels, the grant
  ceiling and writer retirement. Keep [raw APPLY](kvr.md#bind-an-owner-to-one-store)
  bound to the granted store through replacement with a reply outstanding.
  Keep cell enumeration and exit forwarding out of the G starter.
- **Package.** Start the installed selection on reopen. Seed only on
  first use. Test version 2 and 3 slots with pinned binaries, custom
  choices, Mac and web launches and bare tests. Retire the Mac profile
  replacement prompt once runner, loader, Bedrock, Source and store
  compatibility are checked. Refuse unsupported combinations without
  replacing the disk.

G4 uses a working Bedrock. [A9](lang_plan.md#a9-developing-garden-in-garden)
covers rebuilding and recovering the foundation itself.

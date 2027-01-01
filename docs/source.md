# The source graph, and a Garden that runs its own source

## Goal

Edit a program in a running Garden, try the change against the same data
and keep a way back. For an app, [replace one cell](#replacing-an-app).
For a system, [stage a root](#staging-and-boot) and restart the instance.
The [update design](#updating-garden) uses the same operations for a
desktop I have customized.

[Which first cell runs?](#8-init-and-the-root-function) ·
[Who replaces Home?](#desktop-recovery) ·
[What remains in G4?](source_plan.md#remaining-work)

## Scope

This describes one instance's part of the [global graph](project.md#the-vision).
Immutable source hashes have global meaning. The sections below describe
today's Source-owned refs and sessions. For new
[project directories](source_plan.md#versioned-project-directories)
the target is filesystem-owned edits and history. Source retains binding,
structural merge and immutable publication. A structural operation can
[rewrite multiple files](source_plan.md#preserving-a-reference-across-a-structural-edit)
to preserve an existing reference.
For text and history see [names](#2-the-language-namespaces-and-files),
[identity](#3-identity-text-code-and-source-hashes), [storage](#4-the-graph),
[merge](#5-history-sync-and-merge), [operations](#6-the-operations) and the
[Mac mirror](#7-the-mirror). For the remaining desktop conversion and
launch by published name see the [plan](source_plan.md).

## 1) The model

Source stores G definitions. A mutable ref such as `main`
selects an immutable tree. A function's source hash identifies it
and its dependencies even after the ref moves. [Finding programs](#11-finding-programs)
uses ordinary definition queries. Selecting a function checks what it reaches.
[Structural commits](#structural-commits)
let unfinished programs coexist with working ones.

For example, after editing Clicker, run the new revision at its old
label. On a managed native boot `garden run tests.clicker.main main client`
[holds the revision](source-build.md#selecting-a-runtime) through the build.
The label selects data independently of code and executable bytes.

```mermaid
sequenceDiagram
    CLI->>Gateway: Run tests.clicker.main at main as a client
    Gateway->>Source: Link from one graph snapshot
    Source->>Init: Look up code P and toolchain T
    opt Cache miss
        Source->>Worker: Checked C
        Worker-->>Source: Executable bytes
        Source->>Init: Admit verified build
    end
    Init-->>Source: Executable digest B
    Source-->>Gateway: B
    Gateway->>Init: START B at tests.clicker.main@main
    Init-->>Gateway: New incarnation with committed data
```

## 2) The language: namespaces and files

- **A namespace** is a path of names, written with dots:
  `tests.clicker`, `scene`. A definition's **full name** is its namespace
  and its name: `tests.clicker.main`. The text of a definition does not
  say which namespace it is in; where it is stored says so.
- **A file is a namespace.** The tree's root is `src/` in the
  repository. The file `src/tests/clicker.g` holds every definition of
  the namespace `tests.clicker`, and the directory `src/tests/clicker/`
  the namespaces under it, each a file of its own:
  `src/std/ui.g`, `src/std/ui/edit.g`. A namespace has a file, a directory
  or both. The root namespace has no name for a file to carry: its
  definitions are in `src/prelude.g`, and no namespace of the root is
  named `prelude`. A type's
  variant constructors are names of its namespace, as they are
  top-level names today. An entry of the kind `binary` is not a
  definition: a file `<name>.binary.g` in a namespace's directory holds
  the content hash of a program that is not written in the language
  (section 8).
- **A file's order is the namespace's.** A namespace is a list of
  entries in the order their authors gave them, and the graph keeps
  that order (section 4): code has groups, functions that work
  together, and a reader should find them together. A file has its
  definitions, each with the comments before it, and its free comments
  in that order, and no other is imposed. The file is a function of the
  namespace alone, the empty lines that part its entries included
  (docs/lang.md 2), and the namespace of the file: the mirror's round
  trip (section 7) holds, and two Gardens write the same file. The
  order means nothing to the compiler and is in no definition's hash
  (section 3), so moving a definition rebuilds nothing.
- **A free comment** is comment lines outside every definition that
  an empty line or the file's end follows (docs/lang.md 2 has the rule
  whole): an entry of the namespace with no name, where it stands. By
  convention it is about the definitions after it, up to the next free
  comment: a heading.
- **A namespace has a comment**, as a definition has: what the
  namespace is for. In its file it is the free comment at the top,
  before every other entry; a file that begins with a heading and has
  none writes a lone `--` and an empty line first. An app's header is
  its namespace's comment. A definition has one comment, its text
  Markdown by convention.
- **Child namespaces and binaries have no place in the order.** Each is
  a file of its own, which the parent's file does not mention, so the
  graph keeps them by name, after the definitions. Section 12 asks
  what would give them a place.
- **A namespace and a definition may not share a name** in one
  namespace, since `scene.put` must not be both a field of a value named
  `scene` and a definition in a namespace named `scene`.
- **Resolution.** A name resolves in the definition's own namespace,
  then in each enclosing namespace out to the root. Otherwise it is
  written qualified, `scene.put`. Its first word can name a block-local
  `use` alias, then lookup follows the same outward rule. The
  prelude's definitions are in the root namespace, so they resolve
  everywhere.
- **Two renderings.** The **short form** is what a person and a model
  read and what a file holds: every reference in the shortest form that
  resolves to its definition, and none for a construction passed where
  the parameter's declared type names its type (docs/lang.md 2). The
  **full form** writes every reference to a definition as `@` and its
  full name, `@scene.put`, and is what the graph stores and hashes. Import expands block-local aliases and
  drops their directives. A missing member under a known alias keeps its
  absolute path, so exporting and reimporting a draft preserves that name.
  Short renderings derive their directives from repeated references in the
  block. What a stored definition
  means does not depend on what else exists: the `@` tells a definition
  from a field of a local that has its namespace's name, and a root
  definition from a builtin of its name (docs/lang.md 2).

```mermaid
flowchart LR
    Text["G text, with or without use"] -->|resolve and expand| Full["Full definition"]
    Full -->|hash and bind| Graph["Source graph"]
    Graph -->|project repeated prefixes| Short["Short G text"]
    Short -->|import| Full
```

- **`@` is the language's.** A reference written `@scene.put` names the definition of that
  full name from anywhere: no local hides it and no nearer definition
  takes its place. After the `@` the words are namespaces from the
  root until one is a definition of the namespace reached, and what
  follows that one is fields of its value, `@lib.count.n`; a namespace
  and a definition never share a name, so the walk has one reading.
  [Namespaces and files](lang.md#namespaces-and-files)
  One that names nothing is `E007 Unresolved`, as a qualified name of
  nothing is. So a text may mix the two forms, which is how a stored
  definition and a text just put are read together (section 4). The
  short form writes an `@` in three cases only, and the formatter
  shortens every other: where nothing shorter reads back as the
  definition, a root definition under a local or a nearer definition
  of its name, a namespace whose first word something nearer has;
  where a unit's name after the number `0` would begin with `x`, and
  `0x` a hexadecimal number; and where the name is of nothing, a
  reference to a definition that was deleted, which stays what it was
  until someone mends it.
- **A bare name is read by the rule every time.** What the full form
  writes bare, a local, a field, a builtin, a type variable and a name
  that names nothing, has no stored meaning beyond its text. So a
  definition added where a bare name can see it takes the name, as it
  does in a file: a function named `push` put into a namespace is what
  `push` means below it from then on, and a name that named nothing
  names the definition that arrives. The write that causes it stores
  the definitions it changed again, with the `@` (section 4), so the
  difference of the commit lists them.
- **A text is still a list of definitions.** The parser takes any number
  of them; `put` takes several at once, an import takes a file of
  `src/` whole (section 7), and the compiler's tests stay single files.
- **A program** is a function used as a root, named by its full name,
  and everything that function reaches: `tools/build-app.sh
  tests.hello.main`. The compiler stays whole-program (docs/lang.md 1);
  the whole is what the root reaches in the tree.
- A program check rejects [raw code](lang.md#raw-code) in every package.
  [sys.runtime](../src/sys/runtime.g) uses ordinary G functions. The
  [guest runtime build](source-build.md#selecting-a-runtime) gives those
  three functions the C calling convention at the shared page boundary.

## 3) Identity: text, code and source hashes

`lang hash` computes both SHA-256 hashes of a definition from the same
tree. The graph also stores the source hash that pins the whole definition
and its dependencies, described below. `lang/hash.c` defines text and code hashes. [The two hashes](lang.md#the-two-hashes)

| | text hash | code hash |
|---|---|---|
| Over | the full form, comment included | what the emitted code depends on |
| References | full names | the code hashes of what they refer to |
| Names of types, fields, variants, constants, parameters, locals | as written | erased, replaced by positions |
| Changes when | someone edits this definition, or renames something it refers to | this definition or anything it reaches changes what is emitted |
| Used by | canonical text, diff and merge | the binary cache, boot, a persistent root's schema |

- **The checker is nominal, and works on names.** Two types are the
  same type when they have the same full name. `type Foo = rec n int`
  and `type Bar = rec m int` are different types to the checker and have
  different text hashes.
- **The code hash is structural.** Those two types have one code hash,
  as do two records of the same fields in the same order. A program that
  passed the checker behaves the same with its type names erased, so
  nothing is lost.
- **A type rename preserves structural identity.** Definitions that mention
  the type get new text hashes. A [`sourceof`](lang.md#source-identity)
  expression embeds the exact bound source hash, so even a rename or
  attached comment edit in the selected closure changes its consumer's
  code hash. The ordinary `prog` of an otherwise unchanged opener is stable.
- **What the emitted code contains is in the code hash.** Today a failed
  check writes `<fn>:<statement> <what>` (docs/lang.md 2), so a
  function's own name is in its code hash and renaming a function
  rebuilds what reaches it. Section 12 asks whether that line should
  carry the hash instead.
- **A constant's code hash** is over its type and its folded value.
- **A global's and a persistent root's full name is in its code hash.**
  Two globals of one type and one initializer are two pieces of state,
  and the bare name does not tell `a.count` from `b.count`. So renaming
  or moving a global rebuilds what reaches it.
- **A function's code hash is its instance's.** The compiler checks and
  emits a function once for each set of types its variables are bound
  to, and a field of an untyped parameter is found by its name in each
  instance's type. So a call's reference is the code hash of the
  instance called, and a function with type variables or block
  parameters, a template, has no code hash of its own.
- **The text hash** covers the kind byte 1 and the full form. The source
  object refers to the resulting canonical text by that hash (section 4).
- **Cycles.** Types reach each other through `link`, and a global and a
  function that reads it reach each other when the global's initializer
  calls the function; functions cannot call each other in a cycle, nor
  constants name each other (`E017`). Definitions that reach each other
  are hashed as one unit: each member is hashed with the references
  inside the unit replaced by a placeholder, then once per member of
  the unit with each such reference replaced by the hash its target had
  the round before, so that two members share a hash exactly when
  nothing tells them apart. The distinct hashes in order are the unit's
  classes, the unit's hash is over each class's member with the
  references inside the unit replaced by the numbers of their classes,
  and a member's code hash is over the unit's hash and its class's
  number. One placeholder alone could not tell `rec x link A, y link B`
  from `rec x link B, y link A` where `A` and `B` are two structures,
  and gives two members that hash alike no order that is not a name's.
- **A program's hash** is the code hash of its root function. It covers
  every definition the program reaches and every program it starts
  (section 11). It does not say what the program speaks on its boot
  endpoint when that type differs from another only by its name, which
  a code hash erases; the type of a `prog` says it (section 11).
- **The schema hash** docs/lang.md 3 asks for is SHA-256 of a
  persistent root's schema, the shape of its type with the names of its
  fields and variants, which a code hash erases (docs/store.md, "A
  persistent root's schema"; docs/lang.md 3, "A type that changed"). A
  persistent root's code hash takes it in, since the binary holds those
  names and a start compares them with an entry's.

Equal code hashes mean the same behaviour, and the same binary from one
toolchain: the emitted C may differ in its identifiers, which a flat
binary does not carry. One case is not built: a program that holds two
definitions of one code hash, two types of one structure given to one
generic function or two functions of one name and one body in two
namespaces, has a copy of each in its binary, where a program that uses
one of them twice has one copy, so the two binaries behave the same and
differ by the copy (section 12). Different code hashes promise nothing.

### A directory selection

On a development Mac, supply a stable directory and name the files to
read. The [Weather station recipe](running.md#build-weather-station)
uses a disposable directory in place of a filesystem revision grant.
Source reads a single immutable value. It neither follows the directory
after capture nor creates a ref, session, mirror or history entry.

```mermaid
flowchart LR
  G["display.g"] --> S["Source resolves the selection"]
  I["display/icon.svg"] -->|v1 Blob ID| S
  B["bindings"] -->|lib.read hash| S
  S -->|display.main| F["Function pin"]
  S -->|display| N["Namespace pin including unused"]
  F --> C["Existing program preparation and compiler"]
  N -->|add member by hash| F
```

`garden src derive NAME DIR [--revision HASH] FILE...` includes
`DIR/bindings` automatically. Its first line is `G1` for the current G
language. Each following line contains a fully qualified name, one space
and its exact 64-digit hexadecimal source hash. Terminate every line
with LF. These definitions and their dependencies must be available
locally. Missing objects, conflicting bindings or a different logical
name fail the request. The current ref has no part in resolution.

The CLI captures ordinary files under DIR twice, refusing links, hidden
components, duplicate paths or changes. The revision digest covers the
selected relative paths and exact bytes including bindings, in bytewise
path order. Hash the concatenated [source_file](../cell/source.h) records
with SHA-256, including zero padding to eight bytes. The 40 MiB limit
includes framing. Source verifies the digest before interpreting the
records. A caller can require a known digest with `--revision`. The
two reads can detect races but cannot make a live filesystem snapshot.
Keep the original inputs to reproduce the revision from this digest.

Each selected G file defines one namespace as in section 2. In this
input only, `blob "./display/icon.svg"` names a selected asset at the
directory root. Its [Blob ID](lang.md#blobs) replaces the path in the
canonical definition. Explicit IDs retain their meaning. Source checks
the selection and writes reachable objects into the local collectable
cache. Only artwork needed for the pin is retained. No path lookup is
needed to run it. A bad draft stays byte-exact on disk. A failed
selection never falls back to the previous program.

Success prints the installed source hash first, then the revision digest,
the inventory of source hashes and byte counts, and the required Blob IDs.
Inspect a namespace with `garden src list --pin HASH display`. A pin
survives deletion of the directory. Drop it and collect to discard
unreferenced source objects. Keep external dependencies independently
if reconstruction will need them. Publication is separate. Treat every
selected input as eligible to be reached and shared. Omit private inputs
when granting access. The fixture carries no filesystem grants or privacy
labels.

### Reviewing two revisions

`SOURCE_REVIEW` in [cell/source.h](../cell/source.h) compares a target and
a source revision with the one they share. Each is a selection as above.
The request carries all three and Source stores nothing, so an
interrupted review is asked again.

```mermaid
flowchart LR
  P["Weather 100, A3 and B2"] --> S["Source"]
  S -->|"trend, poll and one move"| C["Planned candidate"]
  S -->|"scale differs"| Q["Question with a key"]
  C -->|"saved on a branch, then edited"| E["Candidate"]
  E --> S
  Q -->|"answered for what the candidate holds"| D["Decision"]
```

[The planner](../lang/edit_merge.h) decides what merges and
[the review](../lang/edit_review.h) reports each changed definition. It
asks about a conflict, a definition whose text now means something else,
and a name both sides removed while each added its own, even when nothing
calls it. A possible move is only pointed out. Bindings merge by name.

A question's key covers its alternatives and what they resolve to. Its
second hash covers what the candidate has there, and for competing names
every name new to the candidate, since the answer may be a third. A
decision that accepts the candidate keeps both and stands only while a
review reports both again. A decision for one side of a conflict or a
whole file stands once the candidate has that side's text, unless both
sides have the same text. Compiling or running a candidate settles
nothing. A candidate with errors, or text that is not G, stays editable.
Its error is a question of its own, which a person can answer for exactly
the files that the candidate has. That is how a project can be reviewed whose
build makes some of its G, as [Garden's own](home.md#several-versions-of-one-project) does.
The names that the build makes stay unresolved, and the other errors are beside them
([An explicit check](#6-the-operations)).

Source gets the G files and `bindings` of the folder that has `bindings`,
`src` or the whole project, and the names of the other files there that a
constant uses. [sys.review](../src/sys/review.g) compares everything else by
the SHA-256 of its bytes. The four revisions of one review are mostly the same
files. The filesystem says so by file and revision, so a text that several
have is read and held once. Source gets the base's texts, and of the others
what differs from the base.

```mermaid
flowchart LR
  B["Base<br/>3,715 files"] -->|"G under src"| R["Texts read"]
  T["Target"] -->|"only files with another revision"| R
  C["Source and candidate"] -->|"only files with another revision"| R
  B & T & C -->|"SHA-256 of each other file"| W["Compared whole"]
  R -->|"base in full, then what differs"| S["Source"]
```

**What follows from an edit** is told apart from the edit. Ben changes
`ACCENT`. Nobody edits `HIGHLIGHT`, and it changes color too. Anna writes
14 as `7 * 2`, and the size stays.

```mermaid
flowchart LR
  A["ACCENT u32 = 0xFFD400<br/>Ben's edit"] -->|"3108816 to 16765952"| H["HIGHLIGHT u32 = ACCENT<br/>consequence"]
  F["FONT_SIZE int = 7 * 2<br/>Anna's edit"] -->|"14 to 14"| S["the same value"]
```

The review lists each project constant that the base, target, source and
candidate do not write alike, or that does not come to the same value in
all four. It gives the text and the value on each side. The compiler
checks the constants of each revision with what they reach and
[says what they come to](../lang/const.c). Nothing is stored, and these
have no key, so they ask nothing and answer nothing.
`sys.review.effect` says whether a side's value stays, changes or is
unknown in the candidate, and `sys.review.consequence` whether that comes
from an edit elsewhere.

A constant that does not check has no value, and neither does one that
names it. The others keep theirs, so an unfinished candidate still shows
what it can. When the files are compared whole there are no values. A
comment on a constant is part of its text, so changing one is an edit.
Artwork that a constant names by path is listed as a file, and the
constant's value is that path.
Functions are not listed, though they may do something else after an edit
they reach. Values are the compiler's: numbers in decimal, strings as
written, the fields of a record by name, and no type.

[A review of a branch](../src/sys/review/branch.g) lives in the
[catalogue of its project](file_system.md#branches-of-a-project), so it
travels and reopens wherever the project does.

```mermaid
flowchart LR
  M["Main · A3"] --> C["reviews/weather/candidate"]
  B["Ben · B2"] --> C
  R["reviews/weather/record<br/>source, answers, joins"] -.-> C
  C -->|"publish, if Main is still A3"| N["Main follows A3 and B2"]
  C -->|"Main is A4"| D["Join A4 to the candidate"]
  D --> C
```

- **The candidate is an ordinary branch.** It starts from both revisions
  together, so it follows both whichever bytes a person keeps, and it
  retains every input. Writing the plan leaves alone each file that a
  person saved, renamed or removed there. Where a saved file also has
  another version, it stops with `Conflict` until someone saves the file
  they want.
- **Questions come from the inputs.** Judging compares the target as it is
  now with the source, and both with the candidate. A change that only one
  of them made is a question too when the candidate lacks it, whatever the
  record remembers. That covers definitions, bindings, other files and the
  comments that belong to a file. The order of definitions in a file is not
  compared.
- **Code that a person wrote** is a question when a name in it, also one
  that goes through a `use`, could mean another definition, constructor or
  builtin of the target, the source or the candidate, and one of the two is
  not in every revision. A name that starts with `@` has one meaning. The
  answer holds for the text with the meaning it has then, in each
  comparison that asks.
- **The record** names the target, the candidate and the exact source, and
  has the answers. A later save by Ben changes nothing in it. If two
  computers saved it apart, one copy counts, and answers in the other are
  asked again.
- **When the target moves**, publishing returns `Conflict`. `prepare` plans
  what the target gained into the candidate, where a conflict leaves the
  person's bytes in place and asks. The record keeps each such join until
  the review is published. Judging compares them too, newest first, for
  what the first comparison cannot see. That is a change which the target
  took back and the candidate still has, two names that the candidate has
  for one definition, and what a caller meant when that definition is gone
  from the target, the source and the candidate. If two computers saved the
  record apart, the joins of one count, and only what the joins of the
  other knew goes unasked. A join made while a file could not be read by
  definition went file by file. It asks about each G file it took that the
  candidate has otherwise by now, and older joins then ask about their
  definitions again. It cannot ask about a caller or a competing name that
  only it knew. A join can also ask about a caller that means the same
  in Main by now, when Main gave a name in it another meaning after that
  join. One answer settles each.
- **A target that cannot be planned**, such as one that binds a definition
  that is not here, leaves the candidate as it is. `prepare` starts from the
  target again, so the review goes on once that is repaired. An emptied
  candidate does take such a target in, since that join goes file by file. An
  older record that comes back from another computer can still name a join
  that cannot be planned. Then start a review with another name, from the
  candidate's revision.
- **A shared revision that cannot be read any more** has the files compared
  whole. A person cannot repair it, so the review does not wait for it.
- **A side without files** is compared file by file, so an emptied candidate
  asks about every file that either side changed.
- **The record has room for 16 joins.** Then `prepare` returns `Full`.
  `look` still judges the candidate against the target it last took in.
  Settle every question, and go on with a new review that has the
  candidate's revision as its source. The new review does not have the old
  one's questions.
- **One question can go to a side.** `take` gives it Main's or Ben's text
  and leaves the other edits in the candidate, which is then judged again.
  While the candidate's own file does not parse, it has no side to take and
  waits for an edit.
- **A review stops** when the two revisions share no save, when a save is
  missing here, or when a file in an input or in what they share has two
  versions with different bytes. `sys.review.project.stopped` names the
  input or file, and `sys.review.branch.stopped_in` the side to settle the
  file on. Nothing joins the candidate then.
- **Merging the same revision again** finds that the target has it.
- **The result can run first.** Home
  [starts a preview](m6.md#running-files-that-home-sends) from one exact
  revision of the candidate, as of any other branch, so a later save does not
  change what runs. Running settles nothing and leaves Main alone. Source names
  the candidate's programs that a window can run in `sys.review.programs`.

Two computers that are apart when each starts the project's first review
make two `reviews` folders. After they meet, the second has a
[conflict name](file_system.md#sibling-name-collisions), and its candidates
are still branches to edit or to review. A review opens by name only from
the first.

An input that joins several saves is named by a branch entry of its own in
the review's folder, called by its SHA-256. It keeps those saves here and
lets the review open them later. A list of a project's branches can leave
out what is under `reviews`.

Text longer than one transfer goes in pieces. Each conflict plans the
merge again, up to 256 times, and Source answers nothing else meanwhile.
The candidate also gets the ordinary whole-program check, which takes
longer than the comparison in a large project.

Each review runs in a cell of its own, forked from Source as the native
compiler is. The cell holds the request's text and the source objects its
bindings reach, both read-only, and a Channel for its one answer. It has
no store. The readings are in data stacks, backed only where they are
written, and all of that memory goes back when the cell ends. Source
refuses a review whose cell faults or takes more than ten minutes, and
serves the next request.

### Changing constants with controls

A program's `int` and `u32` constants can be its preferences. A control
and the source change the same draft, and there is no second store. The
[controls](../src/sys/text_editor/controls.g) add a line for each constant
to the [text editor](../src/sys/text_editor.g) when Home
[opens a G file](home.md#several-versions-of-one-project) of a project. An
[example](running.md#changing-a-programs-constants) puts them beside a
running reader, with **Try** and updates in the same window.

```mermaid
sequenceDiagram
  participant P as Person
  participant E as Editor
  participant C as sys.compiler.constants
  participant S as Source
  P->>E: + beside FONT_SIZE
  E->>E: replace 14 with 15 in the draft
  E->>C: the draft's text
  C-->>E: FONT_SIZE 15, LINE_HEIGHT 22, offsets
  P->>E: Try
  E->>S: the draft as a private project
  S-->>E: the running preview
```

- The [check](../src/sys/compiler/constants.g) is the compiler's own. It
  runs in a program that gets the text and a channel to answer on. The
  editor keeps the text that was checked, and changes nothing by offset
  unless the draft is still those bytes. Presses that arrive during a
  check wait for it, in order, and end there if the text has an error.
- Only the window changes the draft, between a frame and the next input.
  Answers wait for it, so none lands while a save is under way.
- A press replaces the digits of a number and leaves the rest of the file
  alone. Undo takes it back. An expression shows its value and stays until
  the person chooses **Replace**, and so does a number in another notation.
  **Restore** puts back what the project's source has there, also when
  that is an expression. In Home that is the file as it was opened, or as
  the editor last read it from somebody else, also under a kept draft. For
  a file with several versions it is the one that the person began from.
- A definition that the original has and the draft does not keeps a line
  that says so. Nothing writes it back.
- A constant that fails its check says why beside its name. The others
  still work. **Try** checks the whole program and leaves the running one
  alone when it fails.
- An update is a [review](#reviewing-two-revisions) of the original, its
  new revision and the draft. If both changed a constant, the person
  picks. A draft that cannot be read as G is left alone until it can.

The editor holds a session on the file that it may change. The program that
it edits gets no such grant. Its constants are compiled in as usual.

In Home the check is built the first time a G file opens. Home asks Source
for the source hash of `sys.compiler.constants.main` on main and has Source
keep that source. Source has 16 places for the programs that it keeps. So
Home asks for one version of the check only, and Source forgets the others
that it kept to run, by their name. The preparation service builds it, and Home hands the
program to the editor with the file and its path in the project. Home's own
source names only what the check takes, [`sourceof`](lang.md#source-identity)
`Start`. `sourceof` of its `main` would have bound Home to the compiler's
source, which every desktop somebody edits then loads. The check is refused
when `Start` or what it reaches differs on main, a comment included. The
file then opens as text until the desktop is rebuilt. The editor has no gateway and cannot
ask for another program. While this goes on, the file's page says so and has
**Cancel**. When any of it fails, or Home has not read the file's folder, the
file opens as text. The desktop's root does not include the check, for which
it has [no room](measurements/constant-controls.md#in-home).

So whoever changes main also chooses the check, without a new desktop. Home
keeps the first one it prepared until it restarts. The check gets the file's
text, its path and the channel for its answer, and no file session, gateway
or network.

### Sharing source by hash

The shareable identity of a function or constant is its **source hash**. It names an
immutable definition containing its logical name, canonical source and direct
references, each a pair of a logical name and the source hash of the definition
it reaches. An instance that has just the hash of `app.pong.main` can retrieve
those objects recursively. Names display and edit the program. Hashes select
the exact source, including when a different version of the same name exists
in the receiving Garden. A namespace hash also brings its other members.

Checking a private file does not select it for a build or publish it.
For example, leave `palette.g` out of Weather's selection unless Weather
needs it. To share just `const HIGHLIGHT u32 = ACCENT`, derive
`palette.HIGHLIGHT` from `palette.g` and publish the resulting hash.
The recipient gets the expression and its exact `palette.ACCENT`.
An unrelated private entry stays out of that closure. A desktop
[applying a theme](home.md#trying-g-constants-in-home) copies all the
reviewed colors by value, including defaults it resolved locally.

```mermaid
flowchart LR
  P["app.pong · 100"] --> M["main · 101"]
  Q["app.pong · 105"] --> N["main · 106"]
  P --> R["app.pong.render · 103"]
  Q --> R
  R --> F["render.frame · 104"]
  P --> H["handle_input · 102"]
  Q --> J["handle_input · 107"]
  M --> H
  N --> J
  M --> F
  N --> F
  H --> I["sys.InputRecord · 200"]
  J --> I
  F --> W["sys.wgpu.create_instance · 201"]
```

These numbers stand for hashes. The G fixture spells the two functions
`handleinput` and `createinstance`.
Editing `handle_input` changes its source hash, its callers' source hashes
and their containing namespaces up to the root. Both versions still share `app.pong.render` (103).
Reading 100 always gives the first tree. Diff and merge compare the canonical
texts to identify the definitions a person edited.

A source hash can be fetched over a direct link or through the Garden AP
from an online publisher. Published symbols such as `rsms/pong` are planned.
A person could pin the resolved hash or follow the name for updates.
[Two-instance recipe](running.md#share-a-program-between-two-gardens) ·
[Published symbols](source_plan.md#sharing-and-boot-from-a-source-root)

A namespace can be shared by its own hash when it has definitions and
no child namespaces or binaries. Use `garden src hash main display` to
obtain the first word, then publish and add it like a function. Inspect
either installed snapshot with `garden src list --pin HASH display`.
The [pack](source-pack.md) retains the namespace comment, free comments,
member order and all members' dependencies. To run one of its programs,
add that member by its hash locally and run the resulting function pin.

```mermaid
flowchart LR
  N["display hash"] --> M["display.main"]
  N --> U["display.unused"]
  M --> F["display.FOO"]
  M --> I["display.ICON and its Blob ID"]
  N --> F
  N --> I
```

Home lists installed programs by source hash, skipping constants and namespaces.
Source verifies the object at that hash in the authored store or the local
cache. A singleton group
gives the entry name directly. A selector names a recursive group and
the member's position in it. Source verifies the entire group's encoding
and reads the declaration keyword from the entry's text to distinguish
a constant from a function. If a required object is unavailable, the
row keeps the pin's hash and shows `<unavailable>`. A readable name says
nothing about the availability of the program's dependencies. Installation,
publication and execution still require their respective checks.

For a typed launch, `SOURCE_HASH` with `SOURCE_BUILD_PINNED` accepts
an installed or on-demand **function source hash** in `where` and the
expected argument declaration's full name in `name`. Each request checks
the pin's current flags and matches the full name of the single named,
non-generic parameter. Source returns the entry's code hash and the
declaration's source hash as two hexadecimal words. [Home](home.md)
checks the second against the declaration hash it was built with
before using the first with `spawn prog`. A structurally compatible
executable alone cannot identify the declaration.

Source keeps these facts with the live pin's checked blob IDs. The
parameter's resolved token selects the declaration when Source verifies
the closure. Distinct source hashes keep separate pins even if they
compile to identical code. Dropping the pin discards its facts.

After restart an unchanged run-only pin can use its [saved blob IDs](store.md)
to renew filesystem holds. The first typed query or launch still checks
the closure to recover the entry and argument facts. For other pins or
an unusable record, the first hold refresh or pinned query checks the
closure. The source pin holds no executable or file grant.

A local G system is selected by the source hash of its root function.
Changing a child named by `prog` changes that hash. The packaged desktop
still uses the identity of its Bedrock, init and role line. Published
system names remain planned.

## 4) The graph

```mermaid
flowchart LR
  R["ref: main, per replica"] --> K["commit<br/>root, parents, clock, author, message"]
  K --> P["parent commit"]
  K --> N["namespace: the root<br/>its comment, its entries in their order"]
  N --> N2["namespace: apps"]
  N2 --> N3["namespace: tests.clicker"]
  N3 --> D["definition: main<br/>canonical text and named source references"]
  N --> D2["definition: print"]
  W["session, in root 1 of the store<br/>base commit, working root"] -.-> N
```

The graph is root 0 of the source cell's default store, a tree
(docs/kvt.md), so the replicator keeps it in step with the other
Garden's without knowing what it is. The source cell runs under the
label `source` in every run. Init opens its default store under that
label (bedrock/space.c, `boot_space_id`), so the graph is one
store from boot to boot and the same tree in every Garden.

- **Objects** are immutable and named by content: key `o` and the
  hash, value a kind byte and the bytes, the hash SHA-256 over both.

  - A **definition**: its full name, canonical text and direct source references
    (section 3). Kind 4 groups mutually dependent definitions and also
    stores singletons. Kind 5 selects a member of a multi-definition
    group. Kind 1 stores the canonical text under its text hash.
  - A **namespace**: its comment; then its definitions and free
    comments in their order, a definition as its name and its source
    hash, a free comment as its text; then its child namespaces and
    binaries sorted by name, each a kind, a name and a hash, a child
    namespace's or for the kind `binary` the content hash of a binary
    (section 8). The order is the list itself: no entry carries a
    position, so two Gardens that hold the same source hold the same
    object. An edit writes changed texts, the definitions reaching them,
    and their ancestor namespaces. Unaffected objects are shared.
  - A **commit**: the root namespace's hash, zero, one or two parents in
    hash order, a clock (the tree's hybrid logical clock), an author
    and a message.
- **Refs** are the only mutable entries: key `r`, the writing Garden's
  replica id, and a name; value a commit hash. A Garden writes only its
  own. Last-writer-wins, which is all the replicator does, is then
  always right: two Gardens never write one key. Section 5 says how the
  heads meet.
- **Ref advancement** requires a [structurally valid tree](#structural-commits).
  A ref can name a revision that fails an explicit `check` (section 6).
- **Sessions** are uncommitted work: a base commit and a working root
  namespace, in root 1 of the same store, a plain map. The replicator
  syncs root 0 alone (docs/kvr.md), so a session stays in its Garden. A
  put writes its objects into root 0 and then the session's entry; the
  cell's commit of the space makes both durable together, and a put cut
  short between the two leaves objects nothing names, which is harmless.
  A session costs the objects it writes and nothing else. It has a
  name its opener gives it, an agent's or a task's, and lasts until it
  is aborted: a commit leaves it open on the new commit, and nothing
  expires it. A session can hold an experiment indefinitely. Export
  accepts a session as well as a commit (section 7), so a build can
  be made from either. A local session name alone gives no privacy
  guarantee for root 0 objects. Keep [personal preferences](spaces.md#settings-as-documents)
  with their owner.
- **Nothing is reclaimed.** A deletion in a tree is a tombstone that
  wins over the other Garden's copy, so sweeping an object here could
  take it from a Garden that still names it. The objects of abandoned
  sessions stay. A definition is hundreds of bytes; this is revisited
  when the store measures otherwise.
- **Limits.** Today's editable graph reads a tree whole into the
  compiler. The following limits apply to that representation. The
  [directory reader design](source-build.md#load-namespaces-on-demand)
  lets a project exceed the parser's working set. Operations that visit
  every file are to [read one at a time](source_plan.md#reading-a-whole-tree-file-by-file).

  | limit | value | why |
  |---|---|---|
  | a name | 64 bytes | `NAME_MAX_BYTES`; one length byte in a namespace object |
  | namespace depth | 8 | `NS_DEPTH_MAX`: a full name's buffer is fixed |
  | entries a namespace | 4,096 | `NS_ENTRIES_MAX`; at 98 bytes a definition's entry the object stays under half a tree value |
  | namespaces a tree | 2,047 | `NS_MAX` less an entry that is not used. The root is one of them. A lookup scans them |
  | a tree's text, as full forms | 24 MiB | `SRC_MAX` excludes identifier quotes. Full forms qualify references, so the files can reach this limit well before their lengths add up to 24 MiB |
  | a tree's tokens | 6,291,456 | `LEX_TOKENS_MAX` counts implicit semicolons and file ends too. The syntax tree has the same limit in nodes |
  | an object | 1,048,534 bytes | `KVT_VALUE_MAX` less the kind byte: an object is one value of the tree |
  | sessions | 16 | a table read whole at every open |
  | a session's name | 1 to 64 bytes of `a` to `z`, `0` to `9` and `-` | a key, and a word on a command line |
  | a ref's name | 1 to 58 bytes of the same | `GRAPH_REF_MAX`: `merge-` and it name a session (section 5) |
  | an author | 255 bytes | one length byte |
  | a message | 65,536 bytes | |
  | a history walk | 65,536 commits | the bound of `log`, and of the commits a merge walks from the two heads to their base |
  | conflicts a merge | 65,536 | a session's are read whole by `conflicts` |

### The bytes

[The store contract](store.md#the-source-graph) defines the keys, objects,
sessions, conflicts and order of store creation.

### A write is an import

```mermaid
flowchart LR
  W["the working root's objects"] --> F["its files, in memory:<br/>every stored definition in its full form"]
  E["the edit: a text put, an entry deleted,<br/>moved or placed, a directory read"] --> F
  F --> U["parsed and resolved as one tree<br/>(a text may mix the forms)"]
  U --> R["each definition in full, with its named source hashes"]
  R --> O["the objects that are new written#59;<br/>the namespaces above them#59; the session's entry"]
```

- **A tree is read whole.** The working root's
  namespaces and definitions become the files of a tree in memory, a
  stored definition as its full form, and the compiler reads them as it
  reads `src/`: one unit. Nothing in the compiler is incremental to
  keep in step. As the tree grew, [repeated reads](measurements/source-kept-tree.md)
  came to dominate listings. So `show`, `find`, `list`
  and `hash` keep the tree they read in the source cell's memory, and
  a later one of them takes it when its where names the same root,
  which names the same contents, and no operation began with
  `graph_begin` between (lang/graph.c). `show`, `find` and `list` keep
  it resolved and take it as it is. A `hash` checks from the definition
  it names, so it parses the kept tree again, unresolved, and the
  `show`, `find` or `list` after it resolves it again; neither loads
  the tree's objects from the store or checks the stored tree again,
  which passed when the tree was read. A function's selection in Home,
  `find`, `hash` and `show`, reads no tree whole after the listing it
  was selected from (docs/measurements/source-function-click.md).
  Reading history, a commit ID or the list of sessions opens fresh
  store readers without using the compiler's work memory. The next
  definition or listing can reuse the resolved tree if its root still
  matches. Operations such as `diff` and `check` begin with `graph_begin`
  and drop the kept tree.
  A `drop` of a pin does not begin with it, touches no tree and leaves
  the kept one.
- **Every write is that tree edited and read again.** A put splices its
  text, in the short form as a person wrote it, into the namespace's
  file among the stored full forms; a delete drops an entry; an import
  takes a directory's files in place of all of them. Then the tree is
  parsed and resolved, every definition is rendered in its full form,
  and its direct dependencies are bound to their source hashes. New
  objects are written with their ancestor namespaces up to the root. Nothing
  else writes definitions, so the graph is at every moment the import of its own
  export: the mirror's round trip (section 7) is the invariant of every
  operation, not a property to keep by care.
- **What a write refuses** is a text that does not parse, and a tree
  whose names are not a table: a name defined twice in a namespace, a
  constructor of two enums of one namespace, a namespace and a
  definition of one name, a limit passed. Then nothing is changed.
  Sessions and commits can both contain missing references and type
  errors. Use `check` for diagnostics (section 6).
- **Move resolves references in the original session tree.** Moving a
  definition rewrites its references and those to its enum constructors.
  Moving a namespace carries its ordered entries, comments, child namespaces
  and binary leaves. References in every definition follow their target's
  new full name. For a qualified missing member in a draft, the move writes
  the known prefix as an absolute namespace. This keeps its meaning even
  when the move brings a nearer namespace into scope. Export uses the
  shortest unambiguous spelling for resolved definitions.
  The namespace destination must be vacant and outside the subtree. A swap
  takes three moves through a free name, then one commit.

  ```mermaid
  flowchart LR
    A["Resolve session tree"] --> B["Render references using destination names"]
    B --> C["Reparent and rename subtree"]
    C --> D["Read and validate edited tree"]
    D --> E["Publish session root"]
  ```
- **The store's pages.** A write copies the pages it changes and frees
  none (docs/kv.md), so the store grows with every operation whatever
  the objects are. On the Mac `lang` compacts at the end of a command
  that made the store take a new block, once it holds four: a
  compaction for every 2 MiB written. The source cell has the same rule
  after every operation that changed the store, and then commits the
  store's space alone with `SYNC` before its answer ends, since the
  answer is the asker's word that the write is kept. If write preparation,
  compaction or the Space commit fails, the source cell restores the
  committed revision through a snapshot mapping, one block at a time.
  This also rolls back earlier KV transactions in the same operation.
  When a write grant succeeded, Source commits the restored bytes to
  release its reservations. As with any unchanged write, a watch may see
  a new Space generation with the same graph hash.
  The source cell commits a local pin change before it advertises a
  publication, stops serving one, or reports a completed install. A compaction moves
  pages and no entry, so the tree's root hash, all the replicator
  compares, stays.

## 5) History, sync and merge

- **A commit advances a ref only as a descendant** of what the ref
  holds. Otherwise the two are merged first.
- **The base is the nearest common ancestor**, found by a walk from
  the two heads in the order of the commits' generations, largest
  first: a commit holds its generation, 1 with no parent and else 1 +
  the largest of its parents' (docs/store.md), so a commit's children
  are all walked before it. Each commit is marked by the heads that
  reach it; one both reach is a nearest common ancestor and makes what
  is below it stale, and the walk ends when everything it holds is
  stale. It is exact, and it goes as far as the heads' divergence, not
  their history: the bound of 65,536 commits (section 4) is a bound on
  that. Of several nearest common ancestors, a criss-cross, the base is
  the one of the lowest hash; with none, two trees imported apart, it is
  the empty namespace. When the commit merged in is the ref's head or
  below it there is nothing to do; when the ref's head is below it, or
  the ref has no commit, verify the incoming tree and fast-forward.
  This is how a ref is branched from another.
- **Merge is three-way over names.** The two sides' namespaces are
  compared with the base's by descending only where hashes differ: a
  namespace both heads hold alike, or that only one changed, is taken
  whole from that side. For each full name:
  - changed on one side: that side's;
  - the same on both: that;
  - changed differently on both, or changed on one and deleted on the
    other: a **conflict**.

  A namespace's comment is merged the same way, as one more thing the
  namespace holds. A namespace one head deleted, which holds nothing
  once merged, is gone.
- **The order is merged as a list, after the names** (lang/order.c),
  and never conflicts. The two heads are taken in the order of their
  commit hashes, the lower first, so that a merge one way and the
  other is one computation. A definition is the same entry on all three
  sides by its name, a free comment by its text and its occurrence of
  that text; the list holds the definitions the merge above kept, a
  free comment of the base that both sides still hold, and one a side
  added, so that a free comment a side changed is the old one gone and
  the new one placed. What a side moved is what a longest increasing
  run of its base entries' base positions leaves out, the run's
  predecessor the earliest on a tie and the run the one that ends
  first. The base's entries no side moved are the skeleton, in the
  base's order. Every other entry is placed by the side that moved or
  added it, the lower head when both did, and falls in the gap after the
  nearest skeleton entry before it on that side, or at the top; a gap
  holds the lower head's entries in its order, then the higher's. So a
  run that one side added or moved stands together, where both sides
  put entries in one place the lower head's go first, and the result is
  a function of the two heads and their base. An entry put directly
  after one the other side moved away stays in its gap and does not
  follow it, since following can make a cycle: with a base `p c1 c2 q`,
  one side `c1 c2 q p` and the other `p q c1 c2`, p would follow q and
  q p. A wrong order costs a reader a heading a line off and the
  checker nothing, so a merge does not stop for it.
- **Verify the resulting source.** Refuse a tree that does not parse,
  contains a definition and a namespace of one name or exceeds a
  representation limit. No session can hold it. A
  definition whose full form in the merged tree is not the text the
  merge took reads a bare name otherwise than its side did (decision
  37), a function `push` from one side beside a caller of the builtin
  from the other: a **rebound** conflict, which the session holds as the
  merged tree reads it.
- **A clean merge makes an automatic commit** with the merged
  root, the two parents, a zero clock, no author and no message. It is a
  function of its parents alone, so two Gardens that merge the same two
  heads make the same commit and need no third. When the base and both
  heads use text-only definitions, the automatic merge writes text-only
  definitions too. A Garden upgraded to bound definitions therefore
  agrees with an older Garden on the exact commit for that history.
- **Source conflicts need a session** holding the merged namespace, with
  each conflict listed with its name and the hashes from the base and both
  heads (docs/store.md, "A conflict entry"). When both sides changed a
  name, or one changed it and the other deleted it, the session keeps our
  side's value or deletion. A rebound definition reads as it does in the
  merged tree. For `merge` our side is the ref's head. For a `commit`
  that found its ref moved, it is the session's own new commit. The
  session's base is the ref's head and its other the commit merged in.
  A person or a model
  resolves each conflict by a write that names it, a `put` or a `delete`
  of the name (a delete of a definition, or of a namespace whose comment
  conflicted, that the session no longer holds keeps it deleted), a
  `move` from it or its enclosing namespace, a `replace-all` of its namespace or an `import`; a delete
  or a replace-all of a namespace names its comment and the definitions in
  it, not the namespaces under it. It commits with both parents once
  none is left, and that commit may keep the base's root whole. A merge
  between a C rebuild and a G port records the executable digest from the C side and the definition's
  text hash from the G side. Import the chosen mirror or delete the conflicted
  name in the session to resolve it. There are no conflict markers
  and no merging inside a definition.
- **When the replicator fills the store** the source cell hears the
  notice, a message on its sync endpoint once the runtime has applied a
  batch (docs/kvr.md 5), and when no request is in hand it meets the
  refs (`graph_meet`, lang/merge.c): each ref another replica holds is
  merged into this Garden's ref of its name as `merge` does. Equal, or
  ours a descendant of theirs, nothing; theirs a descendant of ours, or
  no ref of ours, ours moves to it after structural verification, which is how a new
  Garden gets `main`; otherwise the merge above, whose automatic commit
  both Gardens make alike. A merge that is not clean makes the session
  `merge-<ref>` when one of the 16 is free, and is left for the next
  notice when none is; a fast-forward or a clean merge never waits for a
  session. While `merge-<ref>` holds a merge, its other commit not zero,
  or work not committed, the meet leaves that ref to the person; a
  `merge-<ref>` that its commit left with no merge and no work is
  dropped before the next merge. A ref that names a commit the store
  does not hold yet is refused as any merge refuses it, and taken again
  at the next notice. What the meet says goes to the cell's log after
  `source: `. The store is made a graph's before the cell first waits,
  since the runtime applies a batch in a wait, and one applied into an
  empty root 0 would make it a tree before root 1 could be forked from
  it.

## 6) The operations

The [Home editor](home.md#editing-a-namespace), `garden src` and the
`garden_src` MCP tool reach Source through the [gateway](m6.md#3-the-gateway).
It passes the same [request struct](../cell/source.h) over the Channel
after checking kind and lengths. Source validates every field. Put,
replace-all, commit, import and blob text travel in the same transfer
object as a binary push, up to `SOURCE_TEXT_MAX` bytes per request.

A larger mirror import sends consecutive pieces with offset, total length and
SHA-256 of the complete stream. Source holds one partial transfer in
private Memory. Each nonfinal piece returns `SOURCE_CONTINUE` and leaves
the graph untouched. Verify the final digest before import.
A new transfer can replace an abandoned one. A writer whose offset or
digest no longer matches must restart its transfer. The 40 MiB framed limit
covers the canonical tree, namespace paths, binary digests and framing.
For bound definitions the compiler budgets two extra bytes per token.
That covers backticks on an identifier or a space after `--` in an old
comment. Source can bound the framed size without rendering the mirror.
For text-only history it measures the rendered files. Import still
checks the source, token and nesting limits on the editable spelling.
A blob put is
always pieces, each with its offset, the blob's length and a number its
sender picked for the put, and the source
cell holds none of them: it hands each to the file system and answers
`SOURCE_CONTINUE`, and the piece that reaches the length seals the blob
([Storing and reading](file_system.md#blob-constants-in-g)).

Source writes [compiler output](../lang/out.h) and export records into its
reply object, waiting for each `PART` to be taken before reuse. See
[the port protocol](m6.md#3-the-gateway) for validation and replies.

| operation | what it does |
|---|---|
| `open ref session` | a session of that name on the ref's head, or on nothing when the ref has no commit; refused when the name is a session's or a ref's, or 16 are open |
| `sessions` | the sessions: each one's name, ref and base, followed by the other parent of a pending merge |
| `show name [columns]` | the definition in short form, in a session or at a commit, and the comment and head of each definition it refers to; with a width, 20 to 400 columns, the request's `columns`, laid out to fit it, which is not the stored form but reads back as it ([Reading and checking](lang.md#reading-and-checking)) |
| `list namespace` | its entries in their order: names, kinds, stored source hashes, and each free comment's text where it stands |
| `find where name [--refs]` | Matching definition heads. Only `--refs` walks references to each match. |
| `put namespace text [after name]` | one or more definitions into the session, and the free comments of the text, the one at its top among them, as headings, in the text's order: a definition that exists is changed where it stands, and what is new goes after the entry named, or at the end, together. A put deletes nothing, and is how one definition is changed; a text that does not parse changes nothing. It answers the session's new root, 64 digits on a line |
| `replace-all namespace text` | the namespace's comment, entries and order become exactly the text's, a file's: every definition the text does not define is deleted. It answers the session's new root, then a line `deleted: a, b` naming the definitions it deleted, in their old order, and no such line when it deleted none. This is how a heading or a namespace's comment is changed or removed, and what an import does to every namespace |
| `delete name`, `move name name` | the entry removed or renamed; a move carries a definition or namespace subtree and rewrites its references throughout the session. A single definition moved across namespaces goes at the end. A persistent root's move makes another root, since a root's key is its name (docs/lang.md 3): what was kept under the old name stays there. A delete of a namespace's name removes a namespace that holds nothing |
| `place name [after name]` | the definition moved within its namespace: after another, or to the top |
| `check` | the session's namespace checked; the diagnostics of docs/lang.md 5 |
| `commit message` | Save the session on its base, then advance the ref or merge into its newer head. Source conflicts stay in the session. |
| `merge ref where [session]` | the commit at where, a ref or a commit, merged into the ref (section 5), refused when the ref's name is a session's: nothing to do, a fast-forward, the automatic commit, or the merge session named, which without a name is a refusal |
| `conflicts session` | a merge session's conflicts, each its kind, its name and its three text hashes |
| `abort` | the session dropped |
| `log`, `diff a b` | the history of a ref; the names that differ between two commits |
| `hash [name]` | the source tree root, or the stored source hash, code hash (or `-`) and name of the requested definition or namespace |
| `build name` | the program's binary made and cached (section 10), or the diagnostics |

- **An explicit check** verifies resolution and types across the tree.
  Each `main` and each function named by a `prog` must pass whole-program
  checks. Section 12 covers definitions no program reaches. An error, an
  unresolved name included, holds back only what reaches it. Each
  definition's errors are said once, by the first pass that finds any. So
  another error in that definition, or one in what uses it, can appear once
  the first is gone. In a tree with a name defined twice, so can any that the
  first pass does not look for.
- **Where an operation reads** is a session by its name, a ref by its
  name, which is its head, or a commit by the 64 digits of its hash. A
  session never has a ref's name, so a name is one or the other.
- **Commit** verifies the tree and refuses unresolved source conflicts
  or an unchanged root outside a merge. If the ref moved, commit the
  draft on its original base and merge that commit into the new head.
  For example, a draft may return `sheet.COLOR` as a string while its
  base still declares an integer. If the head changed the constant to
  a string, the merged revision can pass `check` even though the draft
  commit fails it. Competing edits to the constant require resolution.
- **On the Mac** the operations are `lang graph <store> <operation>`,
  the store a file that holds a key-value store's bytes
  (docs/store.md), read whole, written back whole through a rename
  when the operation changed it, and locked for the length of a
  command, so that several agents' commands take turns. A text comes
  on the standard input. Every operation but `build` is built, with
  `import` and `export`, and with `abort` and the writes taking the
  session's name first ([The source graph](lang.md#the-source-graph)).
  Offline `lang graph` export accepts a trailing `--source`, which also
  writes a tree too large for one import.
  A merge that made a merge session ends with status 3, done and
  waiting for a person, on which the store is written as on 0.
- **In a Garden** they are `garden src <operation>` with `lang graph`'s
  words, on the instance's graph: a text on the standard input, the
  output on the standard output, the diagnostics on the standard error
  as they come, and the status as the exit status. Every operation but
  `build` is served (G2). See section 7 for the two forms of `import`
  and for `export`.
- **Two requests are not the graph's.** `SOURCE_BLOB_PUT` and
  `SOURCE_BLOB_READ`, `garden blob put` and `garden blob read`, keep and
  read a public blob of the instance's file system and touch no session
  ([Blob constants in G](file_system.md#blob-constants-in-g)).

[Home's saved program window](home.md#opening-work-and-programs) supplies
a function source hash in `base` with `SOURCE_BASE` on LIST, SHOW or OPEN.
These requests also accept a namespace hash with an explicit name on SHOW.
Source verifies the closure of an installed or on-demand pin locally.
LIST and SHOW read it without creating a session or following a ref.
OPEN requires fresh session and ref names. The new session starts with
that closure as its working tree and an unborn base.

SHOW with `SOURCE_DEFINITION` returns editable text for one definition,
omitting the heads of the definitions it uses. For a function pin, an
empty name requests the entry and its full name on a line before the text.
PUT with `SOURCE_DEFINITION | SOURCE_IF_SESSION` takes the full name
of an existing definition. It rejects a rename or additional definitions.

On SHOW, LIST, HASH, PUT, REPLACE_ALL, IMPORT, CHECK, DIFF, COMMIT or ABORT, `SOURCE_IF_SESSION` requires
the named session to remain an ordinary draft on the ref in `where`.
The field `base` holds SHA-256 of the base commit followed by the working
tree hash, each 32 bytes with zero for an unborn base. SESSIONS with a
session name reads its ref, base, tree and merge parent in one snapshot.
The source cell compares the ref and digest while serving each guarded
request. SHOW, LIST and HASH read the matched draft. A mismatch returns `SOURCE_CHANGED`.
A successful PUT returns the tree hash for the next request.

## 7) The mirror

- **`garden src import <session> <directory>`** reads a complete tree
  into an existing clean session with a committed base. Use this for a
  [checkout update](running.md#update-development-source). It ignores
  `.base`, writes no files and moves no ref. Names absent from the
  directory disappear from the draft. It refuses an empty directory,
  the reserved session `mirror`, edits and pending merges. Each request
  uses `SOURCE_IF_SESSION` with the tree of the base commit, so an edit
  during transfer stops the import. It prints the new tree hash, or
  `unchanged <base commit>` when the trees match.
- **`garden src export [<where>] <directory>`** writes a commit,
  `main`'s head unless `<where>` names another or a session, as the
  tree of section 2 and records the commit's hash in
  `<directory>/.base`, which git ignores. **`garden src import
  <directory>`** opens the session `mirror` on `main` unless it is open,
  imports the directory's files into it on the base `.base` names, and
  commits it, so an import is an ordinary commit and a directory edited
  while the graph moved on is an ordinary merge. On success it exports
  the resulting commit into the directory and records that revision in `.base`.
  Commit verifies the expected session root in the same graph operation. If another
  writer replaced it, the command asks for a retry and leaves the local files
  intact. A later ref advance cannot change the export. Before writing the
  accepted revision back, Garden takes the directory's exclusive lock and
  compares its files and `.base` with the original snapshot. If either changed,
  it keeps the newer local state. An export error after commit reports both
  the accepted revision and the reason the export failed. A merge session, status 3, leaves the session and
  the directory as they are for a person to resolve. The mirror needs
  no mechanism of its own: both are loops over section 6's operations,
  the directory read and written by `garden` (host/macos/cli/source.swift)
  by the rules `lang/dir.c` and `lang/mirror.c` follow on the Mac.
- **What each touches.** Import reads G files and export writes them. A
  blob constant travels as its text, and the mirror carries no blob's bytes.
  An edit that needs the same name for a file and a
  directory is refused before its root is published. The Mac CLI keeps the locked directory descriptor through
  publication, stale file removal and rollback, including when the directory
  is renamed during export. Files that are not G files remain under the user's
  control. Each mirror entry is opened relative to that locked descriptor,
  and symbolic links are refused rather than imported or exported.
  [Blob recipe](running.md#programs-with-blob-constants)

  An export writes
  every namespace's file, removes a `.g` file and a directory left
  empty that the tree has no namespace for, and takes a session too,
  recording the session's base. A namespace that holds nothing and has
  namespaces under it is a directory and no file, as `src/tests/` is,
  and a directory that holds no namespace's file is no namespace, so
  that an export and the directory it came from list the same files.
  Import and direct compilation resolve names in this same tree.
  On the Mac the import is a write of a session, `lang graph <store>
  import`, and the mirror's import is that session opened, the write and
  its commit. An import of a directory with no
  `.base` is based on the ref's head, and one into a ref with no commit
  is its first whatever `.base` says. An import that changes nothing
  commits nothing and says the root's hash. One whose `.base` is not
  the session's base moves an unedited session to that commit, so that
  its commit is the merge of section 5; an edited session is refused,
  since the import would drop its edits.
- **A change of the language's words.** A definition is kept as its
  text (docs/store.md, "A definition"), which the build that reads the
  graph parses. After a change that retires a word, as A11 retired
  `vec`, `fix` and `bound` ([PR 208](https://playbit.garden/historical/pr208.md)), a graph written before it
  holds text the new build cannot read: every operation that reads a
  tree ends with `lang: the stored tree does not parse`. So the graph
  is exported with the build before the change, `garden src export src`
  for `main`'s head and `garden src export <session> <directory>` for a
  session to keep; what it holds that `src/` lacks is written in the
  new words, and `garden src import src` with the new build takes the
  tree. Its commits from before the change stay readable only by a
  build that reads their words.
- **The round trip is a host test.** `make test-host` imports
  `src/` into an empty graph, exports it, compares every `.g` file's
  bytes with `src/`'s and the two lists of them, and imports the
  export into a second empty graph for the same root hash. The compiler and
  the graph's code build for the Mac as the key-value store's do
  (`lang` and a test beside `_build/kvtest`), on a store in a buffer, so
  the test needs no running Garden. The `binary` files `make`
  wrote are part of the tree it tests. Nothing on the Mac reads a space
  out of a Garden's store image, and nothing here adds that: the Mac's
  copy of the source is the export.
- **Which side is canonical is then a policy.** While the round trip
  holds, a graph lost to a store format change is rebuilt by one import,
  short of its history, which git kept. So the graph is canonical from
  G1, which brought the source cell, and `src/` in git is its
  export: the backstop, what a pull request shows, and what today's
  file tools edit. The [import and export commands](running.md#source-graph-and-boot-roots)
  move a change between the two.
- **`make` keeps building from `src/`** with the host `lang`, for
  the test recipes and for the first binaries of an empty Garden. The same
  definitions give the same code hashes on both sides, which is tested.

## 8) Init and the root function

Bedrock runs the [slot's pinned Bedrock and first cell](store.md#the-boot-space).
The installed first cell holds Instance management rights and the
writable boot Space, which can replace Bedrock itself. Selecting a G
root cannot increase its grants.

| Boot | First cell | What chooses the programs |
|---|---|---|
| Packaged (v2) | [C init](../apps/init.c) | The role line. Home owns the display unless an explicit compositor does. |
| Source (v5, previously v3 and v4), `wchan int` | C init | Each service receives its own [reachable selection](system.md#booting-a-staged-system-offline). The G root may request desktop services once before sending `1` for readiness. Without services init answers PING and HALT. |
| Source (v5, previously v3 and v4), [startup record](system.md#two-handoffs-and-one-confirmation) | [G bootstrap](../src/sys/bootstrap.g) | The [offline root](system.md#booting-a-staged-system-offline) starts children from the retained selection. No agent service. |

### Initial grants and tests

The first cell reads [`std.instance.Boot`](../src/std/instance.g) by
ordinary `recv`. Bedrock tags optional attachments in order. Display,
Input read and write, public assets and Instance READ and WRITE precede
the optional duplex UDP endpoint. Other ports each have a message and
duplex grant. The boot can also supply a Clipboard device, GPU ring
and filesystem options. `WORDS` carries the boot Space and the count of
`BINARY` messages to follow. On a test line Bedrock adds up to eleven
[binary grants](mailbox.md#8-in-bedrock) as init’s pulls free slots. A
source boot has no pending binaries. Tags confer no additional rights.
[Moves and loans](mailbox.md#5-handle-rights-moves-and-loans)

A binary on the command line bypasses slot selection. Bare tests run
roleless cells directly. With roles or a peer, `first=<cell>` selects
init in the last slot. It receives the other binaries as Memory and
starts them in line order to preserve test indices. Keep `fork=`,
`snapshot=` and `discard=` on bare runs. Development loads use gateway
discard. Init wires the roles and peer ports. It queues the grants of the
vault, llm cell, QUIC provider and AP client before starting each, since
the run goes on when one of them exits. Frames, input and port
wakes follow the actual holders. The replicator still needs an explicit
flag for [writer exclusion](kvr.md).

On a managed source boot, C init opens the approved
[selection](system.md#managed-boot-v4) and starts the root
under `#system` with a readiness writer. A [`prog f`](lang.md#cells) in
the root names the checked code hash of `f`. On both source paths the
first cell ends when the root exits. [Restart and fallback](#staging-and-boot)

### Desktop services and authority

The [desktop entry](../src/sys/garden.g) calls the [G supervisor](../src/sys/desktop/root.g).
A custom root can spawn children
before requesting services. Its frozen `Services` record names Source by
content digest and the gateway, vault, clipboard and GPU relay by code
hash. The root supplies a buffered reply writer. C init resolves
those identities in the selected slot and controls labels,
flags and delivery. It waits for Source to open the graph and retained
runs. Missing GPU port or loss of Source, gateway or GPU relay ends this
desktop.

The installation grants a **selected desktop** access to its workspaces.
Choosing a desktop for current or returning to good authorizes that
selection to run the display owner and filesystem with personal data.
Review the programs before choosing. A trial slot has a separate
`#display` store and no installation filesystem. Trials still share
Source. Use a disposable profile for experiments.

- Before requesting services, the root may send `prog fs.main`. Init
  checks the selected image's `rchan sys.fs.Mount` argument before
  mounting its existing archive with a fresh epoch. Source gets a
  session for public blobs. Mount and session recovery use the checkout
  path without a [vault compartment](vault.md), even after a restart.
- [Start](../src/sys/desktop/root.g) carries two independent choices.
  The program selects a checked executable within the slot. The data
  request selects the Home or Drawings workspace. Init checks the
  `rchan sys.home.Attempt` argument and supplies the original
  [independent start](system.md#two-ways-to-start-a-program). The root
  cannot supply an arbitrary label. The installation reserves all three
  labels against operator start and retirement on the source desktop.

The argument check proves compatibility. Authority comes from the
installed choice. The binding survives collection, offline boot, edits
and rollback without consulting the current compiler cache.

Both desktops use [one gateway](../src/sys/gateway.g) and session setup.
Init delivers restricted grants directly to the recipient.

- The gateway gets Instance READ, a read clone of scene inspection Memory
  and a channel to Source when present. An agent port adds Input WRITE.
  Home can inspect and edit through its link. After confirmation, a
  verified gateway can also start a [disposable draft](m6.md#3-the-gateway)
  for Home. Init names that gateway to Home while withholding a management
  identity from Home on the other end.
- On the source desktop, application management requires the
  [verified installation](source-build.md#verified-installations),
  the owner's [approval of the running selection](system.md#approving-a-system-on-one-instance)
  and the image's own gateway in it. Otherwise HALT is
  the only init request over the agent port. On confirmed current the
  verified operator can inspect slots, [stage a Source root and choose
  a prepared build](#staging-and-boot). Home can suggest a commit for
  review. It cannot read the slot listing, stage or choose.
  Only init can confirm this desktop after presentation.
- Init verifies the vault before granting its port and preserves its
  [label and retirement protocol](vault.md#retiring-a-programs-stored-data).
  The managed desktop and native device require the image's verified
  [clipboard](clipboard.md). Local copy and paste still work without
  a verified installation. Init keeps clipboard administration and gives
  each Home a fresh private port. The root cannot register clients or
  unlock the vault.
- With the [peer port](kvts.md#projects-on-one-port) each Home also gets the
  vault compartment for [pair secrets](vault.md#secrets-shared-with-other-gardens),
  except on a trial slot. It gets no control of the vault.

### Desktop recovery

On the [packaged desktop](store.md#the-boot-space) C init supervises
the owner and collects both loans. An owner that ends before init has
sent its grants is handled like one that ends just after. On the [source desktop](../src/sys/desktop/root.g)
the **G root owns Display and scene Memory and supervises Home**.
C init still manages the GPU stream, restricted grants and independently
funded clients.

The [system composition](../src/sys/garden.g) supplies the
[optional model](running.md#an-optional-model-on-the-installed-desktop)
to the supervisor once. The shipped choice is `None`. Today's configured
choice is a `prog rchan llm.Grant`. The supervisor can start a declared
dependency once, before the Home recovery loop. A decoded code hash
alone cannot start a model outside its selection. Such a model needs
[explicit preparation](system.md#preparing-and-starting-software).

The model's budget comes from the supervisor's
share, separate from Home. The supervisor keeps the Cell and the grant
writer. Each Home gets a fresh client pair alongside its loans. The first
display requests a separate GPU stream for the model. The relay keeps
that stream alive when the display exits.

```mermaid
sequenceDiagram
    Garden->>Root: Optional model chosen for this desktop
    Root->>Model: Start separately with grant reader
    Root->>Home: Loans, client A and GPU reply writer
    Home->>Relay: Mint a stream, reply to Root
    Relay-->>Root: Stream ends
    Root->>Model: GPU grant, then client A
    Home->>Model: Ask
    Home-->>Root: Fault after presentation
    Root->>Replacement: Loans and client B
    Root->>Model: Replace client A with B
    Model-->>Replacement: Ready when loaded
```

1. **Lend.** Init's first reply transfers Display and writable scene
   Memory to the G root with READ, WRITE and TRANSFER. The root sends
   the display program and a reply writer. Init starts the owner independently
   with two RECV-only readers, one for loans and one for session grants.
   It remembers the incarnation and returns the Cell and an unbuffered
   writer. The root sends both loans together. Home gets READ and WRITE alone.
2. **Verify and connect.** The root sends `2` after Home accepts the
   loans. Init checks that the exact incarnation it started holds Display.
   Init delivers session grants directly, followed by Input READ and
   a fresh GPU stream on the display control Channel. Input cannot be lent and
   an ordinary G move would retain TRANSFER. Client starts stay busy
   until the connection is ready.
3. **Confirm.** Init acknowledges the first shown frame on this attempt's
   control path. A cursor frame cannot count. A sleeping display leaves
   the gateway available. Cell completion before acknowledgement fails
   startup even with a frame in flight. The root sends readiness once.
   Init checks that this incarnation still holds Display when accepting
   readiness. A stale reply cannot confirm a replacement.
4. **Recover.** Only a fault after startup permits replacement. A clean
   exit ends the root. A stop or failed replacement takes the
   [root failure path](#staging-and-boot). The root collects the Cell
   result and both loans, clears the tree and picture headers and
   requests another attempt. That request starts retirement in init.
   A client waiting for a frame can fault on its closed scene Channel
   before that request arrives. If its display has gone away, init keeps
   the client’s launch for replay. Clean exits and explicit stops stay
   closed. Only a new attempt can reconnect a client.

```mermaid
sequenceDiagram
    Home-->>Root: Fault after presentation
    Root->>Root: Collect completion and both loans, clear headers
    Root->>Init: Request same program
    Init->>Init: Retire old GPU stream and stop attached clients by incarnation
    Init->>Home: Start with original data grant
    Init-->>Root: Cell and loan writer
    Root->>Home: Lend Display and scene Memory
    Root->>Init: Loans delivered
    Init->>Init: Verify holder, collect client Cells and wait for grants
    Init->>Home: Send restricted grants and new stream
    Init->>Home: Reconnect clients
    Home-->>Init: First frame shown
    Init-->>Root: Presentation acknowledged
```

On both desktops init reconnects Home to the gateway and any AP
session. It restarts attached clients with the same binary, label and
RAM share. Init connects Home's waiting gateway peer after those starts,
so its first list sees the recovered clients regardless of launch order.
Clipboard and headless providers survive.
[Desktop test](../tests/desktop-start.py) · [Recovery design](system.md#one-desktop-recovery)

### C content leaves

The build generates ignored `src/c/` entries of kind `binary`, including
`src/c/source.binary.g`. A single C build refreshes its own leaf. Basenames
must be valid G namespace components unique across `apps/` and `tests/`.
On case-insensitive volumes the publisher may repair the suffix spelling
only when the bytes match the expected digest. Conflicting contents
refuse publication.

The build also writes the active target's Bedrock and native Source
SHA-256 digests to the ignored `src/sys/platform.g`. It refuses to replace
other contents or a symlink there. The [editable
entry](../src/sys/garden.g) requires `sys.platform.BEDROCK` and pins
Source's bytes with [`binary platform.SOURCE`](lang.md#cells).
Each imported revision keeps its own constants. A checkout rebuild
cannot change that revision or the boot selection.

## 9) The binary cache, boot and the way back

### Replacing an app

[Gateway requests](m6.md#3-the-gateway) reach C init over a private
channel. Init chooses the heap, default store and descendant key by label.
It refuses system labels and labels containing `#`. An app named `system`
cannot open or retire `#system`. See [independent starts](system.md#two-ways-to-start-a-program)
for grant ownership and [M6](m6.md#5-cells-at-run-time) for admission
and exit processing.

1. Resolve the requested hash and prepare the executable, runtime, blobs
   and pin capacity. At a live label have Bedrock check CPU compatibility,
   direct entry and RAM share **before** retiring the writer.
2. Stop that slot and incarnation. Drop temporary heap and store grants
   before waiting for exit. Reopen committed data after the writer closes.
   Even the same hash gets a new incarnation and the requested wiring.
3. Only after successful wiring, pin `app/<label>` to the
   [saved program](store.md#saved-programs). A start by the hash of a binary
   that this label did not save pins those bytes alone. A program that could not be saved whole is
   pinned by the requested hash, and the reply says so.
   If final allocation or wiring fails after retirement, the label stays
   idle and the previous pin stands. Exit and orderly reboot preserve the
   pin. Explicit unpin releases it.

[G3 exercises 100 edits](../tests/label-replacement.py). For retention
across collection, including running cells, pins, staged programs, build
edges and runtimes, see [the binary cache](store.md#the-binary-cache).
Init collects on request or at the write cap. If it cannot authenticate
compiled edges or read a slot, it must refuse before deleting anything.

### Staging and boot

A G root must declare `bedrock p` as its first statement. Give the
required executable’s SHA-256 as a lowercase hex string literal or G
string constant. The declaration belongs to the checked closure.
Staging accepts the local manifest's Bedrock.
Program starts and catalog lookup check declared requirements against
the running Bedrock.

1. **Stage.** `garden stage HASH` asks trusted Source to check the exact
   source closure, independent of the author's current ref. The root must
   run without external namespace bindings. Its checked startup type
   selects one of the first cells pinned by the image manifest.
   [C init](../apps/init.c) prepares a [root-first selection](system.md#prepared-programs)
   in memory. Each checked edge names the index of a G program or a
   content leaf. Repeated edges, including cycles, reuse the first index.
   Init visits each entry once. For G programs it checks the executable,
   runtime digest, trailer and public asset coverage for each
   [blob manifest](source-build.md#executables-with-blob-constants).
   For either first cell, init retains the distinct reachable public
   assets in one [catalog](source-build.md#executables-with-blob-constants)
   at the end of the slot's dependency list. A selection with no blob
   constants needs no catalog.
   A content edge from the compiler must name the manifest's serving Source binary.
   Init rehashes the bytes already in the cache on a live source boot.
   A management boot can install them from its supplied image.
   Init copies the completed choices to the slot in discovery order.
   Version 5 retains the direct indexes and init's approval in the header.
   Commit trial only with durable dependencies.
   On a [running verified desktop](running.md#boot-a-local-g-system),
   bind approval to the store identity, reviewed source hash and observed
   current and trial headers. Init checks these before preparation and serializes
   changes through commit. Refusal leaves the prior selection in place.
   Builds and Source pins may remain in their respective stores.
   [Slot limits and build identity](store.md#the-boot-space)
2. **Select.** `system=HASH` runs a staged slot without counting an
   attempt or promoting it. HASH is a source hash or, when slots hold two
   builds of one source, the exact build's. A miss or an ambiguous source
   hash refuses, also at activation. On a stopped instance
   `garden boot HASH` can recover that miss by staging on the same disk
   in a trusted management boot. Only missing source triggers Add over
   a configured direct link or AP. Halt management before retrying the
   explicit boot. [Two-Garden recipe](running.md#boot-a-shared-g-system)
3. **Choose and restart separately.** On confirmed current the installed
   owner accepts a [choice](running.md#boot-a-local-g-system) bound to the
   store identity, running build, prepared build and both observed headers. It checks
   the same foundation and retained programs as for return, then commits
   trial's header into current. The reply leaves the session running.
   The launch binding still identifies A in good. Only a later boot
   spends an attempt on B. First setup and packaged activation copy the
   selected slot and restart immediately. On restart Bedrock ends cells,
   flushes the store and executes itself
   without test binaries or a preloaded catalog. It verifies the pinned
   Bedrock and executes it from the writable initramfs if different.
   A second mismatch powers off. The new cells reopen committed data.
4. **Confirm or fall back.** Packaged activation checks the gateway's
   pong and running slot before GOOD. A source root signals readiness
   to its first cell. Only an eligible automatic boot confirms current.
   The same source can have different build bindings. An unconfirmed
   current gets two attempts when a valid alternative exists. The
   [boot Space contract](store.md#the-boot-space) governs exact selection,
   attempt write failure, confirmation, GPU ring return and restart on
   first-cell exit. The [installed Pi desktop](running.md#edit-and-restart-the-pi-desktop-locally)
   times out a counted attempt after 20 seconds. Elsewhere a hung root
   needs another boot.
5. **Return after confirmation.** `system=previous` asks the installed
   owner in good to restore its immediate predecessor before starting
   any program. This works between source systems with the same Bedrock
   and C first cell. Current must still duplicate good. The owner looks
   up good's exact binding, checks the retained header, reads every
   executable by digest and checks the embedded runtime, G trailers and
   retained catalog against every manifest before changing current,
   even if the image supplies the same blobs. It replaces current's
   header and restarts once without the request. The ordinary attempts
   and readiness rules apply.
   A missing entry or dependency refuses the return. Other builds that
   have left all three slots need staging again.

```mermaid
flowchart LR
  B["B confirmed, A retained, C prepared"] -->|system=previous| Check[Installed owner in good]
  Check -->|Refusal| B
  Check -->|Commit current| Attempt["A current, B good, C prepared"]
  Attempt -->|Readiness and one commit| A["A confirmed, B retained, C prepared"]
  Attempt -->|Attempts spent| F["Boot B from good, leave C prepared"]
```

Add keeps the installation across AP reconnects. If the link ends after
the last object but before END, Source can verify the closure on retry
offline. The management filesystem retains missing public catalog payloads
before Source commits the installed pin. [Source transfer](#sharing-source-by-hash)

### Updating Garden

**Design for milestone 12.** I change Sketch's palette and Home's font,
write Notes and leave a draft open. A release fixes Sketch's eraser
and changes the same font definition. I can review that one conflict,
keep my font and take the fix. I try the new desktop on my laptop.
The studio machine keeps running yesterday's desktop. Both can see
the merged source after sync.

```mermaid
flowchart LR
    A["Shared first commit"] --> B["Release 2 · upstream"]
    A --> C["My changes · main"]
    B --> D["Review and merge"]
    C --> D
    D --> E["Merged source · main"]
    E -->|"Resolve my root function"| F["Prepare and try on the laptop"]
    F -->|choose next boot| G["Restart when ready"]
```

**Obtain a revision.** On first use, start the personal ref and the
release ref at the *same commit*. Here we call them `main` and
`upstream`. Each release descends from the preceding release. A copy
of the same files in an unrelated history loses the common ancestor
that [merge](#5-history-sync-and-merge) needs. A published release
should supply the same commit and ancestry to every recipient.
[Add by function hash](#sharing-source-by-hash) supplies a runnable
closure and makes no such promise about editable history.

**Incorporate changes.** Review the changes against the shared base.
On request, merge the exact commit I reviewed, even if `upstream`
has moved since. For example, `garden src merge main "$commit" update`
can create an ordinary session named `update` for conflicts. Pick a
free name each time. Committing a resolution leaves the session open.

Edits to different definitions in one namespace can combine. A conflict
leaves `main` in place while I resolve it in the session. A refused
merge also leaves the head alone. Leave open drafts on their bases and
`stable` at the revision I chose. A later commit of a draft uses the
usual merge rules.

**Run a revision.** A merge changes what a future build sees. It
neither replaces a live program nor selects a boot root. I can
[replace Sketch at its label](#replacing-an-app) to reopen the same
data, or [choose my desktop](source_plan.md#choosing-a-system-build) from the merged commit
on one machine. Keep the existing grant checks. In Home, distinguish
the source used for the running build, my editable revision and an
available release. If the running revision is unknown, say so.

**Go back.** Restore definitions with another commit. To change what
runs, select an earlier compatible build, restaging it if necessary.
Neither action restores an older disk. Even an explicit trial boot can
write personal data. A [one-way schema change](store.md#a-persistent-roots-schema)
can prevent the old program from reopening it. Check compatibility
before trying such a change on live data or use an isolated copy.
Restoring data is a separate, explicit choice.

### When the language changes

Source is a person's work. Replacing the compiler must leave a way to
read and repair it.

Suppose I added Notes to a Garden that declared `std.mailbox.open`.
A release removes that builtin and updates its callers. If Notes never
used it, my update can merge cleanly. If Notes did use it, I can change
the call to `std.mailbox.split arr byte` in the ordinary merge session.

Source asks three questions at different times. They require no stored
state flags.

| Question | What establishes it |
|---|---|
| Are the objects intact? | Verify their encoding, hashes and references. Retain the originals even if the current compiler cannot interpret them. |
| Can I edit this revision? | Parse the stored definitions, reconstruct their names and verify their canonical forms and bindings. An unresolved reference can remain in history. |
| Can this compiler build the program? | Check the program and the definitions it reaches, including required builtin implementations. Executable admission and grants still apply separately. |

A [namespaced declaration](lang.md#the-abi-generated) remains readable
after its builtin is retired. The [name table](../lang/names.c) still
binds callers to it, so the [merge](../lang/merge.c) can read all three
trees. Checking the old tree or a program that reaches the declaration
reports `E032`. An independent program can still build. If a merge
removes the declaration and leaves a personal call, the check reports
`E007` at that call.

The merge advances the ref even when that call remains. Repair the
caller in a new edit based on the merged revision.

If the reader cannot verify the old syntax, keep the original objects
and use a [compatible reader](lang_plan.md#stored-syntax) for recovery.

### Structural commits

**Milestone 12.** Source records what people write. The compiler
determines what they can run. I can save an unfinished game, merge a
Garden update and keep drawing in Sketch. I can open the same game
on another machine after sync and fix it there.

```mermaid
flowchart LR
    A["My edits or a reviewed update"] --> B["Verify source and bindings"]
    B -->|"Source conflict"| C["Resolve in a session"]
    C --> B
    B -->|"Representable, no conflicts"| D["Advance main"]
    D -->|"Check Game"| E["Diagnostic in Game"]
    D -->|"Build Sketch"| F["Check Sketch and its dependencies"]
    F --> G["Run at my drawing's label"]
```

- **Record.** Use the same structural rules for edits, commits,
  fast-forwards and merged trees. Verify objects, syntax, namespace
  uniqueness, canonical text, recorded bindings and representation
  limits, including mirror round trips. Refuse inconsistent data before
  moving a ref. An unresolved name may lack a recorded edge. Preserve
  its spelling, including an absolute target such as `@lib.count` after deletion.
  Never substitute a nearer definition. Type, ownership and executable
  errors can remain in history.
- **Merge.** Keep the [ordinary conflict rules](#5-history-sync-and-merge)
  for competing edits, delete versus edit and accidental rebinding.
  Removing a function while another person adds a caller can merge.
  Checking the caller reports the missing target. Only source conflicts
  need a resolution session. Preserve deterministic parent order and
  leave idle drafts on their original bases.
- **Use.** A stored source hash identifies editable work even when a
  [code hash](#3-identity-text-code-and-source-hashes) cannot be computed.
  A code hash alone does not establish that a program builds. Check the
  selected closure for the requested operation. Keep publication,
  installation, launch and boot checks. A failed build leaves my
  running version alone. Offer an earlier pin explicitly and never
  present it as the newly selected source.

Keep whole-tree checking available on request and in the repository
build. Show diagnostics for the revision and programs actually checked.
Changing a ref makes no promise about unexamined programs. An older
compiler may refuse to advance to a revision it can read. Keep its
local head and the received history available for recovery.

## 10) Building

| Request | Resolution |
|---|---|
| `garden src build <program> [<where>]` | Export verified bytes to a local path named by digest. Defaults to `main`. |
| Start code hash P | Use the authenticated binding for P and toolchain T or ask Source to build. |
| Start byte digest B | Use locally verified executable bytes. No compiler required. |
| [Checked START](source-build.md#selecting-a-runtime) | Link and start in one gateway turn so collection cannot intervene. |
| [`spawn prog`](source-build.md#where-a8g-and-g2-meet) | Bedrock resolves P within the caller’s selection. An unselected caller can ask init for a prepared entry on a boot catalog miss. |

Source uses the [shared front end](../lang/) for admission. It gives
the [native G compiler](../src/sys/compiler/guest.g) an immutable closure
and link inputs. Only verified Source gets the [private build Channel](source-build.md#verified-installations).
The [build protocol](source-build.md#from-clicker-to-an-executable)
defines T, authentication and failure handling. A missing build with no
compiler or a failed build returns the requested hash and reason.
An unauthenticated binding is a miss. A corrupt fill fails this start.
Keep the pin so a later attempt can rebuild. [Bare starts](running.md#bare-starts) bind the checked requirements of each host root.

## 11) Finding programs

A program is a function and what it reaches. A namespace's default
entry is `main`. Choose any other entry by its full name. A function
heading alone says nothing about whether the program checks or what
arguments the caller can supply.

```mermaid
flowchart LR
  B["find main main"] -->|headings| F["tests.clicker.main"]
  L["list main tests.clicker"] --> F
  F -->|inspect| S["show main tests.clicker.main"]
  F -->|select| H["hash main tests.clicker.main"]
  H -->|code hash| A["start HASH clicker client"]
  H -->|diagnostic| S
```

- Browse with `garden src list`, `show` and `find`, or the same
  operations of [`garden_src`](m6.md#7-garden-on-the-mac). Use
  `find main tests.clicker.main --refs` for incoming references.
  Earlier revisions' declarations are ordinary G definitions.
- `garden src hash main tests.clicker.main` checks the chosen function
  at one snapshot. It returns the source hash, code hash and name.
  A type error gives diagnostics without a checked hash. Repeat the
  query to select a newer revision. Use the source hash for
  [sharing](sharing.md#follow-one-hash) and the code hash for
  [replacement at a label](#replacing-an-app).
- `garden run tests.clicker.main main client` checks, builds and starts
  in one request. Use a commit instead of a moving ref to run that
  revision. `garden start` also accepts a full name at the current
  `main` or a cached binary's hash. Request client wiring explicitly.
- [Home](home.md#opening-work-and-programs) decides what to present.
  Several files or aliases can lead to the same function. Choosing a
  label decides which cell's state to reopen.
- In G, [`prog f`](lang.md#cells) pins the version when compiling its
  caller. A program received as data still needs runtime checks. Bedrock
  checks the entry argument, actual attachments and required namespace
  bindings before transfer. A missing binding names the program and
  namespace. Recognizing an [unfamiliar protocol](source_plan.md#launching-an-unfamiliar-program)
  is separate from admitting a structurally compatible value.

## 12) Acceptance and open questions

Keep these Mac acceptance checks when changing the system. The numbers
are cited by the build and tests. [Remaining work](source_plan.md)

1. [Round-trip](../lang/roundtrip.sh) `src/` in the host tests. Import,
   export byte for byte and reimport for the same root.
   [L3c](measurements/l3c-source-graph.md)
2. Rename a type across the tree. Text hashes change and code hashes
   stay fixed. Two functions differing only in local names share a code hash.
   Changing a function's behavior changes exactly the programs that reach it.
3. [Merge tests](../lang/test/graph_test.c) cover disjoint definitions,
   same-name conflicts and clean merges with missing targets.
   Check those targets at the saved revision. Two concurrent
   three-definition appends stay grouped in the same order on both peers.
   Moving a definition preserves the other side's edit at the new location.
   [L4](measurements/l4-merge.md)
4. Concurrent `main` commits on two linked Gardens converge on the
   same merge commit. [G1](measurements/g1-source-cell.md)
5. Preserve role recipes through init, including cell output, exit
   status and `frames=` hashes. Only Bedrock lines identifying the
   starter may change. List each one.
   [S1](measurements/s1-init-roles.md)
6. With a distinct good build, fault the unconfirmed first cell twice.
   Report fallback and boot good automatically. [Recovery test](../tests/bootstrap.py)
7. Edit, commit, build and run an app through `garden src` without
   rebooting the VM. Try and activate a rebuilt compositor, then restage
   and activate the previous root by hash. [G3](measurements/g3-label-replacement.md)
8. After 100 edits and collection on the test fixture, retain exactly
   the binaries reachable from pins. [VM test](../tests/label-replacement.py)
9. Boot a root requiring a different Bedrock under its pinned binary.
10. Follow [measurement policy](../AGENTS.md#25-measurement-is-part-of-the-work).
    Compare hello before and after init (S1), [cache hits against spawn
    from bytes](measurements/s2-image-cache.md) and [commits with and
    without the index](measurements/l5-app-index.md). Measure import
    (L3c), [guest builds](measurements/g2-build-workspace.md),
    [collection](measurements/g2-init-cache.md) and [restart](measurements/s3-boot-space.md).
11. Browse definitions via CLI and MCP. Check the chosen function and
    start by name or code hash. In the [guest test](../tests/label-replacement.py),
    change reachable and unrelated code, open one explicit entry under
    different labels and inspect a broken default. Move the ref and
    check that the prior commit still selects the earlier code.

Open:

- What would give a child namespace a place in its parent's order: a
  line for it in the parent's file, which every namespace with children
  would then need, with a file to hold it. Nothing reads such an order
  yet.
- Whether `replace-all` (section 6) is enough for a free comment, which
  has no name: it changes a heading by giving the namespace's whole
  text again. Nothing puts a definition directly after a heading but
  that, or a `put` after the definition before it.
- Which limit a growing tree meets first. The [compiler workspace
  measurements](measurements/lang-tree-capacity.md) include a tree of
  9,245,865 bytes in full forms and 2,296,554 tokens. Many small files
  can run out of namespaces first, and the whole-tree check has its
  own bounds on types, instances and calls.
- What a namespace's check demands of what no program reaches. A
  definition no program reaches is checked, and passes the stacks pass
  and the coroutine pass, as the ones reached do ([Reading and checking](lang.md#reading-and-checking)).
  Two things are not asked of it. What only a
  [program's last checks](../lang/program.c) refuse, a message type that
  cannot cross cells or a spawn with no word for its cell, is said when a
  program reaches it. And a function with type variables
  or block parameters that nothing uses is checked where it is used,
  so not at all, and is held to its syntax and its qualified names; its
  plain names resolving is the least to ask, and the resolver cannot
  yet tell a plain name that names nothing from a builtin.
- Whether a failed check should print the function's code hash in place
  of its name, with `garden console` resolving it through the graph, so
  that renaming a function rebuilds nothing either.
- Should the emitter deduplicate definitions by code hash so equal
  hashes always give equal bytes? The [cache](#10-building) can reuse
  either verified build.
- Who may advance a ref. A [saved program record](spaces.md#what-a-fileref-names)
  can select a hash. Editing the record cannot advance a Source ref.
  Today the instances whose refs meet are whichever two are linked. Bootstrap
  supplies init’s cache store. Init selects the source cell’s store by
  label. Write access follows the Space grants. The replicator can open
  eligible spaces by id (docs/store_plan.md 13).
- Who serves a first fetch when all publishers are offline, and who may
  advance published symbols. [Source availability](sharing.md#follow-one-hash)
- How a personal index relates to Source. A ref is one tree of namespaces,
  and discovery lists that tree's declarations (section 11). A cell added by its
  hash brings definitions under full names the person's tree may
  already give to others, a `scene` of another version, and a merge
  over names (section 5) would make conflicts of them.
- Which cells can keep running when a root changes. A [display owner](system.md#one-desktop-recovery)
  can be replaced with returned loans and fresh view connections while
  application sessions continue running.
- A `CELL_FORK` child gets no owner Channel from init. An unnamed
  child shares its program's store. A named child has its own table.
  The raw replicator [discovers committed tables](kvr.md#discover-committed-stores)
  and retries a blocked direct pull when the
  [last conflicting grant clears](kvr.md#release-a-conflicting-grant).
- Whether a run with a window restarts cleanly after Bedrock executes
  itself. The console ports and the Display, which is in memory, reopen
  in the [S3 trials](measurements/s3-boot-space.md). Those trials did
  not exercise `display=1`.

## 13) Decisions

1. **Types are nominal to the checker and structural to the code
   generator.** Distinct in the source graph, one in what is emitted.
2. **A namespace is a file**, and the namespaces under it are the
   files of a directory with its name, so that code that is no app has
   a place and a namespace is read, written and reviewed as one text.
   The root's file is `prelude.g`. A namespace has a comment of its
   own, at the top of its file. A definition has one comment, its text
   Markdown by convention, over several comments a node: the sections
   are in the text, and the graph and a merge keep one field. A
   namespace has free comments as well, entries between its
   definitions that are headings by convention, over a group as a node
   of the language: a group with no name has no identity a merge over
   names can use, and the groups would need an order themselves.
3. **A namespace's entries are in the order their authors gave them**,
   over the order of their names: functions that work together belong
   together, and a file sorted by name parts them. The formatter
   imposes no order, since any it imposed, constants first, would part
   a table from its reader. The order is kept as the list itself, over
   a fractional index or a previous-sibling field on every entry: two
   heads meet through a three-way merge with a base (section 5), never
   as two writers of one key, so nothing has to converge without one;
   a position on each entry would be state that no file shows, so that
   two Gardens with one source hash apart and every import has to find
   what moved anyway; and two runs put in one place would interleave.
   Child namespaces stay in the order of their names until something
   reads an order of theirs.
4. **A name resolves in its own namespace, then the enclosing ones.**
5. **The trusted first cell receives the initial capabilities.** It
   grants the selected root only what the installed system allows.
   The root composes its children with explicit grants.
   [Who chooses what runs](system.md#who-chooses-what-runs)
6. **A running Garden runs Garden code;** compiled code is a cache that
   a start fills on a miss, and that can be collected.
7. **A binary is stored in a Space its entry names**, whatever its
   size, so that there is one way to store one and one way to read it.
8. **Replicate graph history and refs.** Keep sessions and
   the binary cache local. [Graph roots](#4-the-graph)
9. **Source is the only compiler caller.** Init starts a fresh
   compiler cell for each build, with read-only input and a reply channel.
10. **Pin Bedrock with the root.** Only the boot Space writer can
    select a replacement. [Boot contract](store.md#the-boot-space)

Decisions 11–53 can be revisited.

11. **History is commit objects, not key-value forks or snapshots.** A
    store has 16 roots, a revision is the store's durability and not a
    name, and the tree's root hash covers clocks, so it names a replica's
    state and not a version.
12. **A namespace is one object per directory**, as a git tree is: any
    commit is readable by hash and commits share what they did not
    change.
13. **A session is not a fork.** Objects are immutable, so uncommitted
    work costs only what it writes, and forks stay for data.
14. **Refs are per replica, and an automatic merge commit is a function
    of its parents**, so that last-writer-wins never drops a commit and
    two Gardens converge without a coordinator.
15. **C init owns the binary cache.** [Offline G boot](system.md#use-the-existing-storage) only reads it.
16. **The source cell is the compiler.** A put must parse and resolve names, so
    the graph's holder needs the front end; one cell then holds the
    build Channel.
17. **Separate the installed first cell from the selected root.**
    [Boot interfaces](#8-init-and-the-root-function)
18. **A function's own name is in its code hash** while the emitted code
    prints it.
19. **Pin C dependencies by content** so rollback restores the
    original bytes. [Generated leaves](#c-content-leaves)
20. **Replace the smallest affected part.** A [view, program or
    system](system.md#developing-garden-in-garden) has its own lifetime.
    Choosing the next system can precede the restart.
21. **Try a whole boot in a disposable instance.** To test a
    [desktop in a window](scene.md#a-desktop-in-a-window), ordinary
    cells can use explicitly supplied test resources in one instance.
22. **Keep raw code disabled.** Any future support for inline assembly
    requires an explicit [allow-list](source-build.md#a-build).
23. **The source tree's root is `src/`**, and `.base` is not in git, so
    that two branches never conflict over it.
24. **Commit each binary with its entry.** The [build reply](source-build.md#a-build)
    and [cache](store.md#the-binary-cache) have separate size limits.
25. **Route events by capability.** Keep the replicator exception until
    [writer exclusion](source_plan.md#g4-the-root-function-in-the-language)
    can be enforced another way.
26. **Keep the prepared trial separate** from [automatic fallback](#staging-and-boot)
    and [intentional return](source_plan.md#choosing-a-system-build).
27. **The words are `first=` and `system=`.** The Linux kernel consumes
    `init=` and `root=` and never shows them to its init.
28. **Presentation belongs to the caller.** Naming or arranging
    programs in Home leaves their hashes alone.
29. **The checker uses the program's declared parameter type.**
    The transfer hash covers its structure. Bedrock checks rights
    on the actual handles. Desktop clients accept `std.start.Grants`.
30. **Browse declarations and check on selection.** Reuse the ordinary
    resolved tree by root. No ref carries a derived list or checked hashes.
31. **C programs have binary leaves.** Start them by hash or full name.
32. **The full form marks a reference to a definition with `@`**, over
    a leading dot, which would make `f .a.b` a field or an argument by
    its spaces alone, where whitespace carries no meaning. The `@` is
    the language's, over a mark that only stored text may hold: the
    parser then has one grammar and no mode, a stored definition and a
    text just put are read in one pass, and a reference that has no
    short form, a root definition under a local of its name, has
    something to be written as, which the short form had not.
33. **A global's full name is in its code hash**, since nothing else
    tells two globals of one shape apart, at the cost that moving one
    rebuilds what reaches it.
34. **A template has no code hash;** its instances have. A hash of the
    template's text with names erased would be used by nothing.
35. **A unit's members are ordered by refinement**, and members that
    nothing tells apart are one class with one code hash, over an order
    by one placeholder hash, which is no function of structure.
36. **A write is an import of the tree in memory**, over operations
    that each edit the stored objects in their own way. One path
    writes definitions, the one `make test-host` tests, and what
    a put means is what the same edit of a file means. It costs a read
    of the whole tree for every write, and for every other operation
    that reads a tree but a `show`, `find`, `list` or `hash` of a root
    still kept, and the limit of one unit on a tree.
37. **A bare name has no stored meaning.** A stored text that meant
    the builtin `push` means the function `push` once one is defined
    where it sees it, and the write that defines it stores that text
    again, as the same edit of a file changes what the file means: a
    definition hides a builtin of its name (lang/names.c). The other
    way, a mark for "the builtin", would be a second thing a file can
    say that no one writes. A reference to a definition keeps its
    meaning whatever is added: that is the `@`.
38. **Rebuild the Mac test graph by import.** Export changes to
    `src/` to reach git. [Canonical copies](#7-the-mirror)
39. **A commit holds its generation**, and a merge's walk to the base
    goes by it, over a walk of the two heads' whole histories. Both are
    exact; the whole histories would make the bound of 65,536 commits a
    wall that every merge into a ref with a longer history meets for
    good, where by generation it bounds the heads' divergence. The
    number is a function of the parents, so an automatic merge commit
    stays one.
40. **The order is merged by a skeleton and its gaps**: what no side
    moved, by a longest increasing run, in the base's order, and every
    other entry in the gap after the nearest skeleton entry before it on
    the side that placed it, over an entry following the one before it
    wherever that went. Following can make a cycle; the gap keeps a run
    together and costs an entry put after one the other side moved away
    its place beside it.
41. **A bare name the merge rebinds is a conflict**, over the rewrite a
    write makes silently (decision 37). A write's author sees the text
    they put; a merge's reader did not write either side, and a call
    that now calls another function is a change no one made.
42. **A conflicted name holds the side the session's work is on**: the
    ref's head for a merge into it, the session's own new commit for a
    commit that found its ref moved, so that the work in hand is the
    tree being resolved and the other side's text is the one listed.
43. **The signature determines a program's argument.** A launcher can
    check the interface before moving any handles. The parameter may be
    an ordinary Channel endpoint, including a writer, or a record.
44. **`std.scene.Msg` is `arr byte` under a name, a named type with Go's
    rule**, a value fitting across the name at the top only, over a
    record of one field, which would not cross cells today and would
    have every client wrap and unwrap its bytes and change its
    program's hash.
45. **Record constants fold in the checker.** Emission awaits a program
    that reads one.
46. **Select by function.** Use the namespace's `main` by convention.
    Other functions can be selected explicitly.
47. **A hash that arrived as data is decoded, `decode prog T b`, with no
    conversion word**, over `prog T h` from an `arr 32 byte`: a `prog T`
    is 32 flat bytes like any value, and the word would be a second way
    to say what `decode` says, told from `prog f` by its arguments
    alone.
48. **Keep the `source` label** across test and installed boots so
    both reopen the same graph and the replicator can pair stores.
    [Data identity](#replacing-an-app)
49. **What an operation says goes through lang's sinks onto the
    Channel**, over the streams of a C library in the cell, which would
    carry stdio's model into a cell. A cell has one log (Rasmus):
    `print` writes to it, temporary C-library code in Garden writes its
    standard output and error there, and a cell with more outputs than
    that uses Channels.
50. **One request struct for every operation, the same bytes on the
    agent port and on the Channel**, which the gateway forwards having
    checked its size and its kind and the source cell checks field by
    field, over a
    record per operation that the gateway translates into another, twice
    the code for the same checks, and over the operation's words, which
    the cell would parse where it can check. A text travels in the
    transfer object the gateway has for init's push, over several
    messages of a doorbell each.
51. **A merge the meet cannot make clean is the session
    `merge-<ref>`**, over the two heads left apart with a line on a
    console that nobody looks for, and over a session for each incoming
    head, which 16 notices of one diverged ref would fill. A ref's name
    is at most 58 bytes, so that `merge-` and it name a session.
52. **lang reads a decimal literal and writes a float constant's C by
    its own code, on the Mac too** (`lang/num.c`), over the cell's C
    library alone doing it: what `0.5` means is then one rule wherever
    the compiler runs, and a definition's code hash with it.
53. **`garden_src` is one tool, the operation an argument**, over a tool
    for each operation, which would put twenty schemas in every agent's
    context for one verb's worth of difference.

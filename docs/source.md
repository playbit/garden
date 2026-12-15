# The source graph, and a Garden that runs its own source

The source cell stores and merges G definitions and maintains the app
index. Linked instances exchange graph changes. On native Garden,
Source sends its checked G output to Clang and LLD inside the guest.
Explicit builds and starts share init’s authenticated binary cache.
Boot slots and fallback are in use. A start replaces the cell at its label.
A local G root boots by its source hash and chooses its children and their grants.
On a local miss, Garden can fetch the published revision. The packaged desktop
still uses its role line. [Composing a Garden in G](system.md) ·
[Build protocol](source-build.md) · [Implementation plan](source_plan.md)

## Goal

A person starts a Garden, changes its source, has it rebuilt and tries
the change, in that Garden, with a way back when the change breaks it.

Three statements carry the design:

- **What a Garden runs is Garden code, named by a hash.** A compiled
  binary is a cache entry, made when a hash is first started and thrown
  away when nothing names it.
- **An instance boots from one hash**, the hash of a function in the app
  language. That **root function** is the configuration: which cells
  start, from which programs, with which capabilities. There is no
  configuration file and no list of options.
- **The source is a graph in a store of the Garden**, with its history,
  synced between Gardens like every other persistent thing, and mirrored
  as a directory of text on the Mac so that a broken Garden never takes
  the source with it.

From inside a Garden everything can be changed except Bedrock, and under it
the Linux kernel and `vzrun`. A root names the Bedrock binary it needs, and Bedrock
executes that binary if its digest differs.

This is the first part of what the vision asks of the source
([docs/project.md](project.md), "The vision"): there the graph is one
for all users, its leaves immutable blobs that their content hash
reveals, an account has an index of it, whichever machine it is used
from, and a program is passed on by its hash, "Add by hash...". What is
specified here is the graph one instance holds, its meeting with a
second instance's, and the loop from a changed definition to a running
cell on the instance where it was changed. "A Garden" in this document
is an instance. The design keeps what the rest needs, objects that are
immutable and named by their content, a program named by a hash that
covers all it reaches, and refs as the only entries that change, each
written by one instance, and decides none of it: project.md section 7
lists what is open.

## Scope

- **In the language:** namespaces, one file per namespace, the
  resolution rule, text and code hashes, and source hashes that pin dependencies
  (sections 2 and 3).
- **The graph:** definitions, namespaces and commits as content-addressed
  objects in a tree store, refs, sessions, merge, the operations
  (sections 4 to 6).
- **The mirror:** export to and import from a directory, tested to
  round-trip on every build (section 7).
- **Init:** a cell that holds every root capability and runs the root
  function; the binary cache; boot, restart and the way back (sections 8
  and 9).
- **Building:** the G front end in Source and a private Linux worker for Clang and LLD (section 10).
- **Apps:** a program typed by what it speaks on its boot endpoint, an
  app as a constant that names one, and the index a person's or an
  agent's list of apps is read from (section 11).
- [Home](home.md) covers the editor and launcher. The [sharing plan](sharing_plan.md)
  covers accounts, discovery and Add by hash. The [language](lang_plan.md)
  and [Bedrock](bedrock_plan.md) plans cover porting the runtime and Bedrock to G.
- Other work outside this design includes native code generation, binary
  sync, debug information, source
  object collection, per-cell replacement on root change, line-level
  merge within a definition and the Pi.

## 1) The model

```mermaid
flowchart TB
  subgraph mac["the Mac"]
    T["src/: one file per namespace, in git"] <-- "garden src import, export" --> G["garden"]
    VZ["vzrun"]
  end
  subgraph garden["Garden"]
    CC["guest Clang and LLD"]
    BEDROCK["Bedrock: reads the boot space,<br/>starts init, gives it every root capability"]
    I["init: the root function<br/>the binary cache, start by hash"]
    S["source cell: the graph,<br/>the compiler's front end, C emission"]
    C["compositor"]
    W["gateway"]
    R["replicator"]
    A["programs"]
    BEDROCK --> I
    I --> S
    I --> C
    I --> W
    I --> R
    I --> A
    S -- "a binary for a hash" --> I
    W -- "the source operations" --> S
    R -- "the graph's store, like every tree store" --> S
  end
  G -- "agent port" --> W
  S -- "private build endpoint" --> CC
```

- **Bedrock** keeps mechanism and loses policy. It reads one small space,
  starts one cell from the binary in it, and gives that cell every root
  capability. It decides nothing about roles.
- **Init** is the first cell Bedrock starts. Its program is the root
  function. It owns the
  binary cache, starts every other cell by hash, and tells Bedrock which
  root to boot next time.
- **The source cell** holds the graph and is the compiler: it parses
  and checks what is put, computes the hashes, and turns a program's
  hash into C. It alone holds the build port.
- **Everything else** is a program started by hash, the compositor, the
  gateway and the replicator among them. Until they are written in the
  language they are binaries named by their content hash (section 8).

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
  and everything that function reaches: `lang build src
  tests.hello.main`. The compiler stays whole-program (docs/lang.md 1);
  the whole is what the root reaches in the tree.
- The emitter rejects [raw code](lang.md#raw-code) in every package.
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
- **Renaming a type rebuilds nothing.** Every definition that mentions
  it gets a new text hash, since its text changed, and keeps its code
  hash.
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
  (section 8). It does not say what the program speaks on its boot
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

### Sharing source by hash

The shareable identity of a function is its **source hash**. It names an
immutable definition containing its logical name, canonical source and direct
references, each a pair of a logical name and the source hash of the definition
it reaches. An instance that has just the hash of `app.pong.main` can retrieve
those objects recursively. Names display and edit the program. Hashes select
the exact source, including when a different version of the same name exists
in the receiving Garden. A namespace hash also brings its other members.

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
A symbol would advance only after its reachable objects are available.
A person could pin the resolved hash or follow the name for updates.
[Two-instance recipe](running.md#share-a-program-between-two-gardens) ·
[Published symbols](source_plan.md#sharing-and-boot-from-a-source-root)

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
- **The invariant:** a ref points at a commit whose namespace checks
  (section 6). Main always builds.
- **Sessions** are uncommitted work: a base commit and a working root
  namespace, in root 1 of the same store, a plain map. The replicator
  syncs root 0 alone (docs/kvr.md), so a session stays in its Garden. A
  put writes its objects into root 0 and then the session's entry; the
  cell's commit of the space makes both durable together, and a put cut
  short between the two leaves objects nothing names, which is harmless.
  A session costs the objects it writes and nothing else. It has a
  name its opener gives it, an agent's or a task's, and lasts until it
  is aborted: a commit leaves it open on the new commit, and nothing
  expires it. A session that is never committed is a root beside the
  ref's, which is where private art, a person's settings and an
  experiment live: an export takes a session as it takes a commit
  (section 7), so a build can be made from one.
- **The app index** is in root 1 too: derived from the graph, a header
  and one entry per app for each of this Garden's refs, written with
  every advance of the ref, and never synced (section 11).
- **Nothing is reclaimed.** A deletion in a tree is a tombstone that
  wins over the other Garden's copy, so sweeping an object here could
  take it from a Garden that still names it. The objects of abandoned
  sessions stay. A definition is hundreds of bytes; this is revisited
  when the store measures otherwise.
- **Limits.** A tree is read whole into the compiler (below), so the
  compiler's limits for a source tree are the graph's:

  | limit | value | why |
  |---|---|---|
  | a name | 64 bytes | `NAME_MAX_BYTES`; one length byte in a namespace object |
  | namespace depth | 8 | `NS_DEPTH_MAX`: a full name's buffer is fixed |
  | entries a namespace | 4,096 | `NS_ENTRIES_MAX`; at 98 bytes a definition's entry the object stays under half a tree value |
  | namespaces a tree | 1,024 | `NS_MAX`: a lookup scans them |
  | a tree's text, as full forms | 9 MiB | `SRC_MAX` excludes identifier quotes. Full forms qualify references, so the files can reach this limit well before their lengths add up to 9 MiB |
  | a tree's tokens | 2,359,296 | `LEX_TOKENS_MAX` counts implicit semicolons and file ends too. The syntax tree has the same limit in nodes |
  | an object | 1,048,534 bytes | `KVT_VALUE_MAX` less the kind byte: an object is one value of the tree |
  | sessions | 16 | a table read whole at every open |
  | a session's name | 1 to 64 bytes of `a` to `z`, `0` to `9` and `-` | a key, and a word on a command line |
  | a ref's name | 1 to 58 bytes of the same | `GRAPH_REF_MAX`: `merge-` and it name a session (section 5) |
  | an author | 255 bytes | one length byte |
  | a message | 65,536 bytes | |
  | a history walk | 65,536 commits | the bound of `log`, and of the commits a merge walks from the two heads to their base |
  | conflicts a merge | 65,536 | a session's are read whole by `conflicts` |
  | apps a tree | 4,096 | `APPS_MAX`: the fold holds every entry until the index is written; the tree's check refuses a tree past it, at the 4,097th constant (`E004`) |
  | their entries | 4 MiB | `APPS_BYTES_MAX`, the same buffer: 4,096 entries of section 11's `App` fit it whatever their full names, so a larger `App` meets it first; the check refuses past it, at the entry that passes it |
  | an app's entry | 1 MiB | `KV_VALUE_MAX`: an entry is one value of root 1; the check refuses a constant whose entry passes it |

### The bytes

The keys, the objects, the session and conflict entries, the app
index's header and entries and the order a store is made in are
docs/store.md's, "The source graph": the format's contract.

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
  keep in step. That was 2 ms for `src/` when the graph was made
  (docs/measurements/l3c-source-graph.md). `src/` is now some 4,300
  definitions, and reading it for a listing takes 114 ms in the source
  cell on the Mac and about 2 s in a browser tab
  (docs/measurements/source-kept-tree.md). So `show`, `find`, `list`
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
  Every other operation
  that reads or edits a tree begins with `graph_begin`, `diff` and
  `check` among them, and so do most others, `sessions` and `log`
  among them: one of those between two lists costs the second a read.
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
  definition of one name, a limit passed. Then nothing is changed. A
  reference to nothing, a type that does not fit and every other error
  are a session's to have (section 6) and a commit's to refuse.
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
  the ref has no commit, the ref moves to it once its tree checks: a
  fast-forward, which is how a ref is branched from another.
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
- **Then the result is read and checked.** Text hashes say who edited
  what; only the checker says whether the two sets of edits still fit
  together. A merged tree that does not parse or whose names are not a
  table, a definition and a namespace of one name or a limit passed, is
  refused and changes nothing, since no session can hold it. A
  definition whose full form in the merged tree is not the text the
  merge took reads a bare name otherwise than its side did (decision
  37), a function `push` from one side beside a caller of the builtin
  from the other: a **rebound** conflict, which the session holds as the
  merged tree reads it.
- **A clean merge that checks makes an automatic commit:** the merged
  root, the two parents, a zero clock, no author and no message. It is a
  function of its parents alone, so two Gardens that merge the same two
  heads make the same commit and need no third. When the base and both
  heads use text-only definitions, the automatic merge writes text-only
  definitions too. A Garden upgraded to bound definitions therefore
  agrees with an older Garden on the exact commit for that history.
- **Anything else becomes a session** holding the merged namespace, with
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
  no ref of ours, ours moves to it after a check, which is how a new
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

The source cell serves these over a Channel from the gateway, which
forwards them from the agent port; `garden src <operation>` speaks them
from a shell and `garden mcp` offers them as one tool, `garden_src`. The
[Home namespace editor](home.md#editing-a-namespace) uses the same operations. A request is one `struct
source_request` of 1,376 bytes (`cell/source.h`), the same bytes in the
agent port's `AGENT_SOURCE` record and on the Channel: the gateway
checks its size, its text's length and that its kind is an
operation's and forwards it, and the source cell checks every field. A text, a put's or a replace-all's, a commit's
message, an import's files or a piece of a blob put, travels in the gateway's transfer object,
which carries a push's binary to init too: at most `SOURCE_TEXT_MAX`,
1,047,200 bytes per request. A larger mirror sends consecutive pieces,
each with the offset, total length and SHA-256 of the complete byte stream.
The source cell holds one partial transfer in a private Memory object. Each
nonfinal piece returns `SOURCE_CONTINUE` and leaves the graph
untouched. The final piece must match the digest before the ordinary
import runs.
A new transfer can replace an abandoned one. A writer whose offset or
digest no longer matches must restart its transfer. The 16 MiB framed limit
covers the compiler’s full source and all namespace paths. A blob put is
always pieces, each with its offset, the blob's length and a number its
sender picked for the put, and the source
cell holds none of them: it hands each to the file system and answers
`SOURCE_CONTINUE`, and the piece that reaches the length seals the blob
([Storing and reading](file_system.md#blob-constants-in-g)).
The answer is agent records, `AGENT_SOURCE_OUT` and
`_ERR`, what the operation says and what is wrong, through lang's sinks
(`lang/out.h`), and `_FILE` and `_BASE`, an export's, written into the
cell's reply object and handed to the gateway a `PART` at a time, each
taken before the object is written again, and a `DONE` with the status;
the gateway checks every record's header before it copies the record
to the port.

| operation | what it does |
|---|---|
| `open ref session` | a session of that name on the ref's head, or on nothing when the ref has no commit; refused when the name is a session's or a ref's, or 16 are open |
| `sessions` | the sessions: each one's name, ref and base, followed by the other parent of a pending merge |
| `show name [columns]` | the definition in short form, in a session or at a commit, and the comment and head of each definition it refers to; with a width, 20 to 400 columns, the request's `columns`, laid out to fit it, which is not the stored form but reads back as it ([Reading and checking](lang.md#reading-and-checking)) |
| `list namespace` | its entries in their order: names, kinds, stored source hashes, and each free comment's text where it stands |
| `find` | definitions by name, and those that refer to a name |
| `put namespace text [after name]` | one or more definitions into the session, and the free comments of the text, the one at its top among them, as headings, in the text's order: a definition that exists is changed where it stands, and what is new goes after the entry named, or at the end, together. A put deletes nothing, and is how one definition is changed; a text that does not parse changes nothing. It answers the session's new root, 64 digits on a line |
| `replace-all namespace text` | the namespace's comment, entries and order become exactly the text's, a file's: every definition the text does not define is deleted. It answers the session's new root, then a line `deleted: a, b` naming the definitions it deleted, in their old order, and no such line when it deleted none. This is how a heading or a namespace's comment is changed or removed, and what an import does to every namespace |
| `delete name`, `move name name` | the entry removed or renamed; a move carries a definition or namespace subtree and rewrites its references throughout the session. A single definition moved across namespaces goes at the end. A persistent root's move makes another root, since a root's key is its name (docs/lang.md 3): what was kept under the old name stays there. A delete of a namespace's name removes a namespace that holds nothing |
| `place name [after name]` | the definition moved within its namespace: after another, or to the top |
| `check` | the session's namespace checked; the diagnostics of docs/lang.md 5 |
| `commit message` | a commit of the session, refused unless it checks or while it holds conflicts; the ref advanced, or, when the ref moved on, the commit merged into it as `merge` does, the session the merge session if that is not clean |
| `merge ref where [session]` | the commit at where, a ref or a commit, merged into the ref (section 5), refused when the ref's name is a session's: nothing to do, a fast-forward, the automatic commit, or the merge session named, which without a name is a refusal |
| `conflicts session` | a merge session's conflicts, each its kind, its name and its three text hashes |
| `abort` | the session dropped |
| `log`, `diff a b` | the history of a ref; the names that differ between two commits |
| `hash [name]` | the source tree root, or the stored source hash, code hash (or `-`) and name of the requested definition |
| `apps ref` | the apps at the ref's head, from the index: each constant's full name, its program's hash and what the record says, in the order of the full names (section 11) |
| `build name` | the program's binary made and cached (section 10), or the diagnostics |

- **A namespace checks** when every definition in it resolves and
  types, its apps fit the app index (section 4's limits), and every
  function named `main` or named by a `prog` (section 8) passes the
  whole-program checks as a program. Section 12
  asks what to demand of what no program reaches.
- **A put may leave a session that does not check.** An edit of several
  definitions passes through states that do not; only the commit is
  held to the invariant.
- **Where an operation reads** is a session by its name, a ref by its
  name, which is its head, or a commit by the 64 digits of its hash. A
  session never has a ref's name, so a name is one or the other.
- **A commit is refused** when the session does not check, with the
  diagnostics; while it holds conflicts; and when its root is its
  base's and it is not a merge session, since there is nothing to
  commit. Nothing is changed by a refusal. When the ref no longer holds
  the session's base, the commit is written beside it and merged into
  the ref.
- **On the Mac** the operations are `lang graph <store> <operation>`,
  the store a file that holds a key-value store's bytes
  (docs/store.md), read whole, written back whole through a rename
  when the operation changed it, and locked for the length of a
  command, so that several agents' commands take turns. A text comes
  on the standard input. Every operation but `build` is built, with
  `import` and `export`, and with `abort` and the writes taking the
  session's name first ([The source graph](lang.md#the-source-graph)); `apps` is
  built with the index it reads, and `lang apps <directory>` is its scan
  of a directory, the same lines with nothing written.
  Offline `lang graph` export accepts a trailing `--source`, which also
  writes a tree too large for one import.
  A merge that made a merge session ends with status 3, done and
  waiting for a person, on which the store is written as on 0.
- **In a Garden** they are `garden src <operation>` with `lang graph`'s
  words, on the instance's graph: a text on the standard input, the
  output on the standard output, the diagnostics on the standard error
  as they come, and the status as the exit status. Every operation but
  `build` is served (G2), and `import` and `export` are the mirror's
  (section 7).
- **Two requests are not the graph's.** `SOURCE_BLOB_PUT` and
  `SOURCE_BLOB_READ`, `garden blob put` and `garden blob read`, keep and
  read a public blob of the instance's file system and touch no session
  ([Blob constants in G](file_system.md#blob-constants-in-g)).

For a streamed edit, `SOURCE_IF_SESSION` on SHOW, LIST, PUT, CHECK or COMMIT requires
the named session to remain an ordinary draft on the ref in `where`.
The field `base` holds SHA-256 of the base commit followed by the working
tree hash, each 32 bytes with zero for an unborn base. SESSIONS with a
session name reads its ref, base, tree and merge parent in one snapshot.
The source cell compares the ref and digest while serving each guarded
request. SHOW and LIST read the matched draft. A mismatch returns `SOURCE_CHANGED`.
A successful PUT returns the tree hash for the next request.

## 7) The mirror

- **`garden src export [<where>] <directory>`** writes a commit,
  `main`'s head unless `<where>` names another or a session, as the
  tree of section 2 and records the commit's hash in
  `<directory>/.base`, which git ignores. **`garden src import
  <directory>`** opens the session `mirror` on `main` unless it is open,
  imports the directory's files into it on the base `.base` names, and
  commits it, so an import is an ordinary commit and a directory edited
  while the graph moved on is an ordinary merge. On success it exports
  the resulting commit into the directory and records that revision in `.base`.
  The commit checks the imported root in the same graph operation. If another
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
- **The round trip is tested on every build.** `make` imports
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

```mermaid
sequenceDiagram
  participant V as Guest worker
  participant S as Bedrock
  participant B as the boot space
  participant I as init
  participant K as the binary cache
  V->>S: the Linux kernel's line, system=<hash> or nothing
  S->>B: the slot to boot: the root's hash, Bedrock's hash and binary, init's binary
  S->>S: not that Bedrock: exec it#59; the binary's SHA-256 checked
  S->>I: init from the binary#59; every root capability on its boot endpoint
  I->>K: the binary for each program the root starts
  I->>S: SPACE_OPEN for the role's heap and default store
  I->>S: CELL_SPAWN with the Instance, binary, grants, descendant key, printed name and boot endpoint
  I->>S: the child's capabilities as messages on that endpoint
  Note over I: runs for the life of the instance: starts on request, hears every exit
```

- **The root capabilities.** The first cell reads
  [`std.instance.Boot`](../src/std/instance.g) with ordinary `recv`.
  Bedrock tags the optional fields of each `struct sys_boot_message`
  in attachment order. Display comes first, then Input for reading and
  Input for writing, the public asset catalog when present and Instance
  with READ and WRITE. A network boot includes the duplex UDP endpoint
  **after** Instance in the same message. Each other port gets one
  message and one duplex capability. The boot may also supply a Clipboard
  device, GPU ring and filesystem options.
  `WORDS` ends the initial grants with the boot Space, READ and WRITE
  (section 9), the authority over what the next boot runs, Bedrock
  included. On a test line its count tells how many `BINARY` messages
  follow. The tags describe the grants supplied by the installed system.
  They give no additional rights.
  Init can keep a handle, move it, lend it, or duplicate a subset of its
  rights. Input comes as separate read and write grants. The display owner
  receives a nontransferable read clone. The gateway receives the input
  injection grant. See [handle rights and loans](mailbox.md#5-handle-rights-moves-and-loans).
- **Recovering the desktop.** Init lends the compositor the Display and the
  writable scene inspection Memory. The gateway keeps its read clone for the
  lifetime of the instance. On an unexpected compositor exit, init stops each
  attached graphical client by incarnation, including Home. It waits for their
  exits and the return of both loans. The replacement receives fresh channels
  to the GPU and clients. Home reconnects to the running gateway and to the AP
  session when present. Init starts each client from the same binary, under
  the same label and with the same RAM share. The compositor acknowledges its
  first presentation on its boot channel. An intentional exit stays final.
  If the replacement exits during startup, init takes the root-failure path.

  ```mermaid
  sequenceDiagram
    participant I as Init
    participant S as Bedrock
    participant C as Compositor
    participant G as GPU cell
    I->>S: Lend Display and scene Memory to compositor
    S->>C: Deliver device grants
    C--xS: Fault
    S-->>I: Loan returns and compositor exit
    I->>S: Stop attached clients by incarnation
    S-->>I: Client exits
    I->>G: End old stream and attach replacement
    I->>S: Start replacement, lend devices, restart clients
    C-->>I: First frame presented
  ```
- **Starting a cell.** Init selects the data for a role or app by opening
  its heap and default store by label. It derives the key for descendant
  tables from that label. A root's `SYS_OP_CELL_SPAWN` takes the
  Instance, the binary, both Space grants, the key, a printed name, boot
  and sync endpoints, flags, slot parameters and the optional blob Memory
  handle in its 448-byte struct. The ring carries the struct size in
  word `b`. The Space and endpoint grants move on success, and init
  keeps the Cell handle it returns until it has handled the cell's
  `EXITED` (docs/m6.md 5). A change of binary can therefore
  keep the same data. Init then sends the child
  its capabilities as boot messages. The compositor and the replicator
  read the messages they read before init. The gateway reads one more,
  a Channel to init, and asks init to start a cell, stop one or halt,
  in place of calling Bedrock itself with the Instance's WRITE: only init
  can wire what it starts. `fork=`, `snapshot=` and `discard=` stay
  Bedrock's, for the bare form, and are refused beside an init until a run
  needs both; a load's development start is the gateway's `discard`.
- **Events follow the capability.** A frame goes to the cell that
  holds the Display, an input record to the one that holds the Input to
  read, and a port's bytes wake whoever holds RECV on its Channel.
  `bedrock_display_holder` and `bedrock_input_holder` are what Bedrock last saw a
  capability move to; no option sets them. One role stays a fact Bedrock
  is told: the replicator's exclusion (docs/kvr.md decision 6,
  `bedrock/space.c`) is about one cell writing other cells' stores, which no
  capability expresses yet, so init names that cell with the flag.
- **Exits** reach init, which holds the Instance, and init tells whoever
  it wired to hear them: the compositor that a client is gone, the
  gateway and the replicator that a cell exited. An `EXITED` that init's
  boot queue has no room for is owed, and the cell's slot kept, until
  the queue has (docs/m6.md 5): init hears every end, in order.
- **Not Bedrock's:** the roles that `compositor=`, `gateway=`,
  `replicator=` and `peer=` name, and the wiring behind them; those are
  init's words. The ports stay `vzrun`'s to offer and Bedrock's to find.
- **The bare form stays:** `bedrock <binary>...` with no init runs each binary
  as a cell with no role, which is what the tests of M0 to M3 and most
  of the store's need. A run that names a role or the peer names an
  init with `first=<cell>`: Bedrock loads the other binaries into Memory
  objects and gives them to init with the words of its line that name
  cells, and init starts them. Init is the line's last binary and runs
  in the last slot, so the other binaries run in the slots of their
  places and a load at run time takes the slot it took before: an index
  typed or printed today is the same index with init. A
  line that names binaries is a test run and never reads the boot space
  (section 9). The Linux kernel keeps `init=` and `root=` for itself and
  hands neither to its init, so the words here are `first=` and, in
  section 9, `system=`.
- **The local G root.** A parameterless function declares its Bedrock requirement
  with `bedrock p` as its first statement. The operand is the SHA-256
  of the Bedrock executable, written as a lowercase hex string literal
  or a G string constant. It is part of the checked function and its source
  closure. The [offline first cell](system.md#two-handoffs-and-one-confirmation)
  gives the root a reader for a startup record containing a readiness
  writer. With C init the function takes `endpoint int`. Its SEND end
  authorizes one readiness message, the integer 1. Before declaring
  readiness the root may request a desktop once.
- **Desktop services.** [The desktop root](../src/sys/desktop/root.g)
  sends the checked identities in `Services` and a buffered reply writer.
  Source is a content hash. The gateway, vault, clipboard and GPU relay
  are G program hashes. Init resolves each program it starts in the
  selected slot. The request supplies no executable bytes, labels or
  flags. Init starts `source` and waits for its graph and retained runs.
  Both boot paths then use the same session startup and private grants.
  A missing GPU port or loss of Source, the gateway or the GPU relay
  ends the source desktop.
- **Home's store.** Init asks for Home with 2. The root uses
  `spawn prog home.session` and keeps the Cell.
  Every incarnation opens the child table `home` under `#system`.
  A direct start labelled `#system.home` would open a different store.
  After each spawn the root replies with 2 and the writer of the
  child's unbuffered channel. Init sends an empty channel reader with
  RECV alone. After delivery, init checks that the live named child in
  the root's share holds that exact reader and records its incarnation.
  Only then does init send Home's prepared grants on the private channel
  and lend the Display. Init refuses starts as busy until DISPLAY precedes any CLIENT.
  The root cannot register clipboard clients or unlock the vault.
- **Session clipboard.** Init starts [the clipboard](clipboard.md) under
  `#clipboard`. An authenticated build of the image's clipboard is required
  for a managed desktop and for access to the native device. Without the
  compiler grant a desktop can still copy and paste locally. Init keeps the
  administration channel and gives each Home incarnation a fresh private
  port. The service and headless providers survive display recovery.
- **Management authority.** Init starts the gateway directly with a
  private boot endpoint. The gateway gets Instance READ and the Source
  channel. With an agent port it also gets the port and Input WRITE.
  Only a managed boot with the [verified compiler grant](source-build.md#the-private-compiler-endpoint)
  and an authenticated build of the image's gateway program gets the
  application management channel. Otherwise the only init request available over the agent port
  is HALT. The root cannot choose a reader for these grants.
  When the vault port is present on a verified desktop, init checks the
  selected vault's build the same way before granting the port. It reuses
  the vault's recorded label and [retirement protocol](vault.md#retiring-a-programs-stored-data).
  Boot-slot management stays with the staging boot.
- **The C bootstrap.** In a source slot, init admits the staged
  G executables to the ordinary program catalog and directly starts the G
  root under the reserved label `#system`. Ordinary app starts and retirement
  exclude `#`, so the heap, default store and descendant table of an app
  labelled `system` remain its own. Init gives the root the readiness endpoint
  and keeps Instance WRITE and the boot space. Init copies
  current to good on readiness only when Bedrock selected current
  automatically for confirmation. The G root's exit ends init, so the
  existing attempt and fallback policy applies. Packaged systems select
  the same services using their role line.

Both desktops use [the same gateway entry](../src/sys/gateway.g).
Init creates the scene Memory and connects Home to the gateway. Source-selected
Home can inspect the instance and use Source. Its link cannot submit init
requests for the operator and it receives no vault control. The G root
can start other children before requesting desktop services. Bedrock chooses
free slots for the services, and init targets controls at the recorded
incarnation of each application. When a root declares readiness without
asking for services, C init retains the agent port for PING and HALT.
The offline G first cell drops that port.

After Home's first shown presentation, init acknowledges the frame on
the supplied writer. Only then can the G root confirm readiness. A cursor
frame cannot confirm a boot. A sleeping display leaves the gateway available
while confirmation waits. Init retains the display control writer for
graphical starts and recovery. Both boots handle exits, build requests,
cache exports and label replacement in the same event loop.

```mermaid
sequenceDiagram
    Init->>Root: Start #system with bootstrap writer
    Root->>Init: Services and reply writer
    Init->>Source: Start exact front end and grant verified compiler if available
    Source->>Init: CELL_READY after graph open
    Init->>Clipboard: Private administration channel and optional device
    Init->>GPU: Ring and port
    Init->>Gateway: Inspector, scene reader, Source and operator grants
    opt Verified management and vault port
        Init->>Vault: Start exact vault and grant unlock source
    end
    Init->>Clipboard: Home port
    Init->>Root: Request Home start
    Root->>Home: Spawn named child with reader
    Root->>Init: 2 and writer after startup
    Init->>Home: Nontransferable reader
    Init->>Init: Verify holder and incarnation
    Init->>Home: Boot reader with control, inspection link and clipboard port
    Init->>Home: Display grants and GPU stream
    Init->>Gateway: Home link
    Home->>Init: First frame shown
    Init->>Root: Presentation acknowledged
    Root->>Init: 1
    opt Automatic current
        Init->>Init: Copy current to good
    end
    CLI->>Gateway: Start editor at notes
    Gateway->>Init: Program hash and label
    opt Cache miss
        Init->>Source: Checked build
        Source-->>Init: Verified result and binary pieces
    end
    Init->>Home: CLIENT with scene channel and incarnation
    Init-->>Gateway: Started cell and incarnation
```

- **C programs are leaves.** `make` writes an entry of kind
  `binary` per C program into `src/c/`, which git ignores, since the
  bytes depend on the machine that built them:
  `src/c/compositor.binary.g` holds the binary's content hash. A one-app
  C build refreshes its own leaf. A C basename must be a G namespace
  component and be unique across `apps/` and `tests/`. On a
  case-insensitive volume the publisher can restore the spelling of a
  miscapitalized suffix when its bytes already match the expected digest.
  Other contents at a conflicting suffix are refused before publication.
  The desktop recipe copies the digest of `c.source` into a G string
  constant. [`binary platform.SOURCE`](lang.md#cells) names that
  content in the root's immutable closure. A later edit to the C leaf
  cannot silently change the selected program.

## 9) The binary cache, boot and the way back

On a stopped instance, `garden boot HASH` first boots with `system=HASH`.
When the bootstrap reports a slot miss, the CLI starts a trusted management
boot on the same disk and asks G4 to stage the local closure. Only a missing
source object triggers Add by hash over a configured direct link or the AP.
Source verifies the received objects and reconstructed bindings in its
replica-local store. If the link ends after the last complete object and
before END, a retry can verify the closure and install its pin offline.
An Add keeps ownership of its installation across AP reconnects. On
offline recovery, the management filesystem retains any missing public
catalog payload before Source commits the installed pin.
The builder checks the requested revision and the
programs it names there, independently of the authored ref. After staging,
the CLI halts management and boots the explicit selection. Current and good
keep their existing selection and attempt counts. [Two-Garden recipe](running.md#boot-a-shared-g-system)

```mermaid
sequenceDiagram
    CLI->>Bootstrap: Boot system=HASH
    alt Slot miss
        CLI->>Init: Stage HASH on the same disk
        alt Source closure missing
            CLI->>Source: Add HASH
            Source->>Publisher: Request missing source objects
            Source->>Source: Reconstruct and verify closure
            CLI->>Init: Stage HASH
        end
        Init->>Source: Build missing reachable code with local SDK
        Init->>Init: Verify builds and commit trial
        CLI->>Bootstrap: Boot system=HASH
    end
    Bootstrap->>Root: Start with readiness grant
```

For a local G system, `garden stage <source-hash>` asks the trusted source
cell to walk that immutable closure and check its root. The result names
the executable code hash for the existing toolchain-specific build cache.
The root’s checked startup type selects the first cell. Both candidate
images are pinned by digest in the build manifest. The compiler endpoint
remains exclusive to the verified C bootstrap.
The program’s authenticated metadata supplies the Bedrock requirement. This slice
accepts the Bedrock in the local build manifest. Init follows the checked
build edges and verifies each G binary and its program trailer. A content
edge must match the manifest digest of the Source binary serving this build.
Init copies those verified bytes to the cache and checks their digest again.
It commits the [pairs of identities](store.md#the-boot-space) to trial. Each published program must fit one 2 MiB block. The slot holds
only its code and binary hashes. The separate 1 MiB region for init in
the [boot space](store.md#the-boot-space) is unchanged. The root entry must run
without external namespace bindings. Ordinary code-hash starts and catalog
lookups also check a declared Bedrock digest against the running binary’s digest. Staging
checks that the image's public asset catalog covers each program's blob manifest. Each later boot uses that catalog, the
slot and the local byte cache.
[Local boot recipe](running.md#boot-a-local-g-system)

```mermaid
sequenceDiagram
  participant D as Developer
  participant I as C init
  participant S as Source and local SDK
  participant B as Boot space
  participant F as Selected first cell
  participant G as G root
  D->>I: Stage source hash
  I->>S: Verify source closure and Bedrock declaration
  S-->>I: Root code hash
  I->>S: Build uncached programs from this closure
  S-->>I: Checked builds with Bedrock requirement and program edges
  I->>B: Commit checked identities and bootstrap binaries to trial
  D->>B: Select by hash or activate current
  B->>F: Bedrock boots the selected slot
  F->>G: Start root with readiness endpoint
  G->>G: Spawn chosen child with channel grant and check reply
  G-->>F: Ready
  F->>B: Confirm an eligible automatic boot from current
```

- **The cache is init's default store**, a plain map, not a tree, so
  the replicator leaves it alone, and a private Space of that store for
  each binary's bytes. It is derived data: a binary stored is committed
  with its Space, without `SYNC`, a pin with the next commit, a
  collection's or a halt's, and a root's binaries with `SYNC` where the
  root is staged.

  | key | value |
  |---|---|
  | `i`, a binary's content hash | the binary's size and the id of the Space that holds its bytes |
  | `i`, a program's code hash, a toolchain id | the content hash of the binary built for it, the count and list of program hashes it starts, the Bedrock hash it requires or zero |
  | `p`, a name | a hash retained by a named pin, including `app/<label>`. What the boot space's three slots name needs no pin: a collection reads the slots |

  The toolchain id is section 10's.
- **What init serves**, to the gateway for the agent and to the source
  cell, as records the step's note settles:

  | operation | what it does |
  |---|---|
  | `push` | a binary into the cache, named by its content hash |
  | `start hash label` | a cell from the cache, a compositor's client when asked |
  | `stop`, `halt` | a cell ended; the instance halted |
  | `pin`, `unpin`, `binaries`, `collect` | the pins, the entries, a collection |
  | `stage root`, `activate root` | a root into the trial slot; a root made current and the instance restarted |

- **A binary is stored in a Space its entry names**, the store's own
  rule for what is larger than a value (docs/kv.md 2). The maximum binary size follows
  the loader's [initial RAM limit](../cell/init.h). A push
  comes in pieces, a megabyte of the agent port's record each
  (docs/m6.md 5). A collection retires a deleted entry's Space.
  [Entries, Spaces and caps](store.md#the-binary-cache)
- **What runs is what was named.** Init hashes a binary's bytes when it
  fills a binary object from its Space and refuses an entry whose bytes
  are not its key's, whoever wrote the store; a push of the true bytes
  replaces it. And a label that a system cell runs under (init, the
  compositor, the gateway, the replicator, the source cell) is not an
  app's: a label names a heap and a default store, and init's is the
  cache.
- **Starting a hash:** a hit starts the binary. A miss asks the source
  cell to build it and starts what comes back. A miss with no source
  cell, no build port, or a build that fails is an error that names the
  hash and the reason; nothing starts in its place.
- **Collection** is mark and sweep over the cache alone. The roots are
  the pins and the running cells. Init follows the programs a build
  starts and the [runtime each binary names](store.md#the-binary-cache).
  It deletes unreachable entries and compacts the store (`kv_compact`).
  Init collects when asked and when a write finds the store at its cap.
  Slots retain their binaries and the authenticated build records needed
  to verify the local gateway, vault and clipboard on restart. On a boot without
  a trusted compiler grant, collection refuses before deleting anything
  if it encounters compiled rows whose edges it cannot authenticate.
  The cap, 64 MiB, well
  under the store's 512 MiB since a store is mapped whole, bounds every
  write init makes, a pin as much as a push: a store that fills to its
  last block cannot be compacted again.
- **The boot space** is a raw space of three blocks whose id Bedrock
  derives as it derives a heap's. Each block is a slot: the root's
  hash, the required Bedrock hash and binary, init's binary and its
  SHA-256, and a count of attempts. A packaged slot carries its role
  line. A source slot carries its checked program list and build binding.
  The slots are **current**, **good** and
  **trial**. Bedrock reads the space with the store code it has, checks
  every length in it as it checks anything a cell wrote, and parses no
  key-value page. Init writes it, through a capability Bedrock gives init
  alone: a cell that could write a slot would choose the Bedrock binary that runs
  as PID 1, so no cell may open the boot space by its id. The slot's
  bytes are docs/store.md's, "The boot space".
- **Boot.** With no binary on its line Bedrock boots the boot space. While
  good has yet to confirm the build in current, it adds one to current's
  attempts and commits; if the count was already 2 it boots good
  instead and says so, or current still when good holds no root, since
  the count only chooses between the two. A current that was declared
  good is not counted. It checks the binary's hash,
  replaces itself when the slot names another Bedrock binary (the slot's binary
  written to the root file system, which is the initramfs's and
  writable, and executed from there; a life that was executed for a
  slot and is still not running the required binary powers off), and starts init. With `system=<hash>` on
  its line it boots the slot holding that hash, whichever of the three,
  and refuses, naming the hash, when none does.
- **When init ends**, by a fault or by exiting, a boot from a current
  not yet declared good restarts as below while good holds another
  root, which is what makes the second attempt and the fall to good
  happen without anyone's hand. When there was nothing to fall back to
  as the slot was chosen, the root declared good or good holding no
  root, or the slot was chosen by `system=`, Bedrock says which root ended
  and powers off. In a test run init's end ends the
  run, as the last cell's does today.
- **For a G system**, the root reports readiness on its granted endpoint.
  For a packaged system, `garden activate` waits for the
  gateway's pong after the restart, sees that the instance came up from
  current, and tells init, which copies current to good and zeroes the
  attempts. Init keeps no timer, so "no fault for a time" is not
  something it can observe; a root that boots and then hangs is not
  counted as failed until someone boots again. When the instance came
  up from good instead, the activation failed and `garden` says so.
- **Activating a root** is init writing it to current and asking Bedrock
  to restart: `SYS_OP_INSTANCE_HALT` gains a restart, on which Bedrock ends every
  cell, flushes the store and executes itself, which boots as above.
  Cells come back from their committed heaps and stores. One mechanism
  serves a new root, a new Bedrock binary and the way back. A restart gives the
  new Bedrock no binaries and drops the test line's program catalog, so an
  instance booted from a line installs its first root this way. A run
  that made a GPU ring (`gpu=` or a source root with a GPU port) has
  `vzrun` give the ring back first,
  and powers off instead, saying so, when it does not (docs/m7.md 4). A
  root older than good is staged again from its
  parts; keeping the last few activated waits for a use.
- **Replacing an app.** A label names its heap and default store.
  Init prepares the executable and its blobs. At a live label it asks
  Bedrock to check the image for this CPU, its direct entry and its
  RAM share before stopping the previous cell by slot and incarnation.
  Init drops its temporary heap and store grants before waiting for exit.
  The successor opens the label’s committed state after the outgoing writer
  closes. An explicit start of the same hash also starts a new incarnation
  with the requested wiring. After wiring succeeds, init
  pins the requested hash as `app/<label>`. The pin survives exit and an
  orderly reboot. If final slot allocation or wiring fails after retirement,
  the label becomes idle and the previous pin stays in place. An explicit
  unpin releases it. Collection removes builds no root reaches.

  ```mermaid
  sequenceDiagram
      participant Caller
      participant Init
      participant Old as Previous cell
      Caller->>Init: START hash, label, wiring
      Init->>Init: Verify build, blobs and pin capacity
      opt Label is live
          Init->>Old: STOP slot and incarnation
          Old-->>Init: EXITED
      end
      Init->>Init: Start and wire cell
      Init->>Init: Pin app/label to requested hash
      Init-->>Caller: Cell index and incarnation
  ```
- **Trying a change** uses what exists. The root is staged, which
  writes the trial slot; an instance booted `incognito=1` with
  `system=<hash>` then runs it on a clone of the store image and throws
  the clone away (docs/vzrun.md 2); `garden try <hash>` is the two
  together. The real instance activates a root that was tried.

## 10) Building

On a trusted Mac boot, `garden src build <program> [<where>]` builds from
the instance's graph and prints a local binary path named by SHA-256.
The default revision is `main`. A hash-only start looks in init's authenticated
cache, then asks Source to find and build the checked program. [Explicit build and wire format](source-build.md)

```mermaid
sequenceDiagram
  participant I as init
  participant S as source cell
  participant V as guest worker
  participant C as fresh Clang and LLD processes
  I->>S: build this hash
  S->>S: the program's definitions from the graph#59; check#59; emit C
  S->>V: BUILD, the C (build port)
  V->>C: the cell flags, the runtime's headers and objects
  C-->>V: a binary, or diagnostics
  V-->>S: BINARY or ERROR
  S-->>I: the binary and what it starts, into the cache
```

- **The compiler runs in the source cell.** `lang/` is C with a small
  need of a C library, which a freestanding shim gives it
  (`lang/cell/libc.c`, formatting and strings, no streams); its input is
  the graph in place of a file. It is the whole front end: parse,
  resolve, check, the memory model, the coroutines, C emission. The
  language's diagnostics all come from here.
- **The Linux worker compiles the C.** Only Source receives the compiler
  endpoint. The worker starts Clang and LLD separately, using the headers,
  flags and runtime objects shipped in the image.
- **The toolchain identity** covers the Source binary and the guest SDK.
  Init admits a build under that identity and the checked program hash.
  A subsequent export or start can reuse the same verified binary.
- **A code generator of our own** replaces "emit C, send it out" with
  "emit aarch64" in the same cell, and the port goes. Nothing else in
  this document changes when it does.

## 11) Apps: what a person or an agent can pick

```mermaid
flowchart LR
  K["const APP App<br/>name, about, main = prog main"] -- "a ref advances:<br/>checked and folded" --> X["the app index, root 1<br/>a header a ref, an entry an app<br/>key: a, ref, SHA-256 of the full name<br/>value: schema, record, full name"]
  X -- "apps ref" --> S["source cell"]
  S --> W["gateway"]
  W -- "agent port" --> M["garden src apps<br/>garden_apps"]
  S -.-> L["a launcher, later"]
  M -- "start hash label, as a client" --> I["init"]
  L -.-> I
```

- **Which functions can be a cell is a fact of their types**, and no
  keyword says it. `spawn cell f` takes a function with no result whose
  parameters cross cells (docs/lang.md 4). A program, what `start`
  takes, is narrower: a function with no parameters, since whoever
  starts it has a boot endpoint to give and nothing else. What a
  starter can wire is narrower again, and depends on what the program
  speaks on that endpoint.
- **A `prog` is typed by the boot endpoint.** `prog f` has the type
  `prog T`, `T` the type of the `endpoint T` that `f`'s program names,
  of which a program has at most one (docs/lang.md 2). An entry of the kind `binary`
  is a `prog arr byte`, which is what a C peer's payload is to the
  language, and so is a program that names no `endpoint`: the checker
  cannot tell a C binary that never reads its boot Channel from one that
  reads bytes on it, so `prog arr byte` says "bytes, or nothing", and a
  program ported from C keeps its type. Its starter gives it a Channel
  that it never opens, as Bedrock does today. The value is the program's
  hash and nothing more: the type
  is the checker's, which works on names, and the code hash erases
  them (section 3), so nothing in the 32 bytes tells a compositor's
  client from any other program that sends bytes. A hash that arrived
  as data is a `prog T` on its sender's word: 32 flat bytes, decoded
  like any value, by `decode prog T b`, which is `None` unless `b` is
  32 bytes, as a field of a message whose type the receiver names, or
  inside a record decoded, an `App` from an index entry; there is no
  conversion word. That costs no safety
  where the peer trusts no message, as the compositor trusts no client
  (docs/m4.md 3); it is what keeps a root, and a list of apps, from
  wiring a program to a peer it does not speak to.
- **The compositor's clients get a type of their own.** A client
  encodes the records of `cell/scene.h` by hand, and a client that
  named `endpoint arr byte` would be a `prog arr byte`, as every C
  binary is. `std.scene.Msg`, in `src/std/scene.g`, the namespace of the
  compositor's protocol in the language, is `arr byte` under a name of
  its own: a named type (docs/lang.md 2, "Definitions"), whose values
  fit across the name at the top and only there, Go's rule for a
  defined type. A client puts `encode`'s bytes on a `wchan std.scene.Msg`
  and reads a `std.scene.Msg` with `load` and `decode` as it read bytes,
  and a `prog std.scene.Msg` is no `prog arr byte`: a compositor's client
  to the checker. To the code a named type is its structure, so
  `tests.clicker`, which names `endpoint std.scene.Msg`, is the binary it was
  with `endpoint arr byte`, byte for byte. It keeps its own copy of the
  protocol's constants and records, which move into `scene` with a
  second client in the language; with the compositor in the
  language, as it is, `std.scene.Msg` can become an enum of the messages,
  which changes `cell/scene.h` and every C client.
- **An app is a constant** of the type `App`, a record in the root
  namespace, that names a program:

  ```
  type App = rec
    name buffer 64 byte,
    about buffer 256 byte,
    main prog std.scene.Msg

  const APP App = App {
    name = "Clicker",
    about = "Twelve rects that turn on and off at a click",
    main = prog main }
  ```

  `App` is in `src/prelude.g`, on one line, and `tests.clicker.APP` is
  the first app. A tree whose root `App` is no `rec`, or that has none,
  has no apps. `App`'s fields are fixed-size, so that `decode App` reads
  an entry in place: `name` and `about` are counted `buffer`s, 64 bytes for a
  line of a list and 256 for a sentence or two, and the record is 368
  bytes, C's layout, `name` at 0, `about` at 72 and `main` at 336. It
  has no label, which the starter chooses as `garden start` has it; no
  icon, which arrives with what draws one; and no version, which the
  entry's schema says. An app is a constant of a record (docs/lang.md
  2, "Definitions"), which the checker folds; the emitter refuses one in
  a program (`E036`) until a program reads one, and the index is its
  reader. A function is an app because such a constant names it:
  - What the list shows is not in the program's hash. A new name or
    description changes the constant's code hash and leaves the
    program's, so its cached binary and every root that names it stand.
  - The record grows by a field without a change to the grammar, and a
    field arrives with what reads it: an icon with the launcher that
    draws one.
  - A function that could be started and has no record is not offered,
    and two records may name one function.
  - `main` is a `prog std.scene.Msg`, so an app is a compositor's client. A
    C program has no `App` and is in no list of apps; it is started by
    its hash or its full name, below.
- **The app index** is what a list reads. For each ref of this Garden
  it holds a header, at key `a`, the ref's name and a zero byte, with
  the commit its entries were folded from and their count; and one
  entry per constant of the root namespace's `App` at the ref's head,
  at that key and SHA-256 of the constant's full name, which can be
  longer than a key holds. An entry is its version and lengths, the
  schema, the constant's folded value in the bytes `encode` gives a
  record, and the full name
  (docs/store.md, "The source graph"), so that a program in the
  language lists the apps with one scan of a range and `decode`s the
  record of each entry whose schema is its `App`. The entry holds the
  program's hash, since `prog` folded it into the record.
  - It is in root 1 of the source cell's store, beside the sessions,
    and is never synced. It is derived data (decision 8), and two
    Gardens' heads differ: a synced entry would be one key with two
    writers, which section 4 keeps out of the synced root.
  - The source cell writes it in the store commit that advances the
    ref, whether by a commit, a merge or the replicator's notice, so
    the index is never ahead of or behind the head. On the Mac every
    advance of a ref, a commit, a fast-forward and an automatic merge
    commit, folds the apps after step 1 of the tree's check that it
    runs anyway, when every definition is checked in one checker, so
    that the fold costs the hashing of each app's program and no second
    check; and writes the ref's range in a transaction of root 1 right
    after the one of root 0 that moved the ref, the file holding both
    or neither. The limits of section 4 are the tree's check's, each an
    `E004` at the constant, so a tree past one does not check: no ref
    advances to it, and a merge that makes one is a merge session, in
    which apps can be deleted. The fold fails only for a fault.
  - An entry is written again when its bytes change: when the record
    was edited, or when anything its program reaches was, which changes
    the program's hash in it and which the constant's own text does not
    show. The constant's own code hash is not in it: it is a function of
    the schema and the record.
  - **The schema** is the code hash of the `App` the entry was folded
    with, as a persistent root's entry carries its type's
    (docs/store.md), since the language keeps no version numbers for
    its data. A code hash is structural, so a reader decodes an entry
    exactly when its schema is the code hash of the `App` it was built
    with, where a check of the size alone would decode a record whose
    fields were reordered, or retyped at one size, into garbage. `lang`'s
    reader holds the code hash of `src/prelude.g`'s `App`, and `make`
    fails when the two part, so that a field arrives with what reads
    it; an entry of another `App` is listed by its full name and its
    schema. At a ref's head the index holds the head's `App`, so a
    reader of another is a program built from another commit.
  - **The invariant:** a ref's entries are what a scan of its head's
    constants of the type `App` gives. An index whose header is
    missing, as a store's from before the index is, is of another
    version, names another commit than the head or counts other than
    the entries in its range is written again from that scan when
    `apps` reads it. The graph's model test compares the index with the scan after
    every commit, fast-forward and merge, 442 times a run, and has
    `apps` give back the index of a header it dropped.
- **The list.** `apps ref` (section 6) answers from the index. On the
  Mac `lang graph <store> apps <ref>` prints a line per app in the
  order of the full names, `tests.clicker.APP <the program's hash>
  Clicker -- Twelve rects that turn on and off at a click`, and `lang
  apps <directory>` the same of a directory, by the scan. In an
  instance `garden src apps <ref>` prints the index for that ref.
  Standalone and graph-only MCP sessions answer `garden_apps` from the
  instance's index at `main`. The repository server reads the same index
  when the call names an instance. With the argument omitted it lists local apps. [MCP implementation](../host/macos/cli/mcp.swift)
- **Starting.** What the list gives is started by its hash as a
  compositor's client, `start hash label` of section 9, since the list
  holds clients alone. A program with no record is started by its hash,
  or by its full name: `hash name` (section 6) and then the same
  start, which `garden start` and `garden_start` do when given a name
  where they take a hash. A `binary` entry's `hash` is the binary's
  content hash, so a C program is started by name the same way.
  Whoever starts by hash or by name says whether the cell is a client,
  as `garden start` has it today: no record says it for them.
- **In the language a program is spawned.** `spawn prog` takes a
  program's main or a `prog T` where `spawn cell` takes a function: its
  argument is one end of a channel of `T`, the program's boot endpoint,
  and it takes the name and the namespace bindings a `spawn cell` takes
  (docs/lang.md 4).
  `start` is the name of init's operation and of `garden`'s command,
  and no word of the language.
- **A program named in source is pinned.** `prog f` folds the
  program's hash where its starter is compiled, so a starter that names
  a program starts that version until it is compiled again, which a
  change to the program brings about: the code hash of whatever holds
  the `prog` covers what the program reaches. The compiler checks there
  what it can, among it the namespaces the program's persistent roots
  need (docs/lang.md 3). A start by a hash or a name that arrived as
  data, a launcher's, is checked when it runs, and that check is the
  guard in both cases: the binary lists the namespaces it needs, and a
  start that binds too few is refused with a message that names the
  program and the namespace, `chess needs shared`.
- **Lookup for program spawn (A8g).** Three SHA-256 identities have
  different inputs. `prog f` hashes the checked code graph rooted at
  `f`. Home shares the source graph hash that identifies retrievable
  source. Init’s PUSH and binary cache verify SHA-256 over the flat
  binary bytes. A binary built from `f` carries its code hash, a
  structural digest of the boot message type, and its implicit naming
  information in its program trailer. The code hash covers the namespace
  when it can affect the child name or relative persistent keys. A named
  entry publishes this trailer when it has a checked `prog T` interface.
  Its namespace declaration lists
  access by main and the same-binary spawn entries.
  A caller identifies the program by code hash. After resolving it to a
  trusted binary, Bedrock checks its boot type and namespace
  declaration before transferring the endpoint. A8g resolves the hash in
  a private catalog. The boot operator can pre-enroll a binary with
  `run.sh prog=<binary>`. For a runtime miss Bedrock asks init.
  Init verifies the (code hash, toolchain ID) binding or builds it, then
  publishes frozen executable and blob Memory. Bedrock checks
  the program identity, expected boot type and binary hash before publication.

  ```mermaid
  flowchart LR
    F["G target"] --> B["Separately built binary and interface"]
    F --> P["Caller embeds code hash"]
    B --> C["Bedrock program catalog"]
    P --> I["Init resolves P at the active toolchain"]
    I -->|Verified publication| C
    P --> S["CELL_SPAWN resolves the code hash"]
    C --> S
    S --> V["Check the selected binary's boot type, endpoint rights and namespace names"]
    V --> K["Child main with endpoint and committed snapshot"]
  ```

- **A launcher in Garden** is not in this plan. It will be a
  compositor's client that reads the index through `apps` and asks
  init to start what was picked, with two fields beside the list, one
  for a hash and one for a full name. The field for a hash starts what
  this instance's cache or graph holds. The vision's "Add by hash..."
  (docs/project.md, "The vision") asks more of it: a hash the instance
  never held, whose source arrives from the global graph and stays in
  the account's index (section 12).

## 12) Acceptance and open questions

The end state, each item to be met on the Mac and written up with its
step:

1. `make` imports `src/`, exports it byte for byte and imports
   again for the same root hash. Met in L3c: `lang/roundtrip.sh src`
   in every build (docs/measurements/l3c-source-graph.md).
2. A type renamed across the tree changes text hashes and no code hash;
   two functions that differ only in the names of their locals have one
   code hash; a changed function changes the code hash of every program
   that reaches it and of no other.
3. Two sessions that edit different definitions merge without a
   conflict; two that edit one definition differently conflict by name;
   a clean merge that does not check is not committed. Two that each
   add three definitions at the end of one namespace merge with each
   side's three together, in the same order on both Gardens, and one
   that moves a definition the other edits merges to the edit in the
   new place. Met in L4: the model test's second phase and its directed
   cases (`_build/graphtest`, lang/test/graph_test.c;
   docs/measurements/l4-merge.md has the costs).
4. Two Gardens linked by `garden link` that each commit to `main`
   end on one commit, the same on both. Met in G1: two instances with a
   gateway, a replicator and a source cell, a commit on each at once,
   and each source cell's meet made the same automatic merge commit,
   both heads on it 32 ms after the commits returned
   (docs/measurements/g1-source-cell.md); `_build/graphtest` has the
   same without a Garden.
5. Every test recipe of AGENTS.md 4 that names a role runs through init
   as it is typed today: each cell prints the lines it prints today and
   `frames=` gives the same hashes. Bedrock's own lines change only where
   they say who started a cell, and the step lists each.
6. A root whose init faults is tried twice and the instance comes up on
   the good root, saying so, with nobody booting it again by hand.
7. A definition of an app put through `garden src`, committed and
   built, runs in the instance without a reboot of the VM. A root that
   names a rebuilt compositor is tried, activated, and the root before
   it staged and activated again by its hash.
8. The cache after 100 edits and a collection holds the binaries the pins
   reach and no other.
9. A root that names a different Bedrock binary boots under that binary.
10. The numbers of AGENTS.md 2.5, in docs/measurements/: `tests/hello`
    before and after init; a start by hash on a hit against
    a root's `CELL_SPAWN` from bytes today; a build through the port; a restart; the import
    of the tree; a collection; a commit with the app index against one
    without, measured in L5 (docs/measurements/l5-app-index.md).
11. An agent lists an instance's apps through `garden mcp` and starts
    one by the hash listed. An edit of that app's function, committed,
    changes the hash its entry gives and nothing else in it; an edit of
    its description changes the entry and not the program's hash. A
    function with no record is not listed and starts by its full name,
    and so does a C program. An `App` that names a program of another
    endpoint type is refused by the checker. Met on the Mac in L5.
    `lang/roundtrip.sh` compares the committed index of `src/` with its
    directory scan and checks Clicker's program
    hash and metadata. In `lang/test.sh` a two-app fixture checks the
    effects of program and description edits and a branch on both entries.
    An `App` with a program of the wrong endpoint type is `E008`
    (lang/test/err_const_app.g).
    The [G3 VM test](../tests/label-replacement.py) exercises the instance
    index through MCP, replacement by its listed hash, full-name starts
    for unlisted G and C programs, persisted state and collection.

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
  Two things are not asked of it. What only the
  emitter refuses, a message type it cannot carry across cells, a
  function declared and never defined, is said when a program reaches
  it: the emitter emits a program. And a function with type variables
  or block parameters that nothing uses is checked where it is used,
  so not at all, and is held to its syntax and its qualified names; its
  plain names resolving is the least to ask, and the resolver cannot
  yet tell a plain name that names nothing from a builtin.
- Whether a failed check should print the function's code hash in place
  of its name, with `garden console` resolving it through the graph, so
  that renaming a function rebuilds nothing either.
- Whether the emitter should emit by code hash, one copy for two
  definitions of one code hash, so that equal code hashes mean equal
  bytes with no exception. The binary cache is right either way, since
  either binary is the program; the step that keys the cache by the
  code hash (docs/source_plan.md G2) is where it would matter first.
- What an account is to the graph, and with it who may advance a ref.
  The vision has an index of the graph be an account's, on whichever
  instances are that account's (docs/project.md, "The vision"); here
  the instances whose refs meet are whichever two are linked. Bootstrap
  supplies init’s cache store. Init selects the source cell’s store by
  label. Write access follows the Space grants. The replicator can open
  eligible spaces by id (docs/store_plan.md 13).
- Who serves a first fetch when all publishers are offline, and who may
  advance published symbols. [Source availability](sharing.md#follow-one-hash)
- What an account's index is. A ref is one tree of namespaces, and the
  app index lists that tree's apps (section 11). A cell added by its
  hash brings definitions under full names the account's tree may
  already give to others, a `scene` of another version, and a merge
  over names (section 5) would make conflicts of them.
- Restarting only the cells a new root changes needs a cell replaced in
  place with its capabilities kept, which is also what a reload of the
  compositor waits for (docs/m6.md 5).
- A cell made by `CELL_FORK` under a replicator gets no owner Channel since
  init, which never hears of a spawn. An unnamed one's store is its
  binary's, filled through its parent's while the parent lives; a named
  one's is its table, which its parent never holds, so the replicator
  pulls into it once the cell has ended, which init tells it (A8g).
- What an app's icon is: pixels in the record, which every scan of the
  index then reads, or the hash of a constant that holds them, which
  the language cannot yet write.
- Whether a run with a window restarts cleanly after Bedrock executes
  itself. The console ports and the Display, which is in memory, reopen
  (docs/measurements/s3-boot-space.md); `display=1` is not tried.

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
8. **All persistent data syncs; caches do not.** Binaries may sync between
   compatible Gardens later.
9. **Source is the only compiler caller.** The Linux worker runs inside
   Garden and accepts the checked emitter output on its private endpoint.
10. **Only Bedrock is fixed from inside**, and it replaces itself with the
    one a root requires.

Each of these is open to being overruled:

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
15. **Init owns the binary cache.** It reads the cache on every start.
16. **The source cell is the compiler.** A put must parse and check, so
    the graph's holder needs the front end; one cell then holds the
    build port.
17. **The selected first cell starts a local G root** with its readiness
    channel. The G root starts its children. C init wires packaged systems.
    [G4](source_plan.md#g4-the-root-function-in-the-language) tracks the desktop conversion.
18. **A function's own name is in its code hash** while the emitted code
    prints it.
19. **C programs are `binary` entries**, so that a root's hash covers the
    compositor it starts and the way back brings the old one with it.
20. **A new root restarts the instance; a changed app restarts the
    app.** Replacing only the changed cells waits for replacement in
    place.
21. **Trying a root is an incognito instance**, which exists, over forks
    inside one instance, which would be new.
22. **An allow-list for `asm`**, over a deny-list (section 10).
23. **The source tree's root is `src/`**, and `.base` is not in git, so
    that two branches never conflict over it.
24. **The binary cache stores a binary in one commit** with its entry.
    A build's result is bounded sooner, at 16 MiB
    less its digest, by the buffer the source cell takes it in.
25. **Events follow the capability; the replicator alone is named by a
    flag.** Bedrock stops knowing who the compositor and the gateway are.
    Its exclusion rule for the replicator has no capability to hang on
    yet.
26. **Three boot slots, and Bedrock restarts when init ends**, so that a
    root can be tried before it is current and the way back needs no
    hand.
27. **The words are `first=` and `system=`.** The Linux kernel consumes
    `init=` and `root=` and never shows them to its init.
28. **An app is a constant that names a program, not a keyword on a
    function.** That a function can be a cell is in its type already,
    and what a list shows of it is data, which must not be in the
    program's hash.
29. **A `prog` is typed by its boot endpoint**, in the checker and not
    in the hash, whose structure has no place for a nominal type. The
    compositor's clients get a nominal type for it.
30. **The list of apps is read from an index, derived and never
    synced**, keyed by the constant's full name, over a scan of every
    constant at each listing. Each Garden derives its own from the
    graph it has.
31. **C programs are in no list of apps.** They are started by hash or
    by full name, and become apps when they are ported.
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
    writes definitions, the one `make` tests on every build, and what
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
38. **The Mac's graph is a tool and a test, and `src/` stays
    canonical there** until the source cell (section 7). A store in a
    file under `_build/` is made again by one import; what a session
    commits there reaches git as an export.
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
43. **A program that names no `endpoint` is a `prog arr byte`**, as a C
    binary is, over a type of its own for a program that speaks nothing:
    the checker cannot tell a C binary that never reads its boot Channel
    from one that reads bytes, a program ported from C keeps its type,
    and no type word is needed that no value has.
44. **`std.scene.Msg` is `arr byte` under a name, a named type with Go's
    rule**, a value fitting across the name at the top only, over a
    record of one field, which would not cross cells today and would
    have every client wrap and unwrap its bytes and change its
    program's hash.
45. **A constant of a record is folded for the index and refused in a
    program until a program reads one**, over emitting it now as a C
    compound literal that nothing calls for.
46. **The index has a header for each ref and hashes the full name in
    its key, and an entry carries `App`'s code hash as its schema**,
    over entries alone keyed by the full name: a header tells a missing
    index from an empty one and from one a moved ref left behind, a full
    name can be longer than a key, and a schema has a reader decode
    exactly the entries of the `App` it knows, where a size alone lets
    reordered fields through.
47. **A hash that arrived as data is decoded, `decode prog T b`, with no
    conversion word**, over `prog T h` from an `arr 32 byte`: a `prog T`
    is 32 flat bytes like any value, and the word would be a second way
    to say what `decode` says, told from `prog f` by its arguments
    alone.
48. **The source cell runs under the label `source` in every run**, a
    test run's as a root's. Init opens the data pair using that label.
    This keeps one graph from boot
    to boot and is the same tree in every Garden, which is what the
    replicator pairs. The other roles' stores hold nothing that must
    outlive a change of path.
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

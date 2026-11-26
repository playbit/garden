# A8e · Reading the starter's committed roots

A named child has its own writable table. A spawn can also bind names in
the child's program to the parent's table. The parent retains its handle.

```g
persist count int                          -- in the parent's program namespace
persist count int in shared                -- in the reader's source namespace
let c = try spawn reader "chess" out in shared
```

The trailing `in` takes one or more lower-case identifiers separated by
spaces. Each names the same source, the spawning cell's own table. A bound
root uses its declaration's last word as its key. Thus the two declarations
above both look up `count`. Existing own-table keys retain their relative
paths. Two declarations in the same storage namespace must have distinct
keys. The binding word belongs to the binary's interface and is independent
of the names of source files.

## Binary and spawn

The binary header points to a bounded namespace declaration. It identifies
the default table and the named slots, and specifies the slots each entry
reads or writes. Ordinary calls, blocks, coroutine starts and global
initializers contribute to the cell entry. A nested spawn describes another
entry. A commit declares WRITE even when control flow skips the statement.
Own-table root initialization retains the single-writer reservation of
`SYS_BINARY_ONE_WRITER`, including the initialization that creates objects.
The supervisor uses the declaration from the binary when admitting a start.
A program without persistent state has an empty declaration.

At byte `SYS_BINARY_FLAGS`, zero declares no roots and the compact
`SYS_BINARY_ONE_WRITER` value declares the writable default table. An
extended declaration holds an aligned link address in that word. The
header gives the namespace count (including the default) and the number
of entry rows. Each row has two 32-bit masks, reads and writes, followed
after the rows by the external names in slot order, at most 31. Open and
initialization of the default table count as a write. The main row's
default WRITE bit drives the same supervisor exclusion in either encoding.

`SPAWN.flags` selects the supplied slots. The supervisor checks the mask
against the entry row before moving any arguments. It checks the parent's
original store handle still grants READ, DUPLICATE and TRANSFER, then
installs a snapshot-only Space in the child's boot info. A child may open
owned spaces through that handle with the same rights. It can map only
committed pages and cannot delegate the handle. Generated startup drops
it before STARTED. The existing message slots remain available to arguments.

The supervisor checks the declaration in the private binary copy that will
run, before installing the binding or moving the spawn arguments.

For a same-binary spawn, the compiler knows the target's requirements.
It diagnoses a missing name as `chess needs shared` and a commit through a
supplied binding as `chess writes shared`. Direct starts have no caller to
provide a binding. Each named child still opens its own table using its
chain of spawn names.

## Selecting a revision

The binding conveys snapshot access to a Space. The parent keeps WRITE.
Startup reads all supplied names through one K4 snapshot of the table.
Block zero and the remaining blocks must report the same committed
generation. Entries missing at that revision start at zero. The reader
copies fixed-size values before global initializers and STARTED. For an
object entry, startup reads the committed blocks of the object through
the table. Its stored layout, lengths and tags determine the blocks to
pin, so a trim leaves unused blocks outside the copy. Successive maps
must name the same generation. Startup copies the value into private
storage and checks the table
generation again after reading objects because a root commit publishes
the table and its objects together. A concurrent commit must never produce
a successful start with mixed revisions. Ordinary local edits to a bound
value affect only that child's working copy.

```mermaid
flowchart LR
    P["Parent · WRITE"] -->|commit| T["Parent table"]
    T -->|one committed revision| S["Snapshot reader"]
    S -->|initialize before STARTED| C["Child roots"]
    O["Child's own table"] --> C
```

The acceptance run keeps the first reader alive across the second commit.
It asks both readers for their values after that commit and checks 1 and 2.
The startup measurement times the same named-spawn path with and without
the snapshot, through STARTED.

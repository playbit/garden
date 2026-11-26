# A8f · Owned object fields

A document has two kinds of ownership. Its table is the store owner that
authorizes creating and opening child spaces. In G, exactly one field
owns the id that keeps each child reachable.

Consider two persistent roots, `draft` and `saved`. Both have a `cover obj
Cover`. After `moveobj draft.cover saved.cover`, the draft field is empty
and the saved field holds the same id. The child's store owner was the
table before the move and is still the table afterwards. The store needs
no operation to change its owner. Each move between roots requires both
roots in the commit, including after the moved field is upgraded or
replaced. If the destination held a cover, that commit retires it.

```mermaid
flowchart LR
  T[Cell table] -->|store owner| C[Cover space]
  D[Draft cover] -. before move .-> C
  S[Saved cover] -. after move .-> C
  D --> X[Commit both documents]
  S --> X
  X --> U[Unlink former saved cover]
```

## Creating, opening and borrowing

`newobj field value` creates a space under the cell's table, writes the
payload, and installs its id in the working document. Opening an empty
field returns `None`. Opening a present child verifies its table and
schema and returns an `opened T` handle inside `Some`. One writable handle
may be open for a given child at a time. A second open through any field
that names that child fails until the first handle drops. An absent local
space or invalid header ends the cell with a diagnostic. A handle grants
write access, so opening through a bound read-only namespace is refused.

`objref handle` borrows a writable `ref T`. The compiler tracks the
reference back to the handle binding. Moving or dropping the handle with
a live borrow, or returning a borrow of a local handle, fails the lifetime
check. Open handles cannot persist or travel in a message. A handle opened
before replacement continues to lend the old mapped value until it drops.
Further edits to that retired object have no owner through which to commit.

The owner occupies a field of a persistent document. Its id cannot be
copied, serialized as a G message, or taken out by copying an enclosing
record. Its payload can contain links, fixed records and growing data.
A payload containing another owned field is refused. This keeps every
field replacement within the store's explicit list of retirements.

## Commit and recovery

For each child touched in one cell, the runtime keeps its original and
current document, its space handle and whether a G handle is open.
`commit` selects the named documents. Children still in those documents
join the publish list. Children displaced from them join the retirement
list through a separate WRITE handle. A child created and then displaced
before its first commit can be abandoned on last close. Publishing an
unrelated root leaves the pending replacement private.

The store validates both lists before publishing. Its 64-space publish
limit includes the table and object roots. Up to 16 retirements fit in a
commit. Physical reclamation follows the unlink and the last open handle.
A fixed payload maps its blocks. A growing payload reserves at least 32
blocks when opened, with guard space for an appended element, and uses
the same fault-driven growth as a variable-size root. In programs with
owned fields, variable-size roots share half the non-table slots and the
other half is available for children. The cell has 64 growing-run
descriptors. At most 32 can be permanent document roots. Completing
initialization or dropping the open handle returns the child's mapping
slots. Its pending transaction can still commit dirty data through the
space handle.

An earlier compatible child schema is converted on open. The replacement
joins the same transaction as the document. Older documents can preserve
later fields through the existing root-entry schema union. An edit that
would clear a counted element or a branch with a retained owner is refused.
The restart test checks live ids and values, including a growing child
that crosses a block boundary. [Disk contract](store.md#a-persistent-fields-object) · [Acceptance program](../src/tests/objfields.g) · [Restart test](../tests/objfields.py)

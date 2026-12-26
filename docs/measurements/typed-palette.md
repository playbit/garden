# 2026-12-26, a reviewed palette, display and sender costs

For [A9's typed-value trial](../lang_plan.md#reading-checked-constants-as-data)
in [#821](https://github.com/playbit/garden/pull/821), **compile the colors
into a fixed display if nobody else chooses them**. When a launcher chooses,
share [Home's Palette](../../src/sys/home/look.g) and pass it to the entry.
For live changes add an ordinary receive Channel of complete palettes.
Keep the document and its checker with the person or program that edits it.

A fixed entry added 2,344 binary bytes to compiled defaults. Live delivery
added another 4,900. Moving the scalar reader out of the display saved
992,924 display bytes in the live case. Starting a new checker just to
feed one display cost more in total than reading locally.

```mermaid
flowchart LR
  S["ACCENT = 0x2F6FD0<br/>HIGHLIGHT = ACCENT"] -->|Whole checks and folds| A[Look up scalars]
  R[PALETTE constant] -->|Whole checks fields| B[Match schema and fold fields]
  A -->|Palette| V[Check RGB and contrast]
  B -->|Palette| V
  V -->|Valid initial value| F[Typed entry]
  D[Reviewed literals] -->|Palette| F
  V -->|Valid replacement| C[Channel]
  F -->|Validate| P[Display]
  C -->|Validate then replace| P
  C -->|Invalid value or closed| K[Keep last valid palette]
```

## What the display carries

One headless G display prints the offset and all seven colors. It uses
[Home's contrast test](../../src/sys/home/appearance.g) and checks each
RGB value fits 24 bits. Text needs 3 against window, title 2 against
desktop. No drawing, persistence, subscription service or file I/O.
The offset in every display is `const OFFSET_MINUTES int = -8 * 60`.
The separate Clock read checks the document folds to the same −480.

All sizes below are **measured bytes**, including test instrumentation.
Text is ELF `.text`. Binary is the full linked `.bin`, including constants,
runtime code and trailer. Functions count the `fn` rows of `lang check`,
before backend optimization. The parent in the first three rows is just
a timing fixture for an ordinary zero-argument start. Those displays
can run alone.

| Display input | Display text | Binary | G functions | Parent text | Binary | G functions |
|---|---:|---:|---:|---:|---:|---:|
| Compiled defaults | 54,444 | 62,020 | 13 | 57,064 | 65,088 | 1 |
| Checked scalars | 965,372 | 1,062,188 | 653 | 57,064 | 65,120 | 1 |
| Checked record | 967,940 | 1,065,388 | 654 | 57,064 | 65,104 | 1 |
| Typed entry | 56,684 | 64,364 | 12 | 59,248 | 67,288 | 2 |
| Typed entry and Channel | 61,344 | 69,264 | 13 | 63,388 | 72,824 | 2 |
| Same live entry, sender checks scalars | 61,344 | 69,264 | 13 | 972,052 | 1,070,364 | 652 |

The last two rows use **the same child binary**. The two binaries in
the last row sum to 1,139,628 bytes. The scalar reader reaches 639
`sys.compiler` functions, the record reader 640 and the checking sender
639. No display needs `std.fs`. Neither typed display nor the defaults
reach the compiler. The parent binds just its child. The child's
requirements list has no program or binary edges.

## Time and memory

M4 Pro Mac mini (Mac16,11), macOS 27.2, 16 KiB host pages. Garden Linux
7.3.3, 4 KiB pages, Virtualization.framework, four vCPUs, 2 GiB, EL0,
no nesting. One VM at a time with an incognito disk. The isolated run
on pbmini2 started and finished with one-minute loads 2.91 and 2.50.
Eleven fresh boots per pair in alternating forward and reverse order,
all 66 complete. Median (min–max), rounded. A single number means no
variation at the reported precision.

| Input | Cold µs | Warm µs per update | Display peak KiB | Parent peak KiB |
|---|---:|---:|---:|---:|
| Compiled defaults | 300 (279–482) | — | 144 | 156 |
| Checked scalars | 1,688 (1,559–2,338) | 131.3 (129.8–134.3) | 2,744 (2,732–2,784) | 156 |
| Checked record | 1,640 (1,518–1,715) | 101.4 (99.5–104.8) | 2,916 (2,848–3,032) | 156 |
| Typed entry | 301 (282–338) | — | 148 | 160 |
| Typed entry and Channel | 299 (292–572) | 6.01 (5.76–6.36) | 276 | 272 |
| Same live entry, sender checks scalars | 1,697 (1,445–1,780) | 140.2 (139.6–141.4) | 276 | 2,756 (2,716–2,824) |

- Cold runs start at the parent's counter sample before preparing the
  argument, Channel or checked input and spawning a fresh program. They
  end at the child's counter sample after validation, before output.
  Both use the VM's architectural counter. Boot, parent startup and
  initial binary selection are outside the interval. The three
  compiler-free ranges overlap.
- Warm numbers are the median of 11 batch means. After one warm-up,
  alternate literal and linked palettes 1,000 times. Local readers
  recheck the whole in-memory document each time. Channel time runs
  from applying the warm-up through applying update 1,000. It measures
  sustained delivery with validation and sender work, including any
  overlap, without per-message acknowledgments. It is not isolated
  one-way latency. The checking sender also validates before sending.
  The fixture sizes are 194/192 bytes for scalars and 266/290 for records.
  The latter use one type, one constant and optionally one helper.
- The private image reads Linux `/proc/<pid>/status` **VmHWM** after
  execution, before killing each task. Each value covers the whole run.
  This is Linux's approximate peak resident set, including shared pages.
  Separate peaks need not coincide. They exclude Bedrock's own memory,
  page tables and untouched reservations. Using `wait4` instead in a
  preliminary run included the pre-exec shared address space. Those
  numbers are excluded.
- A compiled default or fixed argument has no update operation. A change
  to the former requires a build and redeployment. A new argument needs
  a fresh start. No rebuild cost, potential library trimming or marginal
  cost inside an existing editor is estimated here.

## Where type agreement comes from

The [private adapter](../../tools/typed-palette/read.g) runs standalone
`Whole` on one controlled file, capped at 4 KiB. It replaces reporting
only after diagnostics are clear. It never builds or calls a definition
from the document. The pilot's printed type spelling is insufficient.

1. [Scalars](../../tools/typed-palette/scalars.g) require exactly the
   seven names, each a constant with a resolved `types.U32` from
   `instance.field_type` and a `fold.FOLDED` entry. Whole rejects duplicates.
   Match by name and use Home's typed setter. Clock requires
   `OFFSET_MINUTES` of kind `Int`, allows only `HOURS int` as a helper
   and checks −720 through 840. Editing ACCENT in the linked file
   changes both colors. A delivered palette retains no expression.
2. [Records](../../tools/typed-palette/record.g) require a non-generic
   `Palette` record and `PALETTE` whose resolved named type points to
   that declaration. A single `ACCENT u32` helper is allowed. The
   [actual checker](../../src/sys/compiler/instance.g) checks construction,
   field types, duplicates and arithmetic. Its `constant_field` discards
   numeric results. The adapter checks the exact set of seven names and
   resolved primitive kinds, requires seven explicit arguments and
   calls `fold.numeric` again. Match named arguments by key and positional
   arguments through the document's declared field order. Assign each
   number to the matching consumer field. No layout copying or record
   emission. A positional edit that changes the meaning of the input
   cannot be repaired by guessing the author's intent.
3. [Direct delivery](../../tools/typed-palette/delivery.g) uses one
   shared nominal declaration at the statically checked spawn and
   Channel sites. The launcher is responsible for constructing the
   intended value. A typed value cannot prove that someone reviewed it
   or explicitly supplied every field. The display validates its initial
   value and every message. An invalid initial value fails the test
   display. An invalid replacement leaves the current palette untouched.
   On close it shows that state once more and exits the test.

The [counterexamples](../../tools/typed-palette/agreement.g) matter.
G permits omission of a zeroable highlight. An explicit black highlight
and an omitted one are indistinguishable after construction. A 28-byte
palette also decoded with a signed window or a byte window and three
padding bytes. At a direct spawn the compiler rejected a distinct type
with the first fields reversed. Reinterpreting the program identity as a
dynamic target with a signed field failed at spawn, but swapping the two
`u32` fields **succeeded and reversed window and text**. The structural
entry check protects the sequence of types. It cannot establish field
names or semantics. Keep the shared source contract at both ends.

## Editing and the cost of keeping it

The [Source experiment](../../tools/typed-palette/merge.py) branches
twice from the same definitions. Changing ACCENT and DESKTOP merges
cleanly for scalars. Changing ACCENT twice conflicts there. Both pairs
conflict on PALETTE for one record. Anna's TEXT and Ben's WINDOW edits
to `0x777777` each pass alone. As scalars they merge and check, yet
the combined contrast is 1. The record conflicts. Always revalidate the
merged candidate before replacing a usable value. This tests Source
definition merges, independent of Home's text editor.

For a source-size check, count nonblank, noncomment lines including
braces and timing in the supplied G files. The common adapter is 37
lines plus 27 for scalar assembly or 54 for the record. Clock adds 22
in the test only. The reader's wrapper and local loop add 17. Fixed
delivery takes 5 lines in the child and 7 in the sender. Live adds
19 child lines plus the Feed and count declarations, with a 20-line
sender including the two invalid probes. The checking sender uses 13
lines plus the scalar reader and four-line wrapper. All use the same
six-line validator and three-line output where needed. These are
fixture counts, not projected production savings.

The fixed display drops document parsing, lookup, diagnostics, editing,
watching and merging. A launcher with reviewed literals needs none of
them either. A live owner still needs a source of changes and a policy
for invalid values and closure. An editor still needs the original bytes,
references, revision checks and repairs. Existing Clock and Appearance
text readers, writers and compatibility obligations remain. No stored
format or service changes here.

Prefer separate scalar declarations for independent editing if the
document experiment proceeds. Reconsider a record if edits should be
indivisible or field-level merging becomes available and checked fields
can be reused cheaply. Reconsider a local reader if the device itself
must inspect or edit untrusted documents offline, or a measured shared
frontend removes the size and memory cost. For a single immutable
display there is no reason to start a reader cell.

[Reproduce the comparison](../../tools/typed-palette/README.md)

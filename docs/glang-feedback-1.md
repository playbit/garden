# G, used: feedback from the first large program

Status: a report, written once, on 2026-11-11. It says what writing and
reading the app language was like for the agent that built the Platinum
desktop (rsms/garden#89), and what it recommends. It is one agent's
experience of one program: where it gives a number, the number was
counted; where it gives an opinion, it says so. docs/lang.md is the
language, docs/source.md the source graph it is headed for, and
docs/source_plan.md that plan's steps, which the recommendations name.

## 1) What was written

A compositor, a Finder, a toolkit and six applications, in two days, by
one agent that delegated most of the code to about fifteen subagents,
four at a time at most.

| part | files | lines | bytes |
|---|---|---|---|
| the desktop: `src/platinum/` without art, and `src/apps/desktop.g` | 17 | about 5,500 | 230,000 |
| art: six fonts and the icons, as text | 7 | 1,800 | 130,000 |
| applications | 6 | 3,300 | 110,000 |
| `src/wgpu.g`, `src/gpu.g`: Dawn's wire by hand | 2 | 1,000 | 37,000 |

The largest namespace, `platinum.finder`, is 1,751 lines: 97 functions
and 60 globals. The whole tree is 588,000 bytes of text against the
compiler's limit of 1,048,576, and about 720,000 with a person's Mac OS
9 art laid over it.

## 2) What worked

- **Code written by an agent that had never seen the language compiled
  and ran.** A subagent was given docs/lang.md, two files to read and a
  list of pitfalls of ten lines, and returned a thousand lines that
  checked. No memory fault was met in two days: an index out of range
  is a panic with a name, and the few that happened were found in
  minutes.
- **`lang check` is fast enough to stand in front of every write.** The
  whole discipline of four agents in one tree was a script of twenty
  lines: copy the tree, put the candidate file in, check the desktop
  and two applications, install the file only if all three are clean.
  Nothing that did not compile ever reached `src/`.
- **A file is a namespace, a name is found outward.** `look.frame`,
  `wm.part`, `finder.release` read as what they are, and nobody asked
  where a name came from. No imports was never missed.
- **Typed messages with capabilities as fields.** The protocol between
  the desktop and an application is four records in `proto.g`, and
  both sides are checked against them. A client's start and end, a
  page of shared memory, a typed reply channel: each was a record and
  a `send`.
- **Coroutines and `select`** carried the desktop's main loop and a
  coroutine per client without one bug in the concurrency itself; the
  bugs were in what order two channels deliver, which is the design's
  and not the language's.
- **Byte-exact work is possible.** `wgpu.g` writes Dawn's wire commands
  byte for byte, checked against Dawn's own client; `store` and
  `encode` of a `rec` were enough.

## 3) Writing: what cost time

Each of these was met, worked around, and would be met again by the
next program. In the order of what they cost.

1. **No handle in a collection.** A handle is no element of an array
   and no global. The desktop holds a channel and a coroutine for each
   of eight clients, so it has `t1` to `t8`, `r1` to `r8`, `k1` to
   `k8`, two records of eight fields, and one line of 854 characters
   that says `if a == 1 then k1 = go client … else if a == 2 then k2 =
   go client …` eight times. A program for eight clients, or eighty,
   should be a loop. *Recommend:* a table of endpoints that `select`
   waits on and yields the index of, before the compositor's twin
   (docs/m7.md, B0).
2. **A failure that ends the cell.** `memcreate`, `map` and `clone`
   end the cell when `sv` refuses. For a program that does this on
   behalf of another cell that is a way for the other cell to end it,
   and the review found exactly that. *Recommend:* the refusable form
   is the default one writes, `try memcreate n`, as `try send` is.
3. **No bit operators.** A colour's channels are `c / 65536 % 256`; a
   font's row of bits is taken apart by division; flags are tested as
   `f / WIN_GROW % 2 == 1`, a line that hides a bug when `WIN_GROW` is
   not a power of two. *Recommend:* `&`, `|`, `<<`, `>>` on unsigned
   integers, and a test of a bit that reads as one.
4. **No data.** A font is 132 lines of `font.glyph f 65 9
   "........./....##.../…"`: strings of text art that a function reads
   at startup into a table. An icon of 32 by 32 with soft edges is 32
   strings of 256 hex digits. It works, and it means the binary carries
   the art twice, startup parses it, and the source tree's megabyte is
   spent on pictures: the art is a third of the desktop's text.
   *Recommend:* a definition that is bytes, written as hex or included
   from a file beside the namespace's, whose value is an `arr byte`
   the program reads in place; and see section 6 for how the graph
   should show it.
5. **A result that is not wanted has to be named.** `font.text`
   returns the pen's new place; a caller that does not care writes
   `let unused0 = font.text …`. There are 55 of these in the desktop,
   numbered because two in a function may not share a name.
   *Recommend:* a statement may be an expression whose value is
   dropped, or one word that says so.
6. **Words the lexer keeps.** `at`, `in`, `from`, `it`, `select`,
   `default`, `align`, `copy`, `ref` are the first names one reaches
   for in a window system, and the diagnostic for using one is a parse
   error some way off. *Recommend:* the diagnostic names the reserved
   word; docs/lang.md lists them in one place.
7. **A local hides a namespace.** A parameter named `font` makes
   `font.text` a field access on an integer, and a function named
   `draw` in a namespace hides `platinum.draw` for the whole file.
   Every subagent met it once. *Recommend:* the diagnostic says "the
   local `font` hides the namespace `platinum.font`".
8. **State is globals.** A namespace is a singleton: `finder.g` has 60
   globals and its functions take few arguments. It reads well and it
   cannot be instantiated or tested apart. This is an observation, not
   a request: the language's memory model (docs/lang.md 3) is why, and
   the desktop did not suffer for it.
9. **Strings.** No escape for a byte by its number, so MacRoman's high
   half is typed as UTF-8 and mapped by a table; no way to build a
   string but byte by byte into a `bound`. Formatting a number into a
   label is a function every application wrote again.
   *Recommend:* `\xNN`, and one formatter in the prelude.

The compositor in particular lacked parts of the runtime: the Input's
events, the Display's ops, the wall clock, a capability whose presence
depends on the message's kind. Those are listed with their reasons in
docs/lang_proposals.md and not again here.

## 4) Reading: where an agent's time goes

Writing was cheap. Reading was the cost, and it will be the cost of
every later change, since a change begins by finding out what is there.

**How code was read.** By `grep -n "^fn name" -A30 file`, again and
again. To follow one press of the button: `shell.press`, then
`finder.press`, then `wm.part`, then `look.part`, four files and four
reads of thirty lines of which ten mattered. To change a recipe in
`look.g`: the callers, by grep across the tree. To learn what a
namespace offers: the whole file, or a grep for `^fn` that shows names
without their comments.

`lang fmt src <name>` prints one definition, and the agent did not use
it once in two days: the reflex is the file, and nothing in the loop
pointed at the name. That is the first finding: **the tool has to be
where the agent already is**, in AGENTS.md's first lines about the
language and in the MCP server's instructions, with the output an agent
wants.

**What an agent wants to ask**, in the order of how often, and what
docs/source.md 6 has for it:

| the question | today | recommended |
|---|---|---|
| what is in this namespace? | read the file | `list`: a line a definition, its kind, its signature and the first sentence of its comment. `platinum.finder` is then 160 lines, not 1,751. |
| show me this function | grep with a guess at its length | `show name`: the definition and its comment, exactly. |
| show me what I need to change it | four greps | `show name` with what it reaches to a depth: the definition, then the signatures and comments of what it calls, and the bodies of those within one step when asked. The compiler has the reach already, for the code hash. |
| who calls this? | grep, with false hits in comments and other namespaces' locals | `find` of the references to a name, resolved, a line each with the caller's name. |
| what did this change touch? | `git diff` of files | `diff` by name: the definitions that differ, which is what a review is of. |
| does it still check? | a copy of the tree and `lang check` | `put` and `check` in a session: section 5. |

Three more things that would have saved reading:

- **A signature should say what a function changes.** With state in
  globals, `fn setpattern g bool` tells nothing of what it touches. The
  compiler knows which globals a function reads and writes, itself and
  through what it calls. `list` and `show` could print them: `writes
  finder.pattern, finder.grey`. For an agent that is most of what a
  comment is for, and it cannot go stale.
- **The order of a file.** Until #93 a file was sorted by name, which
  put `scrollbar` far from `scrollarrow`'s only caller and detached
  comments from what they introduced; every subagent was warned never
  to edit by position. #93 keeps the author's order, which is right.
  Headings as free comments are then the table of contents `list`
  should print.
- **Long lines.** The formatter writes an `if … else if …` chain of
  eight arms on one line of 854 characters. A model reads it; a diff
  of it is useless, and an edit of one arm replaces all eight.
  *Recommend:* the formatter breaks a chain an arm a line.

## 5) Several agents, one tree: the graph is the answer

The most expensive part of the two days was not the language. It was
four agents editing `finder.g` and `shell.g` at once.

What was done: each agent owned files; in a file it did not own it made
"small exact edits"; anything larger was edited in a private copy and
installed whole by the script of section 2, under a lock that also
serialised the builds. What went wrong: a whole-file install can undo
an edit another agent made seconds before, and one agent reported
having done exactly such an install with fingers crossed; the old
formatter's sort moved text under an edit; and a branch that two
sessions pushed to needed one's commit reapplied by hand over the
other's.

Every one of those is a property of files. The agents were not editing
the same definitions. They were editing different definitions that
live in the same file. docs/source.md already has what they needed:

- **A session an agent** (source.md 4): an agent's uncommitted work is
  a base commit and a working root. Four agents are four sessions.
  Nothing is shared until a commit.
- **`put` that refuses what does not parse, `check` on the session,
  `commit` refused unless it checks** (source.md 6): this is the
  install script, as the store's own operation.
- **Merge over names** (source.md 5, L4): two agents that changed
  different definitions of one namespace merge without a word. Two
  that changed the same one get a conflict that names it, with three
  texts. That would have turned every near miss of the trial into
  either nothing or a named question.

*Recommend:* L3 and L4 before the next program of this size, and the
graph's operations on the Mac (`lang` over a store in a file) offered
through the MCP server from L3 on, without waiting for the source cell
of G1. The Mac's file tree would then be an export an agent does not
edit.

Two things the trial needed that source.md does not yet say:

- **Definitions that are local and never sync.** The desktop's exact
  fonts and icons come from a person's own Mac OS 9 disk and may not
  enter the repository. They were built as generated namespaces under
  `_build/`, laid over `src/` by a rule of the Makefile that copies the
  tree. In the graph's words that is a session that is never committed
  and that builds are made from: a working root over a base. source.md
  should say that a build may name a session, and that a session can
  be kept for good, so that private art, a person's settings or an
  experiment are a root beside main and not a second mechanism.
- **Where a test's script lives.** Each application has a script of
  input beside its source, `src/apps/<name>.input`. It is not a
  definition, the graph has no kind for it, and a change of the menus'
  geometry broke all five silently. Either a script is a definition (a
  constant of bytes, with section 3's data), named by the program it
  tests, or the mirror of source.md 7 says what becomes of files that
  are not namespaces.

## 6) Art and other bulk in the source

The desktop's art is 130,000 bytes of text in seven namespaces, 133,000
more for one icon file when the art is the real one with soft edges.
Three costs:

- **Reading.** An agent that opens `platinum.icons` to find a name
  reads a thousand lines of dots. `show` of a definition that is data
  should print its type, its size and a hash, and the bytes only when
  asked.
- **The tree's limit.** The compiler reads the whole tree for every
  program, a megabyte at most. The trial is at 56 per cent of it with
  one desktop. The graph removes the reason for the limit: a program
  is its root and what the root reaches, and the reach is known
  without reading the rest. Until then the limit is the first thing
  the next large program meets.
- **Hashes.** A picture changed changes the text hash of its drawing
  function and the code hash of everything that reaches it, the whole
  desktop. Data as a definition of its own, reached by its hash,
  keeps a change of art out of the code's identity, which the binary
  cache (source.md 9) then does not rebuild for.

## 7) Recommendations, in order

What to do first, by what the next program of this size would gain. The
last column is where the plan already has it.

| | what | gain | where |
|---|---|---|---|
| 1 | `list`, `show` with reach, `find` of references, as commands of `lang` on `src/` now, and in AGENTS.md and the MCP instructions as the way to read | most of an agent's reading | built: docs/lang.md 2, "Reading" |
| 2 | Sessions, `put`, `check`, `commit` and merge over names, on the Mac | several agents in one tree without locks or lost edits | L3, L4 |
| 3 | Handles in a collection that `select` waits on | a compositor or a server is a loop | docs/lang_proposals.md 4 |
| 4 | `try memcreate`, `try map`, `try clone` | a cell cannot be ended through another's requests | the pool-share work |
| 5 | Data as a definition; `show` elides it | art out of reading, out of the megabyte and out of the code hash | new |
| 6 | Bit operators | a third of the arithmetic in `art.g`, `font.g`, `look.g` goes | lang.md |
| 7 | The effects of a function, printed: the globals it reads and writes | a signature that tells what a call does | new |
| 8 | A dropped result without a name; the formatter breaks a chain of arms; diagnostics that name a reserved word and a hidden namespace | small, every day | lang.md, `lang/` |
| 9 | A session that builds and never commits; a home for test scripts | no second mechanism beside the graph | source.md 4, 7 |

Not recommended: classes or instances for namespaces' state (section 3,
item 8), and anything that makes a file more than a namespace. The
namespace as the unit, one name one thing, was the part of the language
that an agent's reading leaned on hardest, and it held.

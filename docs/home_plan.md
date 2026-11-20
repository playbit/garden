# Garden Home: the plan

[docs/home.md](home.md) is the design. This file is the order of work
and what each step must show before the next starts. A step is done when
its acceptance was run and the result is in the pull request. The file
goes when the last step has landed.

The order follows one rule: the UI on real data first, an agent
answering threads last.

```mermaid
flowchart LR
  H1["H1 ground:<br/>scene's rest, font, icons"] --> H2["H2 the kit"]
  H2 --> H3["H3 screens<br/>over sample data"]
  H4["H4 Home's reach:<br/>init, gateway, bindings"] --> H5["H5 real data"]
  H3 --> H5
  H5 --> H6["H6 threads"]
  H6 --> H7["H7 an agent"]
  H5 --> H8["H8 the shipped root,<br/>documents, review"]
```

H4 touches only C and the bindings, so it is built beside H1 to H3.

## H1) The ground

- `scene` (src/scene.g) gains what a client of more than rects needs:
  the GROUP and IMAGE kinds, the SCROLL and ANIMATE flags, NODE_DELETE,
  the SCROLLED message, the IMAGE resource, and a `put` that reports a
  full ring where it now panics.
- `tools/ui-assets/`: a tool run by hand on the Mac that draws
  Departure Mono's glyphs 32 to 126 at 11 units into one-bit cells and
  the design's icons into 16-unit cells, and writes both as source,
  `src/ui/font.g` and `src/ui/icons.g`. The font's licence (OFL) is
  beside the tool. Neither the font file nor the tool is a build
  dependency: what `make` reads is the source the tool wrote.

Acceptance: a client that sends the font and the icon atlas and puts a
line of text and every icon; `garden shot` shows them.

## H2) The kit

`ui` (src/ui.g and src/ui/): the description (`frame`, `open`, `close`,
`text`, `para`, `icon`, `rule`), sizes (a number, `HUG`, `FILL`),
layout, reconciliation into scene nodes, input (`press`, scroll boxes,
`field` with a caret), keys to characters, and resize. docs/home.md 5
is its specification.

Acceptance, by `tests.uidemo` and a script of input:

1. A sidebar of rows with icons, a column that scrolls, wrapped text
   and a field are drawn as described; `garden shot` is in the pull
   request.
2. A click selects a row and only the nodes that changed are sent (the
   count is printed).
3. Text typed into the field appears, backspace removes, the arrow keys
   move the caret.
4. The window resized lays out anew.
5. A description of 2,000 elements is laid out and reconciled within a
   frame's time; the numbers go in docs/measurements/.

## H3) The screens, over sample data

`apps.home` (src/apps/home.g and src/apps/home/): state, the sidebar,
the thread's page, the node's page with its panel, the cell's page, the
thread panel with its menu and composer. The data comes from
`apps.home.sample`, shaped as the real answers will be, so that H5
replaces one namespace.

Acceptance: each frame of the Figma section "Main" has its screen, and a
script of clicks walks them: select a cell, select Source, walk the
columns to a function, open the threads' menu, pick a thread, type in
the composer. A screenshot of each is in the pull request.

## H4) Home's reach

- init gives the home a Channel to its gateway. The home's boot
  endpoint becomes init's boot Channel, which carries that end and the
  compositor's (docs/home.md 6).
- `home=<cell>` names the home on a test run's line.
- The gateway serves on that Channel the records it serves the agent
  port: the inspector's, `src`'s, start and stop.
- `gateway` (src/gateway.g): the requests and answers in the language.
  `ui.windowon`: the kit's window on a Channel the program was handed.

High blast radius: it changes what a cell may touch, and adds a word
to sv's tables. Decided (home.md 9, decision 7); the pull request links
the lines.

Acceptance: `tests.reach`, started as the home, prints the instance's
cells and the entries of a namespace of the graph; the same binary as
an ordinary client has no such Channel; `tests/hello` before and after.

## H5) Real data

Instances lists this instance's cells from the inspector; the cell's
page shows a cell's state and capabilities, and Stop works; the columns
and the node's page read the source graph; Refers to and Referred to by
come from `show` and `find`. What the design shows and the system does
not answer yet is left out, not faked (docs/home.md 7).

Acceptance: with `src/` imported into the instance's graph, Home shows
`apps.home.main`'s own text; stopping a test cell from Home removes its
row.

## H6) Threads

Home's store of threads (persistent roots): each a name, a summary, a
state and its messages; the ref it names is its number's, `thread-<n>`.
The panel shows the current thread; the menu lists them; the composer
adds a message and, on `main`, starts a thread. The thread's page lists
its changes from `diff` and Merge calls `merge`. Home answers the
gateway's thread requests from the store.

Acceptance: a thread made, written to, found again after a reboot; a
ref committed by hand under a thread's name shows as its changes, and
Merge lands them.

## H7) An agent

The gateway relays four requests from the agent port to Home: list the
threads, read a thread's messages from a cursor, append a message, and
set a thread's name or summary (docs/m6.md 3). `garden thread` and
`garden mcp` offer them. A runner on the Mac, `tools/home-agent.sh`,
hands a thread with a waiting message to Claude Code with `garden mcp`
attached, and the agent answers in the thread.

Acceptance: a message typed in Home is answered; an answer that changes
source lands on the thread's ref and shows as its changes.

## H8) Shipping it

`apps.home` is the home of the root `host/macos/package.sh` makes. The
documents take what the steps shipped (AGENTS.md's layout and recipes,
docs/vzrun.md 9). The independent review runs on the pull request.

## State

| step | state |
|---|---|
| H1 | done: `scene`'s rest, `ui.font`, `ui.icons`, `tools/ui-assets/`; `tests.uiassets` draws every glyph and icon |
| H2 | done: `src/ui.g`, `tests.uidemo` with `tests/uidemo.input`; the five points met, the fourth with a window resized from 1280 by 832 to 900 by 640 (117 records, the paragraph wrapped anew); numbers in docs/measurements/home-kit.md |
| H3 | done: `src/apps/home.g` and `src/apps/home/`; the eight screens of the design over `apps.home.sample`, walked by `tests/home.input`; seen at 1280 by 800 and at 1512 by 918, the largest window this Mac's screen holds, so the layout at 1600 and wider is not yet seen |
| H4 | done: `tests.reach` as the home of a test line and of a staged root lists six cells, a namespace and a definition; as a client it has no Channel; hello 29116 ns a round trip (28954 before) |
| H5 | done: `src/apps/home/real.g` asks the gateway; with `src/` in the graph the columns walk from the root to `apps.home.main` and show its text and its hashes in base58; Instances lists the instance's six cells, a cell's page its capabilities; a loaded `tests/wait` appears and Stop removes it; an empty graph is said; `tests/home-live.input` walks it. With no gateway Home shows the sample |
| H6 | done: four persistent roots, committed after every change; a thread typed on `main`, written to, found again after a halt and a boot on the same store, `main` and `stable` not doubled; `garden thread list`, `say`, `name` and `summary` against Home, the panel and the header following; a ref committed by hand shown as the thread's change with its dots, Merge landing it on `main`, Promote, and a conflict's note; the store filled until a message was refused with its line and nothing lost |
| H7 | done: `garden thread`, the `garden_thread` tools and the gateway's relay; `tools/home-agent.sh` against Home on a store whose graph holds `src/`: a message typed in the composer made a thread, Claude Code read it through `garden mcp`, replaced `tests.counter.main` on `thread-2`, committed, answered and named the thread; the page listed the change and Merge landed it |
| H8 | `host/macos/package.sh` makes the app with this Home as its root's home and the SDK builds it byte for byte; the review ran in areas, its findings and what became of each in the pull request |

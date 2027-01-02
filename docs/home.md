# Garden Home

Garden Home ships in Garden.app and opens with `./run.sh`. Sections 1
and 2 describe the design. Section 7 identifies what the running Home
can show and which parts still need support from the system.

[Home v2, light desktop](https://www.figma.com/design/fFUjUyn65ieLMV8763Wo3E/Garden?node-id=100-120609)
provides the desktop and controls. Installed Home opens **My Garden**.
The outline selects what the right pane shows. Open another browser to
keep two selections in view. Applications have their own windows.

## 1) What Home is

Garden Home is what is on screen when nothing else is: the place where a
person sees what their Garden holds and runs, and asks for changes to it.
The default root gives `sys.home` the display, input and GPU channel.
Home draws its own retained nodes and remote clients through one scene host.
A desktop of someone's own or a full-screen game can hold the same grants.
Ctrl-Alt-Space is reserved to flip the display between Home and the cell
that last had it (not built here: it belongs under every display holder).

**+ → Project Tools** opens the three-pane developer window on demand.
The standalone checkout without Personal opens this window as Home.

The [browser](#opening-work-and-programs) already shows files, Sources
and Running Cells. The target is [one tree I can arrange](spaces.md#one-tree-to-browse).
I can put a project beside its documents and a machine running it.
Switching program revisions leaves my documents in place. An instance
shows its live cell tree where inspection is allowed.

Start with the [clock](#editing-settings). As ordinary entries and
owner-supplied views take over, retire the
[browser's special ID ranges](../src/sys/home/files.g) and
the [fixed list of ref names](../src/sys/home/sources.g). Keep each
window's independent selection and history.

For a [versioned project](source_plan.md#versioned-project-directories),
let me open the same namespace as text or as definitions. Back returns
to the revision I visited. Customize starts an independent branch from
that revision. Explain which other files a structural edit will change.
Keep a plain file save available when the source is incomplete. Show
changed bindings in the diff even where the caller's text is unchanged.

In [one Garden across many instances](machines_plan.md#one-garden-across-many-instances),
two VMs on one Mac and three hosted instances give every connected Home
the same five rows under Instances. Each window keeps its own selection.
Today's list shows live account presence. A silent peer
can remain listed until its connection times out. Once Home loses its own
connection it shows **Local (offline)**, withdraws remote rows and clears
any remote selection. A fresh account snapshot repopulates the list.
Remote rows have no cell tree or controls.

In the [proposed first run](spaces.md#from-a-new-machine-to-a-working-garden),
**Create a new Garden** offers the editable name **Garden**. I can accept
it immediately and rename it later without changing any links. **Open my
existing Garden** helps me find and enroll with a Garden I already have.
**Join someone nearby** lets me join a session without enrolling.

In the [Spaces proposal](spaces.md), I can keep a named machine in
my index while it is offline. Its record, a live boot and my permission
to inspect that boot are separate. I can also invite someone nearby
to a drawing without adding them to my index or sharing my files.

```mermaid
flowchart TB
  subgraph window["Project Tools"]
    T["top bar<br/>toggles · back, forward · where the main area is · the current thread, its menu"]
    subgraph row[" "]
      direction LR
      S["sidebar<br/>Source: main, stable, threads<br/>Data<br/>Instances: running instances, cells"]
      M["main area<br/>the browser and a page, or a cell's page"]
      P["thread panel<br/>conversation<br/>composer"]
    end
  end
  S -- "selects" --> M
  T -- "current thread" --> M
  T -- "current thread" --> P
```

### Editing settings

**M12–13.** The [Settings page](../src/sys/home/settings.g) in My Garden
edits the clock's document and Home's colors.
Network shows examples, Storage reports on the volume and Account opens
sign-in. Keep these distinctions visible. The sidebar toggle belongs
to one window.

1. **Clock.** The Skyview offset is saved in a small
   [document](spaces.md#settings-as-documents), described
   [below](#the-clock-document). Only the presentation changes. Skyview
   schedules the next visible minute independently of file changes.
   A successful save survives restart. On failure the page keeps the
   draft and says that it has not been saved.
   The built-in default is UTC when no document has been chosen.
2. **Another editor.** Edit the same file outside the Settings page.
   [Observe the revision](file_system.md#waiting-for-a-change)
   and reopen it. Each reader validates the whole document before
   switching. On malformed data keep the last usable value, or the
   built-in default at startup. Show the error and allow repair. Never
   rewrite unrecognized bytes on read. Reset is an explicit edit.
3. **Appearance.** Try colors in a preview, then apply a complete
   palette to Home in one save. Another desktop keeps its own choice. The
   [document](#the-appearance-document) is Home's alone. Applications
   choose their own colors and the scene protocol has none.

```mermaid
flowchart LR
  A["Home's clock controls"] -->|"Save against revision 12"| F["Clock file"]
  B["Another editor"] -->|"Save against revision 13"| F
  F -->|"Revision changed"| H["Home reopens and validates"]
  H -->|"Valid offset"| C["Skyview clock"]
  H -->|"Invalid data"| E["Keep prior offset and show error"]
```

Verify two readers, a stale save, a malformed replacement and repair,
restart of Home and a cold boot. Keep a second Home on a different
file throughout. The document owns the saved preference. Retire
session-only preference storage and special navigation IDs for pages
that become ordinary files. Keep unsaved previews local.

#### Trying G constants in Home

Keep the Clock, Appearance and theme documents below. The
[Home trial](measurements/home-constants.md) added 1,343,232 bytes across
Home and its checker and could retire neither format. Pressing **+15 m**
should still change one number without asking how to rewrite an expression.

For [program preferences](source_plan.md#editing-a-constant-in-one-file),
let a control and **View Source** edit the same personal definition.
A theme author can also express relationships in an ordinary G project.

```text
const ACCENT u32 = 0x2F6FD0
const HIGHLIGHT u32 = ACCENT
```

Changing `ACCENT` changes both colors. An authoring tool can produce
a complete Appearance document for the existing preview. Check each
color fits 24 bits. **Use on This Desktop** copies the reviewed values
including defaults. It keeps working if the project disappears.

Validate the combined result even after a clean [merge](source_plan.md#branches-and-checkpoints).
From window `0x1E1E1E` and text `0xF0F0F0`, Anna changes text to
`0x777777` and Ben changes the window to that same gray. Both edits
pass alone. Together they check as G but give contrast 1. Keep the
last usable palette and show the candidate for repair.

#### Home's documents

One [coroutine in Home](../src/sys/home/document.g) keeps the desktop's
Clock document, its Appearance document and the theme on screen. It
serves one request at a time. Between requests it holds a read-only
session for each file with a wait already asked for, and receives the
replies beside the next request. A held wait uses no data stacks, so
following three files costs no more than following one.

```mermaid
sequenceDiagram
    participant P as Date & Time page
    participant K as Home's document coroutine
    participant F as Filesystem
    K->>F: wait for Clock to change
    P->>K: save UTC-08:00, made from edition 3
    K->>F: give back the waiting session
    K->>F: replace the revision last read
    F-->>K: saved
    K-->>P: edition 4
    K->>F: wait for the new revision
```

Each document has its own text, revision and turn numbers. Home keeps
which file each one is, or the request of a creation whose receipt it has
yet to read, in one persistent table under the [storage
contract](store.md). Each document used to have a cell with a store of
its own. The first time a document is opened, Home starts a small program
to read that choice, then uses its own table.

This gives up three things a cell provided:

- A fault in this code ends Home, which init starts again. So does a
  commit that fails, as when the store is full. Home already commits at
  every start.
- Making a document, opening another theme and each document's first
  opening commit in Home's cell, which stops its loop. A new document's first save stopped it for 10 to 18 ms.
- The three documents wait for each other's requests.

It did not widen access: each cell already held all of Personal.

Its coroutine holds a data stack only for [each value it
has](stacks.md#5-which-stack-a-value-takes). [Measurements](measurements/home-documents.md)

#### The Clock document

A Clock document is a text file of at most 2,048 bytes with one setting:

```text
# Los Angeles in winter
offset_minutes = -480
```

`offset_minutes` is a whole number from −720 (UTC−12) to 840 (UTC+14),
with an optional sign. Spaces and tabs around the name and the number
are ignored. So are blank lines and lines starting with `#`. Lines end
with LF. A document that says anything else, repeats the setting or
omits it is refused whole. Saved documents keep this meaning.

Home remembers the document by its file identity in its persistent
state. Only [the clock](../src/sys/home/clock.g) knows what the text
means. The first change creates
`Settings/Clock` in Personal, or the next free name up to `Clock 9`.
After that the file can be renamed or moved. A second desktop
chooses its own document.

- **Another editor's save** shows as soon as it lands. Home waits on the
  revision it read with a read-only session, and gives that session back
  before it saves. After a failed read, or when no session is free, Home
  looks again every two seconds. **Edit as Text** opens the document in
  the [text editor](../src/sys/text_editor.g). Its two sessions start at
  this file, so the rest of Personal is out of reach. With an llm cell,
  Home also gives the editor a clone of its Channel to the model, for
  [rewriting a passage](running.md#rewriting-a-passage-with-the-model).
- **Saving** replaces the revision last read, and only the number in it.
  Notes and spacing stay as they were.
- **A conflicting save** changes nothing. Home reads the newer document,
  shows its offset and keeps the draft to save or discard. A draft is
  only saved over a text it was not made from once the person has been
  told of that text. If only the name changed, it is saved without asking.
- **A malformed document** leaves the last valid offset showing, or UTC
  at startup. **Replace With** writes a new document over it. Reading
  never writes.
- **A removed document** leaves the last offset showing, or UTC after a
  restart, until the person creates a new one. **Create New With** also
  leaves a document that cannot be opened and starts another.
- **An interrupted save** leaves the old document or the new one. The
  request is kept before a new file is created. After a restart its
  [receipt](file_system.md#publication) finds the file.

#### The Appearance document

An Appearance document gives any of Home's seven colors, each in Display
P3. One it leaves out is the built-in color:

```text
# Evening
window = #1E1E1E
text = #F0F0F0
accent = #2F6FD0
desktop = #101418
title = #C8CDD2
sky = #26323C
highlight = #00C8FF
```

Everything else follows the rules above: notes, blank lines, the size, a
stale save, a malformed document and an interrupted one. [Every other
color](../src/sys/home/look.g) Home draws derives from these.

- **This desktop** is the desktop's own document, `Settings/Appearance`
  until it is moved. Home draws itself with the last one it could use.
- **A theme** is any such document in the folder `Appearances`. No desktop
  follows a theme. **Use on This Desktop** copies its colors into the
  desktop's own document, so later edits to the theme stay out of it.
- **Duplicate** names a copy of the colors on screen, tried ones included,
  and opens it.
- **Trying a color** changes only the preview. **Save** writes just the
  colors that were changed. When someone else changed other colors first,
  saving again keeps both. Pasted colors are saved whole, as a theme's
  are when a desktop uses it. A theme with unsaved colors stays open until
  they are saved or discarded.
- **Colors that cannot be read** are never applied: text needs a contrast
  of 3 with windows, and window titles 2 with the desktop. Otherwise the
  page to change them back would be lost. A theme can still hold them.
  When the desktop's own document says such colors, perhaps after two
  people's changes were merged, the page shows them to be changed and
  Home keeps the last ones it could use.

To share a theme, press **Copy Colors** and send the text. The other
person can read it, pastes it into the color field to try it, then saves
it or duplicates it. Their copy is theirs. The page lists 16 themes. While
it is open it follows the theme opened last with a filesystem session of
its own. **Refresh** lists the folder again after another program added
one.

## 2) The window

Home [manages windows](scene.md#who-manages-windows) in G. Each window
occupies a slot on a horizontal [rail](../src/sys/home/rail.g). Its
content fills the available height. Drag its caption to move it, or
drag the grip on its right to resize it. Double-click that grip to fill
the rail's visible width, then double-click again to restore the previous
width. The window keeps its slot. The active window has close and fullscreen
controls above it.
Click its caption for commands, including browser navigation, or **+**
to open a window, switch windows or sign in. An empty rail still has **+**.

**Option-Space** opens Skyview, a live map of the spaces. On the Pi,
swipe up with four fingers to open it, even from fullscreen. Swipe
down with four fingers to return to the active window. Drag the
number or names on the left to move a whole rail or fullscreen space.
Click **+** or drop a window on it to start a rail. Drag a window
within a rail or onto another rail. Drop between spaces for fullscreen.
Drag a fullscreen window onto any rail to restore its width. Use the
arrows to select a window and Return to enter it. Escape cancels an
unfinished drag and returns to the previous view. See
[rail controls](running.md#try-the-home-rail).

Skyview shows the time in its lower left corner and includes the date
when space permits. Change the clock's display offset in
**My Garden → Settings → Date & Time**.

Closing an ordinary client hides its presentation. **Show Window** in
the inspector or the **+** menu brings it back. Terminate is a separate
inspector action. A named drawing follows its program's save and close
protocol.

```mermaid
flowchart LR
  List["Cells snapshot"] -->|"slot and incarnation"| Rail["Home window order and widths"]
  Rail -->|"drop Sketch between spaces in Skyview"| Space["Fullscreen Sketch"]
  Space -->|"drop between two windows"| Rail
  Rail -->|"frame and client rectangle"| Scene["Scene host"]
  Scene -->|"pointer in canvas"| Sketch
  Scene -->|"client pressed on local display"| Rail
  Rail -->|"active client"| Keys["Keyboard focus request"]
```

The scene host hit-tests, captures drags and routes events. Home
discards a stale window when a slot is reused. Only the local display
owner reports a press inside a client back to Home.

A 34-unit toolbar spans the three panes of Project Tools.
The sidebar takes a fifth of the width, bounded to 212–272 units,
and the conversation 280–320 units plus a divider. Each collapses
by its toggle, giving its space to the middle. A side the window has no room for
beside 272 of main area, a column of the browser, is not shown: the
sidebar goes first, and the panel only once the sidebar is gone, and a
toggle does nothing while the window has no room for its side. While
the panel is not shown the keys are the browser's; a character typed
brings back a panel its toggle collapsed, and is dropped where the
window has no room for one. All text is the kit's one font (section 5):
the compositor draws no other face.

- **The top bar**, left to right: the sidebar's toggle, an upright
  rectangle outlined in black and filled while the sidebar is
  collapsed; the Garden's name; back and forward, at the right end of
  the sidebar's width or after the toggle while it is collapsed; the
  breadcrumb, from the main area's left edge, of where the main area
  is: the current thread's name and the namespaces and the node, or a
  cell's instance and label and its id dim, or Data, Instances or an
  instance; the thread slot, from the panel's left edge, the current
  thread's icon and name, which opens the menu of threads under it
  and is drawn as its head while it is open; and the panel's toggle. While
  the panel is collapsed the slot sits before the toggle and brings
  the panel back with the menu open.
- **History.** Home remembers the places the main area showed, 64 of
  them: the thread and, in Source, the node by its full name, a cell,
  Data, Instances, an instance. A press, a link or the thread menu adds
  one, the arrow keys moving in a row replace the one they added, and a
  new place after going back drops what was forward. Back and forward
  walk the list. A missing node opens the thread's page. A cell page
  keeps its incarnation and can show its retained output after exit. An arrow with nowhere to go is left out.
- **The sidebar**, rows 24 high, a level indented 24, the selected row
  grey. Source has a dot when an open thread has changes that have not
  landed; its chevron opens the list of `main`, `stable`, the open
  threads (each with the dot when it has changes) and Concluded Threads
  with their count. A thread pressed is made current and its page
  shown. While the main area shows Source or a node, the selected row
  is the current thread's in that list, or Source's while the list is
  closed. Data is
  a row. Instances opens into running instances, each into its cells. A cell
  that holds the display has the filled display icon, a paused one the
  filled circle, and a cell carries at its right the name of what it
  follows when that is not `main`.
- **The main area** shows what is selected:
  - Source or a node: one white card. Its top 240 is the **browser**,
    columns 272 wide that browse as Finder's column view does, by the
    pointer and by the arrow keys (section 5), in a row that scrolls
    across them and keeps its end in view as a column is added, each
    column scrolling down its own rows. The first column is the
    threads: `main`, `stable`, the open threads, Concluded Threads, and
    New thread, which makes `main` current and gives the composer the
    keys. With Concluded Threads selected the second column lists the
    landed and the discarded threads. After the threads come the
    namespaces from the root, at where the current thread is read, a
    column for every level of the path to what is selected and for the
    namespace selected. A namespace with a function `main` is a
    program, something that runs, and has the cell's icon, a circle, in
    place of the folder, wherever a namespace is listed. A row on the
    path is grey and the deepest selected black; with no node selected
    that is the thread's row. A changed node carries a dot.
  - Under the browser, with no node selected, the **thread's page**:
    its summary, where it came from, whether it checks, its changes as
    links, Merge and Discard, and the cells that run it; for `main` the
    log of the threads that landed, and Promote to stable.
  - A node selected: the **node's page**. A band with its comment as
    prose, then a definition's text, the names in it links (a name as
    written, with its namespaces, is a link when it is the end of
    exactly one of the definitions it refers to), laid out by
    lang's formatter for the columns the page has, as many as it holds
    letters of the alphabet's average width, and asked for again
    when that number changes (`show` at a width, docs/lang.md 2,
    "Reading"); a line still longer than the page, as text in a
    proportional face can be, goes on in rows under it, indented 24
    units past its own indent and broken at a space; a namespace
    lists its definitions in their order. Comments and code use a 16dp
    line height. An **inspector** 320 wide at its right, or under it
    where the main area is narrower than 640,
    gives the node's identity (source hash, and program hash for a
    function) and its edges, Refers to and Referred to by, and for a
    program and its `main` the cells that run it, each with Stop, and
    Run (section 7).
  - Selecting a cell opens its **inspector** across the main area.
    **Show Window** is available for an app with a scene. A paused
    client's window stays in place, dimmed and without input.
    Its toolbar, 40 high, says the cell's state at its left,
    Running, or Paused on yellow, or Pausing..., Resuming... or
    Terminating... while that is asked, and has icon buttons at its
    right, the name of the one under the pointer dim beside them: Show
    Source, which selects the node of the cell's program at the thread
    it was built at, and Pause, for a running cell; Terminate, Show
    Source and Resume for a paused one. A role of the root, which init
    neither pauses nor stops, has Show Source alone: the compositor,
    init and the replicator, which the cells' record names, Home
    itself, and the gateway, the source cell and the GPU's cell where
    their names say so: the labels a root starts them under, and the
    source cell's in every run. In a test run, whose gateway and GPU
    cell are named by their binaries as any cell is, those two show
    the buttons until init refuses one, and the card then says "gateway
    is part of Garden itself and stops only with the instance." A
    terminated cell's page goes back to the place
    before it. Under the toolbar the cell's id and label; the memory
    its program holds, every kind a share of memory counts and not
    pages alone, as "51 of 220 MiB held" over a bar whose whole is the
    share's limit and whose filled part is what it holds, read when the
    page opens; a cell spawned under another shows that one's share and
    says whose ("held by CID 3"), since the share is the program's and
    not the cell's; and its capabilities. Below them, Log shows the latest output
    with UTC timestamps. The selected page refreshes while the cell runs.
    After a natural exit or a fault it keeps the output and shows the outcome.
    The trash button clears the current view.
  - The first cell list opens each existing client. New clients also
    open when started from Run, an agent or `garden load`. In the
    Drawings workspace an arriving client leaves browser selections
    alone. Standalone Home selects its inspector.
- **The thread panel** stays at the window's right. The
  thread slot of the top bar opens the menu, a list under the slot and
  over the panel (`std.ui.menu`): the open threads, the current one
  checked and one with changes dotted, then Review changes, which
  shows the current thread's page; `main`, `stable`, New thread and
  the archived threads are the browser's. A press outside the menu or
  Escape closes it, and so does the panel when it hides. In the panel is the thread's conversation, a person's messages
  at the right and an agent's at the left, notes between them in grey,
  and at the foot the composer. What is selected on the left rides on
  the next message as context, shown as a chip in the composer. The
  panel stays whatever is selected.

Every hash and id a person sees is base58 (alphabet
`123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz`). Share,
Run by hash and Add by hash show the complete source hash. Compact labels elsewhere show
six characters and an ellipsis. Copying a hash gives its full spelling.

## 3) Threads

### Daily work in a project

**Design for M14, D0.** I open Garden in the morning. Yesterday's project
opens where I left it. Two changes are in progress. One needs my answer.
I can read the question, see the proposed change and try it in a window
before I decide. I can also open a file and edit it myself.

Start with the project window. Keep **New conversation**, recent work,
files and changes together. Give the work itself most of the window.
Show a short title, what changed and the next decision, with questions
and reviews first. A person can open the whole exchange, activity,
test output or history when needed. Keep Source, running Cells and
worker management out of the ordinary path. Reuse Home's existing views
and browser navigation. Try this with a person before splitting Home into
more programs or adding another dashboard.

Suppose I point at a wrapped line and ask “Why does this word move down
when I add a space?” We can discuss it without starting a build. When I
ask for a fix, Home offers to work on a branch of the project I have open.

```mermaid
flowchart LR
    Q["Conversation and selected detail"] -->|start a change| B["Working branch"]
    B -->|save| R["Revision with the wrapping fix"]
    R -->|run| T["Test result for this revision"]
    R -->|try| W["Separate preview window"]
    R -->|compare with Main| V["Review in Garden"]
    T --> V
    V -->|person accepts the reviewed result| M["Project Main"]
```

- **New conversation** can create and name the branch for me. Let me
  choose an existing branch or work without an agent. Resume by stable
  project, branch and conversation identities across rename and restart.
  A new title or a reused branch name grants nothing.
- **Work on this** shows who will receive what, the branch and the
  [edit and test permissions](#agents-in-a-projects-branch). Keep them
  distinct and revocable. A message alone grants neither permission.
  Use the current Claude Code path first. Let me stop work or answer a
  question without losing my draft or another agent's progress.
- **Try it** runs the named revision in a disposable preview. Start with
  a window program, then extend [Home in a window](#trying-home-in-a-window)
  to a changed project revision. Today's inner desktop uses sample windows.
  A failed preview leaves the working desktop, personal data and boot
  choice alone.
- **Review changes** opens the [project review](source_plan.md#develop-garden-as-a-project)
  with the exact tested revision, changes and results. Show newer saves
  and any untested merge result. **Apply changes** finishes that review
  into Main. Updating a running program or choosing a system for an
  instance takes a separate action. Closing a conversation keeps the work.
  Offer to discard a branch separately, showing what would be lost.

**First use.** In a [personal installation](source_plan.md#the-installed-development-garden),
start a real change without opening a terminal or another chat app.
Interrupt it, reopen the project, try it, review it and finish or decline.
Record each place the person gets lost, waits without feedback, or has
to leave Garden. Fix those first. Repeat with two independent changes
and a question waiting in one. The first change must work locally before
hosted compute, a second agent provider or delegation is available.

### People and agents

**Design.** Use three roles in a conversation. A role describes what the
person expects. Only explicit grants let an agent read, edit, run or share.

| Role | What the person sees |
| --- | --- |
| Collaborator | A long-lived named assistant I can return to across projects. Start with one in my Garden. Keep the identity and conversations when the process stops or I change providers. |
| Coordinator | Leads a piece of work, divides it, reconciles results and brings back decisions, blockers and a summary with links. |
| Builder | Works on a bounded change, reports what it tried and returns the revision and evidence for review. |

One person and one Builder can work directly. Add a Coordinator when
several changes need coordination. Show one summary in the parent
conversation and let me open any child. Keep the original author and
links to evidence. A stopped or missing child stays visible. Delegation
can narrow a grant, never enlarge it. Stopping a grant stops new work
under it. Preserve completed saves and report any uncertain outcome.

Use a shared **label** to give a group a message board. For example, the
Builders working on text layout can post a reproduction and a test result
to the same board while their Coordinator reports one decision to me.
Use an ordinary shared conversation with explicit membership. The label
names that group within its scope. Typing the same text elsewhere cannot
join it. Members can post and read there without seeing each other's
private threads. A link to a file, screen or result still requires access.
Recheck membership on read and send. Keep board chatter out of my inbox.
Build this first for two Builders that actually need a handoff.

### Pointing together

**Design.** Point to a word, draw a rectangle, or choose a window. Show me
the exact image and mark that will accompany my message, with the recipient,
before sending it. Start with a single still. An agent can point back on
the same image. Keep the point or region relative to the captured pixels
and bind it to that capture. After a scroll, resize or restart show the
original with its mark. Never guess where to click on a changed display.

Use the existing capture and conversation paths. Share only the approved
pixels, excluding other windows and hidden content. When that cannot be
guaranteed, decline the capture. Keep the image within its conversation's
audience and retention rules. Show a clear limitation for a text-only
provider. A point conveys intent and confers no input authority.
Keep [project agents](m6.md#developing-through-garden) away from general
screen capture and input. Consider live viewing only after testing the
still, with a visible scope, preview of what the agent sees and **Stop**
always available to the person.

### Working on branches

**Target for [versioned projects](source_plan.md#branches-and-checkpoints).**
Anna can open Main, her forecast and Ben's sensor fix in separate windows,
compare and run each without switching the others. **Follow branch**
shows saved changes as they arrive. **Copy revision link** names exactly
what she saw. Distinguish the last received revision while offline.
Opening a link requires access. Running a preview leaves deployment alone.

Show who can see saved drafts when forking. Offer a private copy for a
different audience. People and agents edit the same ordinary branch.
Associate the conversation with its stable ID, independent of the title
and branch name. Keep unsaved input local. Preserve the
[selected view](sessions_plan.md#identity-and-state) through navigation,
opening and reconnect.

Review pins both inputs. If Anna saves A4 during review of A3, merge
only A3 and leave the thread open. Show concurrent updates to Main and
offer Compare and Resolve. Let Ben edit and run the candidate, quit
and finish on another instance. Keep Main usable throughout. If Main
advanced, show what changed and keep Ben's work.

Verify this in the installed browser without Project Tools. As projects
move, replace [session-name parsing](../src/sys/home/programs.g), the
fixed branch list and thread-number-derived ref and session names
with ordinary listing and selection. Keep the conversation history.

**Current Source workflow.**

A **thread** is a line of work on the Garden: a conversation with an
agent and, once the agent has changed source, a branch of the source
graph. It has one name, a person's words. There is one current thread
for the whole window. It decides which source the Source row shows and
where an agent's edits land.

- A thread starts when a person writes in the panel while `main` (or
  `stable`) is the current thread. It is named from the message until an
  agent names it better. Its source is `main`'s until its first edit.
- A thread ends by Merge, which lands its changes on `main`, or by
  Discard. Either way it is archived: its conversation stays, reachable
  from `main`'s log, and takes no more of a person's messages, since no
  agent answers a concluded thread: the panel shows a line that says so
  in the composer's place, and the draft waits for the next thread.
- `main` and `stable` are not conversations. `main` is where threads
  land; its page is the log. `stable` moves by Promote.
- Changes to source wait in the thread until merged. An action on a
  running cell or on data takes effect at once, so an agent asks first:
  a card in the conversation with the action and Not now.

**What Home keeps.** The threads are four persistent roots of
`sys.home.data` (docs/lang.md 3), each a growable buffer and so an
object of its own, committed together after every change: the threads
(a name of at most 63 bytes, a summary of at most 255, a state, where
it came from), the messages (their thread, who wrote each, the author's
name, and where its text is), the texts, and the threads that landed, in
their order. Thread states use tags 0 (branch), 1 (open), 2 (landed),
3 (discarded) and 4 (project). A project thread also keeps its
filesystem, its branch's ID and the project's name. Message authors use 0 (person), 2 (agent), 3 (note) and
4 (card). Home reads its earlier integer fields through the store's checked
enum upgrade. A thread's number is its place in the first, `main` 0 and
`stable` 1, and the ref it names is that number's, `thread-<n>`: a ref's
name is `a` to `z`, `0` to `9` and `-`, and a thread's own name is a
person's words. Home holds 64 threads, 4,096 messages and 4 MiB of
text, and removes nothing: a message past them is refused with a line
over the composer, the draft kept. A thread's ref exists once an agent
committed to it, and until then its source is `main`'s. An agent works
in the thread's session, `thread-<n>-work`, opened on its ref, and
commits to the ref when the work stands. An outside agent's session stays
open after a commit. The G model's is dropped after a turn that leaves
nothing uncommitted in it, and its next turn opens it again. The two names are of one alphabet and never equal (docs/source.md
6), and the `THREAD` record says both, and where the thread came from,
`main` or `stable`, which the agent service branches the ref from. While the session is open Home
reads the thread's source there, so that a definition shows the moment
it is put, then at its ref, then at `main`. With no gateway
on its line Home keeps nothing (section 7).

Home uses `find <where> main` for function headings. It requests
`--refs` only to show a selected definition’s incoming references.

**A thread's changes** are what the source graph's `diff main
<session>` names while its session is open, else `diff main <ref>`:
`list`, `show`, `find`, `hash` and `diff` read a session by its name as
they read a ref, and refuse a name that is neither with status 2, "no
session, ref or commit is named ...", which Home takes for none. They
are asked when the thread's page is shown, when the thread is made
current, after an agent's message and when the gateway says that the
session, the ref or `main` was written. Merge is the graph's `merge main
<ref>`, of what was committed: done, Home asks the graph again, `main`
having moved, and the thread is landed and in `main`'s list once the
answers say that its session holds nothing the merge did not have; a
session that gained edits meanwhile leaves the thread open, what was
committed on `main`. A merge that
is not clean leaves the thread open with a note that it needs a person.
While the session is open, the changes shown are the session's and not
what Merge lands, so the page asks `diff <ref> <session>` too and offers
Merge only when that names nothing; when it names something, or the ref
does not exist, the page says in Merge's place that the session holds
uncommitted edits. A thread with a ref or a session and no changes
holds nothing `main` does not, because it did nothing or because its
work reached `main` by a merge Home did not see land (one made at a
shell, or Home ended in between): once no message of the person's
waits in it and no agent is at work there, its page says "Nothing in
this thread differs from main." and offers Mark as landed, the same
merge, of nothing, which lands it. A thread just started is in that
state too until its agent's first edit, which is why the button waits
for the answer.
Promote is `merge stable main`. Discard marks the thread and leaves the
graph as it is: nothing deletes a ref yet.

An **agent** is whatever answers a thread. The conversation is data in
Garden, in Home's store, in a form no agent's maker owns: who wrote a
message, its text, and what was done as Garden operations. An agent
outside Garden reaches the threads as it reaches everything else,
through the agent port. With a [model](llm_plan.md) from the
[installed desktop](running.md#an-optional-model-on-the-installed-desktop)
or the checkout's `llm=` role, Home answers its threads itself.
A coroutine for each waiting thread asks the G
model of the llm cell. Complete definitions appear in the thread's source
session during generation. The selected definition or namespace determines
where they go. With no selection, thread N writes to `app.threadN`.
Home checks each completed G block and returns compiler diagnostics to the
model for repair. Its chat reply names the committed namespace or explains
where generation stopped. If the session already had uncommitted edits,
Home leaves the updated definitions in that draft. A session with nothing
uncommitted is dropped when the turn ends, also when its thread was
discarded or landed meanwhile, unless one of Home's editors has it open.
The graph holds 16 sessions, so drafts nobody commits and the sessions of
editors and outside agents still count against that. It answers as "G model"
(`sys.home.llm`, [the plan](llm_plan.md)). A turn takes the person's
messages there are when it starts. One written meanwhile starts the next
turn, and a turn that failed is not tried again until the person writes.
Home shows when the model is loading, when a request is queued, and when
it reads the prompt, writes or repairs G, checks a block and commits.
A follow-up reads definitions from the revision the turn opened. If the
draft changes during those reads, Home reports the change and stops before
sending the prompt. Discarding or landing the active thread cancels its
generation so the next request can start.
The agent outside then sees no thread waiting, until Home finds that the
llm cell has ended.

```mermaid
sequenceDiagram
  participant R as agent service (garden agent)
  participant A as agent (Claude Code)
  participant M as garden mcp
  participant G as gateway
  participant H as Home
  R->>G: the agent, Claude, then the threads, every 2 s
  G->>H: THREAD_SET (the agent), THREADS
  H-->>G: DONE, a THREAD a thread, DONE
  G-->>R: thread 2: open, 1 waiting
  R->>G: the ref thread-2 branched from its origin, main, the session thread-2-work opened
  R->>A: claude -p, the thread's Claude Code session, stream-json
  A->>M: garden_thread_read 2
  M->>G: THREAD_READ
  G->>H: THREAD_READ
  H-->>A: the messages, by the same way back
  A-->>R: an event: tool_use garden_src put ...
  R->>H: THREAD_SET 2, the activity "putting ...", by the gateway
  A->>M: garden_src put thread-2-work ..., a few at a time
  G->>H: SOURCE_CHANGED thread-2-work#59; Home reads it again
  A->>M: garden_run, garden_tree, garden_input, garden_stop
  A->>M: garden_thread_say 2
  M->>G: THREAD_SAY
  G->>H: THREAD_SAY
  H-->>A: DONE#59; the message is in the panel
```

- The gateway relays five requests from the port to the home and the
  home's answers back (docs/m6.md 3): the threads, a thread's messages
  from a cursor, a message appended (an agent's, or a note), and a
  thread's name or summary set, or the agent or a thread's activity, and
  the [files of a project's branch](#agents-in-a-projects-branch). `garden thread` and the `garden_thread`
  tools of `garden mcp` are the Mac's side; `std.gateway` (src/std/gateway.g)
  the home's.
- A person's message waits until an agent's message follows it in its
  thread. Which agent answers is what the agents' side says, not what
  Home guesses: a `THREAD_SET` of the agent's name, from the moment it
  is told until it is told otherwise, an empty one for none. It means
  that the messages here are answered, not that something is asking
  now. What the agent does in a thread is said the same way, a line a
  `THREAD_SET` of the thread's activity, until an empty one says that it
  stopped. Neither is kept: Home started anew knows of no agent until
  one is named again.
- The conversation says how the thread stands. The note Home writes
  when a thread starts, kept as "Started thread from `<ref>`", reads
  "Waiting for agent..." while no agent has answered in the thread or
  works in it, or "No agent connected" when no agent is named; after
  that "Starting from `<ref>`", with the agent's name in brackets after
  it when one is named. At the conversation's foot is what the agent
  does there, "`<agent>`: `<activity>`", or, when a person's message
  waits after the agent's last, the first note's words for waiting,
  unless the first note says them already. What the agent does shimmers
  (`std.ui.shimmer`), and so does "Waiting for agent...", while an
  agent is named in a Home that is live: Home takes no turn for it, and
  the display ticks while the line shows. The sample names an agent
  that never answers, and its note stands still. A line that shimmers
  is white, which the shimmer draws at the notes' grey between its
  bands, so it is never fainter than a note that does not. **Debt:** a
  name and an activity stand until Home is told otherwise, so an agent
  that goes without saying so, its service ended, leaves its line
  shimmering and the display ticking until Home starts anew: Home does
  not hear that the agents' side is gone. A concluded
  thread waits for nothing: its first note reads as it is kept,
  "Started thread from `<ref>`", and its foot says no wait.
- A home that does not answer cannot hold the agent port, and one that
  answers without end is cut off (docs/m6.md 3). A name, a summary and
  an author are each one line. Home refuses an ASCII control or a Unicode
  mandatory line separator in these values and in the agent’s activity.
- Garden.app's agent service, `garden agent` (docs/m6.md 7), answers:
  `vzrun` starts it when `./run.sh` with no arguments, `garden boot`, or
  the app by itself starts an instance. It finds Claude
  Code by the person's login shell's PATH; it names the agent to Home
  at every pass, `Claude`, or no one when it found no harness, which a
  conversation says as no agent connected, and with no harness a waiting
  message gets a note that says that Claude Code is not installed and
  where to get it. It asks Home for its
  threads every two seconds and gives the thread whose waiting message
  it saw first to Claude Code with `garden mcp graph` attached, in a
  Claude Code session of the thread's own that later messages resume,
  one thread at a time. It reads the harness's events as they come, and
  each tool the agent uses becomes the thread's activity in a few plain
  words, "reading tests.clicker.main", "building tests.clicker.main at
  thread-2-work", "looking at the screen", cleared when the harness
  ends. The agent reads the thread by the cursor, puts definitions into
  the thread's session a few at a time in an order that reads well,
  checking as it goes, so that the person sees the work grow, commits
  to the thread's ref when the work stands, builds, runs and looks at
  what it made with `garden_run`, `garden_tree`, `garden_input` and
  `garden_screenshot`, stops what it started, and says its answer in
  the thread. The agent is given the threads' tools, the source
  graph's, those that read, start and stop cells, the input and what
  looks at the display, and the build and the run of a program at a ref
  or a session, and not what ends or replaces the instance, what reads
  a file of the Mac's (push, load), or its own name and activity, which
  are the service's to say, and `garden mcp graph` refuses whatever
  names a file or a directory of the Mac, `garden_src`'s import and
  export, `garden_input`'s file and `garden_screenshot`'s save among
  them; an attempt that could not answer in the
  thread is not made again until the person writes again, and one from
  which nothing came for ten minutes, or that ran for an hour, is ended
  with a note that says so. Run so, a message typed in Home ("make
  tests.counter count by two, not one") was answered with the change
  committed on `thread-2`, the thread named and summarised by the
  agent, its page listing `tests.counter.main` as changed, and Merge
  landing it on `main`.

## 4) How Home is made

```mermaid
flowchart TB
  subgraph home["sys.home (a cell)"]
    V["views: sidebar, pages, panel<br/>src/sys/home/*.g"]
    ST["state: selection, current thread,<br/>what is open, the threads' store"]
    D["data: requests and their answers<br/>src/sys/home/data.g"]
    V --> ST
    V --> D
  end
  subgraph kit["std.ui (src/std/ui.g, src/std/ui/)"]
    B["build: a flat tree of elements, by calls"]
    L["layout: rows and columns"]
    R["reconcile: scene nodes that changed"]
    I["input: hover, press, click, scroll, keys, text"]
    B --> L --> R
  end
  V -- "describes the window, every time something changed" --> B
  I -- "what was clicked, typed, scrolled" --> V
  R -- "node records, PRESENT" --> C["compositor"]
  C -- "POINTER, KEY, SCROLLED, FRAME, INFO" --> I
  D -- "requests" --> G["gateway"]
  G --> IN["init: cells, start, stop"]
  G --> SC["source cell: the graph"]
```

Home describes its window anew whenever something changed, by calling
the kit: there is no tree of widgets that Home keeps and patches. The
kit lays the description out, compares it with what the compositor
holds, and sends the node records that differ. This is what makes a
change to the design a change to a few calls.

### The language's shape decides the kit's

The app language has no recursion (`E017`), no closures or function
values, no map type, and strings are slices of bytes. So:

- The tree is flat arrays in the order the calls were made, each
  element with its parent's index. Layout is two loops, last to first
  for sizes and first to last for places. Nothing walks by recursion.
- There are no callbacks. A control's call returns what happened to it
  since the last description, one click at a time, the later clicks
  waiting for the descriptions after it: `std.ui.press k box { p => ... }`
  gives it to the block that describes the press's children, and returns
  it. A waiting click is read by its press's
  key, after the clicks before it took effect, so a list whose rows a
  click can change keys them (`std.ui.key`).
- An element's identity is a 64-bit key: its parent's key mixed with
  the key the caller gave or with its place among its siblings. A table
  with open addressing maps a key to its scene node and what was last
  sent for it.

## 5) The kit (`std.ui`)

A program has one window: the kit's state is globals of `std.ui`, as the
ring is of `scene`.

**Startup.** Like the [scene store](scene.md#node-payloads), the
[kit](../src/std/ui.g) relies on zero-filled storage for its element
arrays and its initially empty sent and outgoing buffers. Each
description still resets its counts and replaces the records it reuses.
[Startup measurements](measurements/scene-startup.md) separate the kit
from the store in Home and a standalone client.

**Elements.** Six kinds:

- `box`: a row or a column of children, which a block describes
  (`std.ui.box b { ... }`; `std.ui.rect b` has none). It has padding, a
  gap between children, how the children are placed along and across
  it, a fill colour, and optionally clips or scrolls its content. A box
  that scrolls is the compositor's scroll group: the wheel moves it with
  no round trip to Home, and the scene draws its scrollbar and takes the
  thumb's drags (docs/m5.md 4).
- `text`: a line of text in a colour, Inter (below, "Text"). It may
  wrap to the width it is given, or be cut with three dots where it is
  longer than its box.
- `icon`: one image of the icon atlas.
- `outline`: a closed path of lines and quadratic curves that the
  program prepared, in one ink (`std.ui.vector`).
- `canvas`: a rectangle of a fixed size that a block draws in freely
  (below, "Canvases").
- `image`: pixels of the program's own at the size it is given
  (below, "Images").

A box with no children can show another client's picture instead
(`std.ui.show`): the client of a cell, which the compositor draws there
at the box's size, that client's tile, dimmed (grey, at half its
brightness) when asked, as for a paused cell. Only a home may show one,
and one box a cell: Home has the whole display, and another client is
on screen only where Home shows it (docs/m4.md 1, "Placement").

**Sizes.** Each axis of an element is `fixed n`, `hug` (its content's
size) or `fill` (a share of what the parent has left). A box may name
a minimum and a maximum for each, which its size stays within
whichever way it got it. Of the children that share, those whose even
share is past a maximum or short of a minimum are given that first and
the others share the rest; where they leave room, the parent's
alignment along its axis places them in it, so a column of at most 720
units centres in a wider row.

**Lists.** `std.ui.list k b n rowh { i => ... }` is a column that
scrolls, of `n` rows each `rowh` high. Its block describes one row as
one box and is run for the rows in view and eight before and after
them: the room of the others is left empty, so a list costs what its
view does, whatever `n` is. The compositor scrolls it without the
program, and the kit asks to be described again only when the rows in
view are no longer the ones it described. `std.ui.rowto i` before a
list scrolls it, as little as shows it, to have row `i` in view, when
the list is laid out, so also one that was not shown before. A list is
at most 16,777,216 units long, 699,050 rows of 24, what a scene's
numbers go to: past it the log says how many rows are not shown. The
source browser's columns are lists: a row picked by a key or from a
link is brought into view so, and its column with it by `std.ui.reveal`.

**Kept blocks.** `std.ui.memo k version b { ... }` is a box whose
children are kept: the block is not run again while `version` is what
it was at the description before, and the elements it described then
stand in its place, laid out and compared afresh, so nothing of theirs
is sent. `version` is the program's word for everything the block
reads. The block is run all the same while a press holds something in
it, or the pointer is on a press in it that watches it, or a field in
it has the keys or is to take them,
when keys wait to be read, when a list asked for rows or a scrolled
list in it has lost its node, or when its saved text exceeds the bytes
left in this description. A kept text refers to its immutable run. A block at
whose end the description had run out of room for text or elements is
not kept: what it described may be short, and the next description may
have the room. A function's
code in the source browser is kept, by its text, the count of its
references, the width it wraps to and the count of elements before it,
which is where its lines stop.

**Canvases.** `std.ui.canvas k w h version { ... }` is a rectangle of
`w` by `h` units that its block draws in, with `std.ui.draw.box` and
`std.ui.draw.text`, each at a place from the canvas's top left corner.
All the packets of one `draw.text` call share the first glyph's shift
to a device pixel, including when the canvas scrolls.
What it draws is one node and a display list (docs/m4.md 4,
"Canvases"): a chart of a hundred marks is no hundred elements, is not
laid out or compared, and is none of the 4096. The block is run when
`version` is not what the canvas was last drawn with, and when the
canvas is new or back after it was not shown. It is not run when the
canvas moves, fades or is described again, since the compositor keeps
what it drew. `version` is the program's word for everything the block
reads, as a kept block's is. A draw is a box of a colour with round
corners or a line of Inter in a colour, and every draw is one the
scene takes: a box's width, height or radius below nothing is none,
and a draw with a number or a colour that is none is not drawn. A
canvas takes no pointer: the box it is in may be a press. Its key is
its own in its box, since its list goes by it: a canvas with the key
of an element before it ends the program with a line, as a block that
describes an element does.

A description's canvases draw into 1 MiB of the kit's, 64 of them at
most, a list 256 KiB or 1,365 boxes. A canvas the description had no
room for keeps the list it had and is drawn at the next, which the kit
asks for and which keeps no block: it draws from that canvas on, in its
own order, the one after from where its room ended, and from the start
again when none waits further on. So where a description's elements keep
their places, however many canvases have a new version at every
description and whatever their lists' sizes, each is drawn in its turn,
and one whose version stays is drawn once. A canvas whose version is
another by the second run of a description (`again`), when the first run
spent the room, shows what the first drew, or what it had, and is drawn
anew in its turn; one for which that is so at every description is a
version behind for as long, and one that only a later run describes, or
describes at an earlier place than the first, at every description, is
not drawn while the first runs spend the room. The draws past a list's
size are not drawn, and the log says so once. A scene keeps 1 MiB of its
canvases' lists, those of canvases that are going out by a motion among
them until they are gone. A list past that is refused: the canvas shows
what it had until its next version, the log says so once, and the
program goes on.

**Debt:** a canvas in a box that clips it to nothing has no node, so its
block is run at every description that draws from before it, what it
draws goes nowhere and it takes of the description's room: a canvas that
shows after such ones may be drawn a description late. What is hidden
the layout says, after the block was run. Where canvases wait, the kit
knows where the next description draws from as a place in it and not as
a canvas: one that is before that place by then, because elements before
it went or it moved, waits until the place has come round, and one that
is before it every time waits as long as that goes on, as a canvas does
that is now before and now after a room's worth of canvases that are new
at every description. The description in which the place comes to the
end draws what is left and no more. A canvas whose node is made anew by
a description that ran out of node ids and was sent in two, in a box
that gained a group of its own in that description, shows nothing for a
frame: the next description draws it again.
[The gallery's chart](../src/sys/ui_gallery.g) ·
[The kit's rules for a canvas](../src/tests/ui_canvas.g)

**What waits shimmers.** `std.ui.shimmer { ... }` describes its block
with the scene's shimmer for a paint (docs/m4.md 5.2): each text's glyphs
of Inter and each box's fill in it is its colour at four tenths of its
alpha, with bands of all of it that go from left to right, 240 units
wide and a second and a half apart. The scene keeps the time and draws
the frames. The program describes the block once and sleeps, and the
display ticks for as long as any of it shows and its colour has an
alpha. Every shimmer of a display is one wave, so the rows of a
paragraph and boxes side by side show its bands where they are. A
shadow, a border, an icon, an outline, an emoji and a canvas in the
block are as they are outside it. A kept block is described again
when it comes into a shimmer's block or out of one. A block in a
shimmer's block changes nothing: what is described until the outer
block's end waits.
**Debt:** while a shimmer shows the compositor draws a frame at every
tick, each as soon as the last was shown, so what a person does then is
on the screen a frame later than at rest: a pointer move 10.6 ms later
in the mean on the memory Display at 60 frames a second
([measured](measurements/ui-effects.md#a-pointer-move-while-a-shimmer-shows)).
A motion costs the same while it runs.
[The gallery's Effects page](../src/sys/ui_gallery.g)

**Glass.** A box with a `backdrop` is filled with what the display
shows under it, blurred by that many units, 64 at most (docs/m4.md 4).
The box's `color` is over the blur as a tint and its border over that.
Its corners, its clip and its `fade` are what they are for any box.
The compositor makes the picture at every frame it draws, so what
scrolls or moves under the box is blurred as it goes, and the program
describes the box once. Home has no such box: the gallery's page is
the field's caller.
**Debt:** the blur is the description's at once and moves by no curve.
A box that fades with glass in it shows each thing in it less by the
fade, so things in it that overlap show through each other meanwhile.
A display draws 8 such boxes, of all the programs it shows, the first
drawn first. A frame with one costs the GPU more
([measured](measurements/ui-backdrop.md)).
[The gallery's Backdrop page](../src/sys/ui_gallery.g)

**Motion.** A box with a `curve` (and a duration, and for a spring a
bounce) reaches the place, size, corners and colours a later
description gives it by that curve (scene.md 3.4), and takes
what is in it along: it is a group of its own in the scene, which the
compositor moves while the program sleeps. Such a box may say where it
comes in from when a description first has it (`enterx`, `entery`) and
where it goes out to when one no longer does (`exitx`, `exity`), in
units from its place. It goes out by itself: the kit puts it there
with the flag that has the compositor take it when it has come to
rest, and forgets it. A cell's picture in it goes at once, since a
cell has one, and so does a texture a program draws (`image.show`),
which is one of the scene's four while the scene has it. A box shown
again while it goes out comes in anew
beside the one going. A box that moves and also scrolls is two groups,
the one that moves around the one that scrolls, so that its own
colour stays while its content scrolls.

**States.** A press may say how it looks while the pointer is on it and
while a button holds it: its box's `hover` and `pressed` colours, those
of a box in it, and `std.ui.states hover pressed` after a text or an
icon in it. Today text takes the supplied colour and a nonzero value
switches the icon between black and white. The [outline plan](#icons-as-outlines)
gives both the supplied ink.
The scene shows them (scene.md 3.9). Such a press is a group
of its own whose nodes show their states together, and the compositor
goes from one look to the other by the box's curve as the pointer comes
and goes and the button goes down and up. A press is hovered while the
pointer is on anything in it, another press too, and pressed while a
button holds one. A look named in no press is none. The looks go as
records of their own after a description's nodes, only those that are
not the ones last sent. Every press takes input quietly: the
compositor tells the program of the buttons, and not of the pointer's
coming, going and moving, so the pointer crossing a client's window
costs that program no turn (a program that owns its display, as Home
does, is woken to draw the cursor, and no longer describes its window
for it). A press whose box says `watch` is told, and its `Press` says
`hovered`: the cell page names the tool the pointer is on that way.

**Menus and shadows.** `std.ui.menu k (ref open) box { ... }` is a box
over everything on screen while `open` is true: a surface of the scene
(scene.md 3.9), which no group clips or fades and the
compositor keeps on the display. It hangs from the box whose block it is described
in, under that box's left end and as wide as it when its width is
`FILL`, or beside it for a menu described in a menu, and takes no room
there. Its look is its box's and its rows are presses like any other;
the program that reads a row's click sets `open` false. The compositor
closes it: at a press outside it, which goes to nobody, at Escape, and
when another menu opens, any program's. The kit then sets `open` false
and describes the window once more. It reads the end in its turn with
the clicks and the keys, so a click made after it, on the button that
opens the menu say, finds `open` false, and one made before it, on a
row, is that row's. While a menu shows, nothing else
hears the pointer or the keys. A description shows four menus, the
scene's count of surfaces: a fifth is not shown, and the log says so. A
menu whose anchor scrolls stays at the anchor's edge, and one whose
anchor leaves by a motion goes at once, as does a menu that closes:
its own box's exit is not played. A box's `shadow` is its shape in
`shadowcolor` behind it. `spread` extends each edge outwards and
`shadowx` and `shadowy` offset the result. Like `border`, these
dimensions allow fractional units. With `shadowpixels = true`, spread
and offsets are whole device pixels. The compositor blurs the second
box using `shadow` as the Gaussian standard deviation in units.
Zero gives a hard edge. `square`, `TOP` or `BOTTOM`, keeps those corners of a box
square, as where a menu meets the button it hangs from.

**A frame.** The program's loop is two lines: while `std.ui.due ()` says
something changed and the last frame is on screen, `std.ui.frame` runs the
block that describes the window; otherwise `std.ui.handle` takes the next
message from the compositor.

1. Inside the block the program calls `std.ui.box`, each with a block
   for its children, `std.ui.text`, `std.ui.para`, `std.ui.icon`,
   `std.ui.rule` and the controls made of them (`std.ui.press`,
   `std.ui.field`).
2. A click read during a description that changes what was already
   described calls `std.ui.again`, and the block runs once more before
   anything is sent.
3. `std.ui.frame` then lays the tree out, sends what changed and presents.

The comment at the top of `src/std/ui.g` is the call surface, exactly. It
also has a line cut to its width with "..." (`std.ui.cut`), a scroll box
that keeps its end in view (`tail`, for a conversation), a field with a
hint, and a window taken from a Channel the program was handed
(`std.ui.windowon`, for the home), and, for a home, a cell's picture
(`std.ui.show`) and the keys given to the client of a cell or taken back
(`std.ui.givekeys`, `std.ui.takekeys`), as when it starts an app, so that a game
has the keys without a click.

**Scene nodes.** A box with a colour, a border or a `backdrop` is a BOX, its corners
`radius` round; a box that clips or scrolls is a GROUP holding its
content, which it clips at those corners, an emoji at its edge alone;
a box with a `fade` is a
GROUP with an opacity over its BOX and its content, which the
compositor shows as one thing less that much (scene.md 3.5);
text is GLYPH_RUN nodes, a row's shaped glyphs in as many as
their records need; an icon is a BOX that its image
fills; a cell's picture is a CELL node, its corners the box's radius
round, known by the cell and not by its place, so that a picture that
moves is one node; a canvas is a CANVAS node, known by its key, and
its draws a record beside it.
Nodes are flat under the nearest group, at
places relative to it, their order the order of the calls, so the scene
is never deeper than the boxes that clip, scroll, move or fade and the
presses that have looks nest, one that moves, fades or has looks and
also clips or scrolls being two levels: the group that is the box's
own, and under it, beside the box's BOX, the one that clips
(`std.scene.DEPTH_MAX` is 32).
Only a pressable's BOX asks for input, so a press on its label lands on
it, and it asks quietly (`std.scene.NODE_QUIET`) unless the press watches
the pointer. A node whose record did not change is not sent again, and a node
keeps the order it was last sent with while that still puts it after
its predecessor, so that one new node does not move every node after
it. The kit waits for the compositor's FRAME before it writes past what
the ring has room for. A description of 2,000 elements is built, laid
out and reconciled in 2.6 to 2.7 ms when all of it is new and in half a
millisecond when nothing changed (docs/measurements/home-kit.md).

**Input.** The kit turns POINTER messages into which key is held and
which was clicked, and for a press that watches which is under the
pointer, SCROLLED into a scroll
box's offset, and KEY messages into edits and shortcuts. A field inserts
the event's UTF-8 text in one edit. Shortcuts read the logical key. A held
key repeats and the kit takes a repeat as a press. One element has the keys: the field that was last pressed,
or the one the program gave them (`std.ui.grab`); a press on anything else
leaves them where they are. Tab typed in a field gives them to the field
described next, the first after the last, and Shift-Tab to the one
before. `std.ui.letgo` takes them from the field, and
Escape typed in it does too, and a field that is described no more has
let them go. While no field has them the keys are the
program's: its description reads the ones that came since the last,
up to the next press, which a description reads alone, and at most 64
(`KEYS`), the rest waiting for the next description, and any a field
left after an Enter (`std.ui.keys`, the pending records in `std.ui.keyevents`)
and takes out what it read (`std.ui.used`), so that a field that takes the
keys in the same description edits only the rest, and a description
run again does not read them twice. The compositor sends a client its
keys once a button was pressed on a node of its that asks for input,
and the window's own background is one, under everything else: so keys
arrive after the first press anywhere in the window, and not before. A submit, Enter in a field of one line, ends what a
description reads:
the field edits up to it and is true, and the keys that came after it
wait for the field's next description, run again or at the next frame,
so that a program sees every submit however fast the keys come. Presses
wait the same way, a press being the button down on a pressable (held)
and its release (clicked): a description reads one, so that a press is
clicked once for each click however many came before it. A description
reads a press or keys, not both: the keys that came after a press are
read by the description after its, and a press waits while keys from
before it are left. So keys go where the presses before them gave them:
a field a press gives the keys edits what was typed after the button
went down on it and before the next press. A click that waits is read
by its press's key, in the description that reads it, after the clicks
before it took effect. A list whose rows a click can change keys them
with `std.ui.key`, so that a click waiting behind that click lands on
the row that was clicked; rows keyed by their place can shift under a
waiting click, as they can under any click on a frame older than the
program's state. The kit holds 128 button downs, ups and keys waiting
for descriptions; what comes past them is lost and the log says so, and
a down is kept only with room for its up, so that a press read always
ends. A menu's end waits among them, in the order it came, in room of
its own: it is not lost behind them.
A scroll box's offset is the compositor's, moved by the wheel, and the
kit keeps what it last heard; `std.ui.reveal`, called inside a box, moves
every scroll box around it once, as little as shows the box whole (its
start when it is longer than the scroll box), when that description is
sent.

**The keys in Home.** The browser has them once the window was
pressed, the composer does not: no field has them until one is
pressed. A press on a
row of the columns gives them back to the browser, and a press on the
composer gives them to it. While the browser has them, up and down move
the selection within its column, among the threads too, right selects
the first row of what is selected (the root's first entry from a
thread, the first concluded thread from Concluded Threads; nothing on a
definition, and once its entries are in, for a namespace not listed
yet), and left selects the row the selection is under, the thread's
from the root's column; what a key selects is what a press on its row
selects, the page follows, and its row is brought into view in its
column and in the row of columns. A
character typed while the browser has the keys goes into the composer,
which takes them from it, so that a person just types; Escape in the
composer gives them back. Other keys, and keys while the main area
shows no source, do nothing.
When the display changes size, Home limits each tile to the available
width. A press in a client gives it the keys. Home also requests the keys
for the active client on launch and when switching windows. A dialog
takes the keys while it is open.

**Text.** The kit defaults to an em of 13.75 units on a line 16 high, the baseline
5 under the line's middle, Medium (500) for text (`std.ui.text`, `para`,
`cut`) and SemiBold (600) for a title (`std.ui.title`, `cuttitle`):
the names in Home's top bar and in its thread menu are titles, and a
cell's id after the breadcrumb is text. The program
shapes its text itself (`std.ui.latin` over `std.text.fallback`) and sends
glyph runs. Each packet names the first run of its row, including
a packet for a different face or the dots of a truncated line. The
compositor places the start and baseline on device pixels and keeps
the spacing the program shaped. `std.ui.wide` says how wide a
line will be, and `widetitle` a title, for a box sized by what it will
say.
The bundled Inter face is its optical size 14 and covers printable
ASCII, printable Latin-1 and the combining acute. Canonically equivalent scalars can use those glyphs.
The kit chooses a face per extended grapheme. The default chain is Inter,
Noto Color Emoji and Noto Sans CJK JP Variable. A supported default emoji,
emoji presentation selector or ligature takes the color face. A text
presentation selector requests text. Flags, keycaps, modifiers and joiner
sequences keep one source cluster and one advance. An unrecognized
regional-indicator pair uses Noto's unknown flag.

A grapheme outside Inter's coverage can select the Japanese face. Adjacent
glyphs of that face share a shaping run until the script changes. The shaper
selects the face's Japanese language system, applies substitutions and
positioning for the script and uses the field's requested weight. A missing
glyph falls back to Inter's missing-character outline. Each run retains
UTF-8 byte clusters, glyph IDs, offsets and advances in a common 2,048-unit
em. The Gallery's Line breaks page shows `Garden 🍃 日本語` in all three
faces.

The Gallery’s **Text** tab has selectable Latin, Japanese, Korean and
mixed-script samples. Its display specimen sets two sizes and weights of
Inter on one baseline, beside a true italic outline from the Inter 4.1
face. Reading columns fill the rest of the viewport. Each has its own
scroll position and sets the same 1,150 words of field notes to a different
measure. A 1280-unit window shows three columns, and a 1600-unit window
shows four.
The gallery measures the opening passage at its authored soft hyphens
and draws a hyphen only where it takes that break. Scroll through a
column to exercise painting, then click **Reflow** repeatedly to compare
two layouts at the same window size. Resizing the window changes the
column arrangement, down to stacked panes in compact windows.

Inter is present at boot. The two Noto faces are ordinary blob constants in
the shaper and painter. Each cell checks the first verified chunk before using a face. If the font
is unavailable, the shaper and painter use the missing-character outline
from Inter. A successful mapping reads further chunks on demand under the
filesystem's normal fault rules. Home and its clients send positioned
glyphs with the face's content hash. [Mapped font faces](scene.md#33-shape-coverage-paint)

The kit hashes a line’s UTF-8 bytes and normalized weight, then checks the
weight, letter spacing and bytes before sharing the run. Window titles
use `cutspaced` with 0.02 em between shaped clusters. The same line can move
under another key or be shown by two elements without shaping again.
A wrapped line keeps the end of each row and the start of the next at its
last width. Height and drawing read those same boundaries. Changing the
width rewrites the same row storage and keeps the glyphs. A wrapped run
reserves at most one row entry per glyph. Collection releases the entries
when it releases their run. [Measurements](measurements/ui-text-cache.md)

Shown text and multiline fields
take the last Unicode 16.0.0 line break that fits at both a shaping-cluster
and a grapheme boundary. A row can end after a hyphen or a slash. A numeric
expression, an emoji sequence and text joined by a no-break space stay
together while they fit. When an unbreakable span is wider than an empty row,
the kit takes the last cluster and grapheme boundary that fits, or one whole
cluster if none fits. The ASCII spaces that separate two rows can hang off the edge.
Thai, Lao, Khmer and Burmese use grapheme boundaries within their runs.
A soft hyphen is left unbroken until the kit can draw the discretionary
hyphen. Mandatory line separators end a paragraph before shaping. CR followed
by LF is one separator, and a final separator leaves an empty line. The gallery’s Sizes page opens “Line breaks” at three widths.
[Unicode tables and conformance test](../tools/ui-assets/README.md#unicode-text-properties)

A row goes to the scene as GLYPH_RUN nodes, one face each and 256 bytes
of payload at most. On ordinary text the first of a row says the row's text after its
placements, and the rest are placements alone (docs/m4.md 5), so the
inspector's tree reads the screen as lines of text. A row of more than
244 bytes is said by its first nodes, 244 bytes each. A line cut to its
box ends in three dots: the face has no ellipsis.
`std.ui.selectable text color` describes a wrapping paragraph for a left
drag and Command-C. Each indexed run carries its source and each glyph’s
cluster offset. Across a wrap the copied text retains the original spaces,
and across a paragraph boundary it retains the original separator, including
CR LF. Text inside a pressable belongs to the button. A paragraph containing
invalid UTF-8 uses ordinary text. The Line breaks gallery page shows the
same selectable paragraph at three widths. Field selection backgrounds are
color boxes with the same flag. The compositor hides them while the paragraph
has a selection, and the field keeps its anchor and caret.

**Fields.** A field (`std.ui.field`, `hinted`, `std.ui.latin.field`)
edits text that is the program's: bytes in an array of its own, at
most 65,536 (`std.ui.edit.TEXT`), and beside them a record
(`std.ui.Field`) with the length, the selection and a version. The kit
reads no text to see whether the program changed it: a program that
writes the text gives the version another value, and `std.ui.set` does
the three. The editing is the kit's (`std.ui.edit`): the scene knows
no field, only the glyph runs, the selection's box and the caret that a
field's description comes to.

Multiline text supplied by the program keeps its original separator bytes.
CR, LF, CR LF, vertical tab, form feed, NEL, U+2028 and U+2029 end a row.
A CR LF pair is one caret step. Deleting a separator joins its paragraphs,
and undo restores its original bytes. The same paragraph boundaries govern
Home’s message and composer budgets.

A field is one line, scrolled left and right to keep its caret in
view, or many (`FIELD_MULTI`): wrapped at its width, 4,096 rows at
most, as high as its box says or as its rows within the box's `minh`
and `maxh`, and a list of its rows that the scene scrolls. Enter
submits a field of one line. In one of many lines it breaks the line
and Cmd-Enter submits, or, with `FIELD_ENTER`, Enter submits and
Shift-Enter breaks the line, as Home's composer does. A secret
(`FIELD_SECRET`) is one line drawn as dots, those in view: nothing of
it is shaped or said to the scene, it is not copied or cut, no step
that undoes it is kept, and a second press takes all of it wherever
it is.

Marked text belongs to the focused field. The kit lays out the mark in
place of the selection, or in place of the requested number of preceding
graphemes when the selection is empty. The program continues to read its
own bytes. A mark can contain up to 192 UTF-8 bytes. The kit underlines it
and displays its selection across wrapped rows. A decision replaces the
range in one undo step. Escape cancels the mark and leaves the field focused.
Secret fields receive no marks.

If the program calls `std.ui.set` or changes the text and its version while
a mark is visible, the kit keeps the mark. It lays the same marked text over
the program’s new selection or caret, applying the preceding-grapheme count
again there. Undo after a decision restores the program’s replacement text.

A field is described again when layout gives it a new width. If rewrapping
also changes its height, a third pass fills the measured viewport before
the first present. A pass uses each key once. The kit remembers the rooms
of eight fields. A field that hugs its width needs its glyphs to measure
that width, including on first mount. A single line with a fixed width
avoids measuring again when a key changes its text width. A kept block (`std.ui.memo`)
with a field of many lines in it is described at every description.
What came in is applied in its order, each press and key to the text
and the scroll as the ones before it left them: a press that follows a
key within a frame is placed in the text as the key left it, not as
the frame before showed it. A frame that read keys reads no press after
them, so the press waits for the next frame, which has the scroll the
keys left.

For a multiline field over 4 KiB, a new version, width or font weight
starts a paragraph index. On first mount the layout supplies the inner
height as well as the width. The first frame uses that height for both
paragraph wrapping and the list of rows it describes. The kit wraps the paragraphs in view, including
the list's overscan. For each remaining paragraph it divides the byte
length by the measured mean bytes per row, rounding up. Scrolling into
an estimate measures that paragraph immediately. When a paragraph above
the view changes height, the scroll moves by the same number of rows.
Rebuilding a retained layout starts the view on the row containing its
previous top byte, clamped to the new text, at the same offset within
the row.

Later frames share a 4 KiB budget across the fields. Each field takes
the paragraphs nearest its view first. A paragraph stays together even
when it alone exceeds the budget. The scrollbar's thumb settles as the
estimated height becomes exact. At the 4,096-row limit the final row
holds the whole remaining suffix. When that boundary is ambiguous the
kit lays out synchronously to locate its first byte. Four multiline fields
can keep their row tables. A fifth visible field wraps synchronously in
the paragraph scratch table, leaving the four retained layouts in place.

```mermaid
flowchart LR
  Set["Set, resize or change weight"] --> Index["Index paragraphs"]
  Index --> View["Wrap viewport and overscan"]
  View --> Height["Estimate remaining height"]
  Height --> Slice["Next frame wraps nearest paragraphs"]
  Slice --> View
  Slice --> Done["All row breaks known"]
```

The keys are the Mac's, as `std.ui.edit.key` lists them: a grapheme,
a word, a row and the whole text by the arrows with Alt and Cmd, Shift
to extend the selection, the deletes of each, Cmd-A, and Cmd-Z and
Cmd-Shift-Z over one list of steps for the window's fields. Arrow keys
and deletion step by Unicode extended grapheme boundaries, including
flags, joiner sequences and combining marks the font cannot draw, and
the two characters of an arrow ligature have separate caret stops. A
press puts the caret at the nearest stop, the second in a row takes
the word and the third the source paragraph, including its hard break.
A held drag extends by that same unit in either direction from the
original selection. Soft wraps stay in the same paragraph. A selection is drawn as its box, with no caret,
and a field without the keys shows neither. To hear that drag a field
hears every move of the pointer over it, held or not, each a turn of
its program's in which nothing is described: the scene tells a node
all of the pointer's moves or none (`std.scene.NODE_QUIET`).

Copy, cut and paste are the program's to do: `std.ui.latin.field`
hands its block the chord, the key's gesture and the text selected,
and a cut takes the text out only when the block says it took it, so a
program with no clipboard loses nothing. A paste's text goes in when
the clipboard answers (`std.ui.paste`): a field of one line takes it
without its line feeds, any field as much as it has room for, and none
of it when it is not text a field holds (`std.ui.edit.holds`). The
answer comes later, and the kit counts its edits (`std.ui.edit.edits`)
so that a program can tell that no field's text is another by then:
Home takes a paste only while the field has the keys, its length, its
selection and its version are what they were at the chord, and that
count is.

```mermaid
flowchart LR
    weight["Weight → normalized Inter coordinate"] --> run
    source["UTF-8 in the program"] --> run["Inter and Noto glyphs with byte clusters"]
    run --> edit["Pointer, caret and selection"]
    run --> wrap["Row ends and next starts at the last width"]
    wrap --> packet["GlyphRun nodes by face, with 26.6 origins, the first of a row with its text"]
    packet --> draw["Desktop draws glyph at that coordinate"]
    weight --> geometry["Inter outlines share one texture across sizes"]
    geometry --> draw
    font["Client supplies a COLRv1 font object"] --> miss["Prepare visible glyph on cache miss"]
    miss --> color["Paints and curves cached by font hash and glyph ID"]
    color --> draw
```

**Icons today.** Icons and text follow the same display scale. A 16-unit
[`ui.icon`](../src/std/ui.g) uses a Box with image paint. At 2×
the painter samples a 64×64 tile of the raster atlas into 32×32 pixels.
At 4× it draws one source pixel per display pixel. Inter and Noto CJK
use glyph outlines evaluated at the requested size. The kit also draws
[vector artwork](../src/std/ui/vector.g) through the outline renderer.
The kit acquires the atlas [on first use](scene.md#icons-on-first-use).
Home's 32-unit file icons use `ui.sizedicon` with the same tiles.

### Icons as outlines

**Proposed G interface.** A folder in a list, the same folder in a
larger view and a disabled arrow all take a shape, a logical size
and an ink. Inside a press, the folder and its label can change
colour together without waking Home.

```text
ui.icon icons.Folder 16 look.colors.text
ui.states 0 look.colors.accenttext
ui.text "Documents" look.colors.text
ui.states 0 look.colors.accenttext

ui.icon icons.Folder 32 look.colors.text
ui.icon icons.ChevronLeft 16 look.colors.faint
ui.icon maps.Entrance 24 look.colors.text
```

Try a small G value for both stock and app artwork. It identifies a
collection, index and placement metadata. Passing it to a toolbar
must neither copy the artwork nor load the collection. Check the cost
and [reachability](shared-code.md#generated-data) with two unrelated sets.
If this requires a registry or compiler support, keep the stock enum
and share the underlying outline operation. The public representation
is still open.

A 32-unit Folder doubles every coordinate in its 16-unit design box.
For the [measured artwork](measurements/icon-art.md), padded bounds
(−0.75, −0.25, 17.5, 16) become (x − 1.5, y − 0.5, 35, 32). Advance by
32. Preserve the margins and fractional offsets even when ink extends
outside the layout box.

```mermaid
flowchart LR
    F[Folder at 32 units] -->|Index and ink| K[UI kit]
    K -->|Padded rectangle| S[Outline node]
    A[Prepared collection] -->|One upload| S
    S -->|Checked offset| P[Contour painter]
    T[Documents] -->|Shaped glyphs| G[Glyph cache]
    G -->|Glyph offset| P
    P --> D[Display]
```

**Artwork review.** Compare a contact sheet against the stock set.
The [export audit](measurements/icon-art.md) found 36 simple matching
fills out of 71 stock names. Review the intended set, including unused
names, and confirm possible renames of BookOpen and Trash. Resolve
clips, strokes, masks and knockouts in the artwork. Give Clear a
single ink and consider a fading spinner a control. Never silently
flatten a gradient or substitute a placeholder. Review Bot, Circle,
Copy, thin strokes and holes in both inks at 1×, 1.5×, 2× and 4×,
including large views and fractional origins.

**Kit switch.** Once the [collection](scene.md#outline-collections),
approved set and [compatible clients](m4.md#outline-and-state-changes)
are ready, change `icon` and all callers together. Replace `sizedicon`,
the white flag and the gallery's `ui.states 0 1`. Use `OutlineElement`
for stock and custom shapes. Delete `IconElement`, `iconimage`, tile
arithmetic, the raster runs and decoder, paired ink rows, `flip`,
`flipy` and the image exception when lifting nodes. Test a lifted
outline across release and reparenting. Keep image cropping.

Keep compact inks and presence in the kit. Queue only changed states.
Encode the [existing state record](m4.md#outline-and-state-changes)
directly into the ring on emission. Local Home can apply the same
change directly to the store. A retained writer can still change the
crop of an image on press.

### Images

`std.ui.image` shows an image of the program's own: its
pixels in a Memory object, four bytes a pixel, sent to the compositor
once (`send`, which gives the image's name, the hash of its bytes),
drawn in as many boxes as name it (`draw p w h`, a BOX of the image
paint whose source is the whole image, scaled to the box), and let go
when the program shows it no more (`release`). An image that changes
is a new one each time: send the new, describe it, let the old go. The
compositor keeps an image that was let go for as long as a node of
the client's names it, and no longer than the client's next present
after none does (docs/m4.md 3, "A resource is let go by name"), so the
order of the release and the present that shows the next does not
matter and no frame shows a hole. Without the release a client's
images hold room until it has 64 MiB of them or the compositor's
table is full, and the next is refused.

A program minds three things. The compositor refuses what breaks one,
and the kit takes a refusal for a fault of the program's, which ends
it.

- **An image is its bytes.** The same bytes sent twice are one
  image, by one name, and one release lets it go. A program that
  sends an image in another's place lets the other go only when the
  two differ (`std.scene.samename`).
- **A description draws an image only once it is sent, and until it
  is let go.** So a program that makes an image for something it read
  in a description sends it after that description and asks to be
  described again, as the gallery's page does.
- **The old and the new are both the program's until the frame that
  shows the new.** An image of more than 32 MiB is let go and shown
  no more before the next is sent.

[The gallery's Images page](../src/sys/ui_gallery.g)

An image drawn with the program's own GPU device is read back and
sent as any other. The program asks the compositor for a GPU stream
(`std.ui.image.gpu`, before its first frame, once in its life), runs
it beside its window (`std.wgpu.connect`), renders into a texture
(`drawn`) and reads it back (`pixels`) into the Memory object it
sends. The compositor's device and the program's share no texture
(docs/scene.md 3.6), so each image so shown costs its program the
read back and a hash, and the compositor a hash and an upload: about a
millisecond a mebibyte together, which is for a small canvas shown
when it changes and not for a frame a tick.
[What an image costs](measurements/ui-images.md) ·
[The read back](../src/tests/readback.g) ·
[A client that asks for its stream](../src/tests/gpu_ask.g)

A picture that changes often is a texture the compositor shows as the
program draws it, with no read back, hash or description between.
The program makes the texture with its stream's device
(`std.wgpu.shared.make`), names it in its description
(`std.ui.image.show s w h`, a canvas of w by h that shows the whole
texture, whatever the size of either), renders into it and says when a
picture is drawn (`std.wgpu.shared.present`). The compositor draws a
frame with each picture as it comes: the program describes nothing
again and neither waits for the other. A description has four such
canvases at most, 64 MiB of them at 8 bytes a pixel: two that show one
texture are two. For another size the program makes another texture,
names it and lets the old one go. A texture let go stays on screen as
its last picture until the description names another. The pixels are
premultiplied, in linear extended Display P3 (docs/m7.md 6, "Shared
textures").
[The gallery's Live page](../src/sys/ui_gallery.g) ·
[What a picture costs to pass](measurements/ui-shared-texture.md)

- **The stream runs in a coroutine of its own.** A description is not
  made inside the block a GPU stream runs, since a block shrinks no
  global (docs/lang.md, `E022`) and a description does. The gallery's
  painter is a coroutine that takes a number and answers with the
  image it sent.
- **With no stream the program fills the pixels itself.** The answer
  says why there is none: the compositor has no `gpu` cell to ask, as
  a worker's host has none, or every stream is taken.

**Debt:** the ask waits for its answer with the window's messages
unread, so it comes before the first frame.

**Debt:** each image a program makes in a new Memory object, and
each the compositor is sent, spends addresses that Bedrock does not give
back, of 256 GiB a cell (docs/m4.md 3, under "A resource is let go by
name"). Images of a mebibyte, ten a second, end in seven hours.

**Debt:** an image's send and its release are each a message on the
scene's Channel, which holds 16 that the compositor has not taken
(docs/lang.md 4, "Channels across cells"), and the kit does not wait
for room: a program that sends or lets go more than that in one turn
ends at the one too many. One image shown anew at each change is two
messages a frame.
[Images shown and let go beside a compositor](../src/tests/image_churn.g)

**Limits.** The compositor's: 4096 nodes a client, 256 bytes a text
node, a ring of 1 MiB, a scene 32 deep. The kit's: 4096 elements and
65,536 bytes of text a description. Past the elements or the nodes
what was described last is not shown, past the bytes of text the rest
is cut, and the log says so; a
description never ends the program for its length. What is described
last in Home is the thread panel. A column's rows are a list, which
describes the rows in view however many the namespace has; a page's
lines stop while the panel has room, by the count of elements so far
(`sys.home.source`, PAGESTOP), and the page says what it left out. The thread panel budgets both physical lines and wrapped scene packets for
each message, reserving room for the composer. It shows the
newest messages that fit and reports how many earlier messages it omitted.

**Corners.** Windows, rows and chips have a 4-unit radius. The
primary and secondary buttons, bubbles and composer use 6 units.
The browser and inspector meet the pane dividers squarely.

[The scene](scene.md) · [The gallery](../src/sys/ui_gallery.g)

## 6) Home's reach

Init connects Home to the [gateway](m6.md#3-the-gateway). Both the
packaged Home and the [source desktop](source.md#desktop-services-and-authority)
can inspect the instance and edit source. On a confirmed desktop with
a verified gateway and compiler, the editor can also [run a draft](#running-an-uncommitted-draft).
The gateway admits named starts, runtime restarts, binary listings and
controls over other cells only from the packaged Home or the operator.
Only the operator can stage or choose a boot.

A root with `home=` and `gpu=` gives Home the display when it omits
`compositor=`. Init gives Home a receive end for display-owner grants and a send
end for the first-frame acknowledgement. Next comes the gateway record,
then a clipboard channel, an account channel, the vault's control
channel, the writer that opens conversations with the
[llm cell](llm_plan.md), the one that asks the access point for the
[hosting service](#hosted-workers), the [peer port](kvts.md) and, with
that port, a [vault](vault.md) compartment for paired Gardens' secrets,
each only on a boot that has it.
Init authenticates each scene client when it attaches it. Home
borrows the Display and writable inspection object. The gateway keeps its
read-only view. If Home faults, init recovers the loans and restarts Home
and its scene clients through the same desktop recovery path as the standalone
compositor.

Home's UI applies retained-node changes locally. The display loop composes
one bounded frame with the client's original node identities, scroll
positions and clips. The painter draws its rows. Once shown, the same rows
supply input targets and inspector geometry. Frame replies carry the client
tail captured at composition. The previous frame survives through readback.

```mermaid
flowchart LR
  UI["Home UI"] --> Host["std.scene.host"]
  Client["Remote scene client"] --> Host
  Host --> Store["std.scene.store"]
  Store --> Frame["Composed frame"]
  Frame --> Paint["std.paint"]
  Frame --> Pick["Home input routing"]
  Frame --> Tree["Inspection object"]
  Paint --> Present["Home presents"]
  Tree --> Gateway["Gateway reads"]
```

With an explicit `compositor=`, that cell runs the display loop and Home
uses its remote scene channel. Either configuration preserves the home's
store label. The gateway, account and vault endpoints can be absent.

`sys.home.data` asks through `gateway` and holds the answers. Every
request is asynchronous: Home asks, goes on drawing, and describes the
window again when the answer comes. The gateway answers one request at
a time, in the order asked, and the port and the home take turns. The
gateway tells Home between answers when its [live Cell list](m6.md#observing-the-live-cell-list)
may be stale and when the agent port's source
operation wrote the graph, naming the ref or the session it wrote
(docs/m6.md 3). Home then asks again for the cells, or for the changes
of the threads that name it and, when the source it shows was read
there, for that source.

Home selects between scene, gateway and any granted account, vault and
clipboard channels. Source requests return
`MsgSourceOut` and `MsgSourceErr` records followed by `MsgDone` with the
status. Home pairs each reply with the oldest outstanding request.
It handles thread requests (`std.gateway.asked`) and unsolicited events
(`std.gateway.told`) before consulting that queue. A thread request
needs an immediate answer because the gateway waits for its `MsgDone`
before serving Home again. The operation arguments and reply layouts are
in [the G bindings](../src/std/gateway.g), [the agent protocol](../cell/agent.h)
and [the source protocol](../cell/source.h).

### Find a Program

In **Programs → Find a Program**, type `tide` to find Tide clock.
Home searches window entries on the local `main` ref and installed
programs. Local candidates are `main` functions whose signature ends in
`std.start.Grants`. Searching also includes test programs when you type
a query. **Open by Hash** fetches a particular revision for inspection.
Neither browsing nor inspecting starts a program.

```mermaid
sequenceDiagram
    participant H as Home
    participant S as Source
    participant P as Preparation service
    participant L as Starter cell
    participant W as Tide clock
    H->>S: Resolve tide_clock.main on main
    S-->>H: Exact source hash H
    H->>S: Retain H on demand and check entry
    H->>P: Prepare H for std.start.Grants
    alt Cancel
        H->>H: Drop the pending reply
    else Ready
        P-->>H: Prepared entry
        H->>L: Hand off prepared entry
        L->>W: Start with a new scene channel pair
        alt Startup succeeds
            L-->>H: Child handle and scene endpoints
            H->>H: Recheck space before showing the window
        else Startup fails
            L-->>H: Reply closes without a handle
        end
    end
```

**Open on Laptop** uses the selected hash even if the ref moves. Home
checks the argument declaration before launch. The window receives only
scene channels. It gets no file, clipboard or Vault grant. Preparation
leaves other windows usable. Cancelling drops the pending launch, and
a fetch already in progress may finish. A short-lived starter cell waits
for the program to initialize. If an initializer fails, Home keeps the
other windows running and reports the failure in Find a Program.

**Show Source** opens the exact revision. **Keep Offline** retains it
independently of opening a window.
After a restart, choose the installed entry in Programs.

Closing a standalone window ends that window program. A drawing
continues to use the separate `OpenFile` session and view protocol.
Tide clock reads UTC from the wall clock and draws an illustrative
tide cycle. Its sample times are not predictions.

### Try a private version of a window program

From Tide clock, choose **Show Source → Customize**. Name the branch
“South pier”, select `caption` and choose **Edit Definition**. Replace
“North Beach” with “South Pier”, save the draft and choose **Try Privately**.
The original clock keeps running. Each clock has its own scene channels.

```mermaid
sequenceDiagram
    participant H as Home
    participant S as Source
    participant P as Window launcher
    H->>S: Open private-south-pier from saved hash A
    S-->>H: Working tree
    H->>S: Save tide_clock.caption against that tree
    S-->>H: Updated tree
    H->>S: Hash tide_clock.main if the draft still matches
    S-->>H: Exact entry hash B
    H->>P: Check and prepare B with window grants
    P-->>H: South Pier window alongside North Beach
```

Home stores the original hash and entry name in its own persistent
table, keyed by branch name. Source owns the editable definitions.
Reopen the draft in **Sources → Private branches** in the same Home.
Trying the same revision again raises its window. A changed
revision opens separately. **Show Branch** returns to the editable copy,
while **Show Source** always shows the revision running in that window.
**Keep Offline** saves that exact revision even if the draft has moved on.
For a window program, and from a page of source, it keeps the source and
assets, not the binaries.

### Share a function and play a pin

In Source, select a committed function. **Copy Hash** copies its full base58
source hash to the session clipboard without signing in or publishing.
To make the program available to others, press **Share**. Home keeps the
source hash of the displayed row. Home asks the source owner to
publish that hash. Source checks that the selected function can serve as a
program entry, whatever its name. On success Home copies its full base58 spelling as an
eager text item to the session clipboard. A copy failure leaves the published
revision available and is reported separately.
The source owner notifies Home when admission or transfer status changes.
Share offers Retry if the connection fails while the dialog is open.
Keep the author's Garden online while a friend fetches it.

In **Programs → Sketch**, select Original or a tested version and choose
**Share Program**. Check the full hash before **Share and Copy Hash**.
The offer freezes the selected entry even if the private branch advances.
Source shares the reachable program and its dependencies. The recipient
gets no drawing, invitation, private file grant or Agent conversation.

For a Sketch opener, choose **Try by Hash** in Programs. Paste the hash,
check it and choose **Try Once**. Home requests that revision on demand,
checks the retained entry name and prepares it for the exact `OpenFile`
argument. Preparation and transfer leave the desktop available. Cancel
prevents launch even if Source finishes fetching. A successful trial
opens an empty temporary drawing. **Caption → Keep as Copy** saves the
recipient's picture locally. **Show Trial** in Programs returns to the
view or offers cleanup if it stopped. Even after discarding the picture,
select the tested revision in **Programs → Sketch** and choose **Keep
Offline** to retain its software. The default for new drawings stays
unchanged until explicitly set.

For a desktop program in the friend's Source browser, choose **Run by hash...** or **Add by hash...**
and paste the full base58 source hash. Home shows the exact revision for
confirmation. **Run** verifies the source and asset inventory, builds the
program and opens it. Public range data loads as the program reads it.
**Add** installs that revision for offline use and then opens it. The
installed list in the Add dialog reopens those revisions after a reboot.

A fetch can bring up Playbit sign-in. Home keeps the hash and the selected
action through sign-in or a retry. Cancel dismisses the confirmation.
Close or Escape dismisses the sharing dialog while an operation is pending.
A build already requested from the Mac can finish in the background.

```mermaid
sequenceDiagram
    participant H as Home
    participant M as Mac service
    participant S as Source owner
    participant C as Session clipboard
    H->>S: Publish exact selected hash
    S-->>H: Publication status
    H->>C: Copy full base58 hash
    C-->>H: Copy status
    H->>S: Check publisher admission
    alt Run or Try Once
        H->>S: Check confirmed hash and prepare on demand
        opt Publisher needed while signed out
            H->>H: Sign in and retry the same action
        end
    else Add
        H->>S: Preview pasted hash
        S-->>H: Verified local name or cache miss
        H->>S: Install confirmed hash for offline use
        opt Publisher needed while signed out
            H->>H: Sign in for the same Add
            H->>S: Retry installation
        end
    end
    S-->>H: Sharing status changed
    H->>S: Read transfer status
    S-->>H: On demand or installed
    alt Try Once
        H->>S: Check retained sketch.window.main
        H->>H: Prepare exact opener, create and recheck blank trial
        H->>H: Start with a fresh grant to the trial
    else Desktop program
        H->>M: Run pinned hash
        M-->>H: Started compositor client
    end
```

## 7) What the system does not answer yet

With no gateway on its line Home shows `sys.home.sample`, the design's
screens as far as Home draws them, which is where the design is worked
on. With a gateway it
shows what the system answers and leaves the rest out:

| the design shows | Home on a system shows |
|---|---|
| the cells as a tree of ownership | one level: the inspector's record of a cell names no parent |
| at a cell's right, what it follows | nothing: a cell does not know a ref |
| an application's presentation | a separate window for a scene client, with a stand-in for sample clients |
| a play button over a paused cell's picture | the picture dimmed alone: the compositor draws a client's picture under no node of the home's |
| a button's name in a chip under it, over the card | the name in the toolbar's row: the kit lays boxes out in flow and draws none over another |
| when a cell started, its CPU and memory | the program's memory usage and limit, including the cell that owns the share. Start time and CPU usage are unavailable. |
| a cell's persistent roots and its log | a gateway serves recent console output, including after exit. For a program that init started, [reuse of the slot](m6.md#6-the-inspector) does not end that at once. Persistent roots are unavailable. |
| Reload and Fork | neither: nothing answers them |
| Terminate in Pause's place while ALT is held | Terminate on a paused cell alone: the kit gives a program no key's release, so it cannot tell that ALT is held |
| a node's Reaches | nothing, without a gateway too: no operation of the source cell gives it |
| the cells that run a definition | for a program and its `main` only: the cells a run started under its name |
| a namespace's hash and edges | its comment and its definitions: `show` and `find` take a definition |
| the cells as they are now | Home [refreshes the live list](m6.md#observing-the-live-cell-list) on membership and pause changes, including cells another cell starts. Short-lived workers can come and go between scans. |
| running instances | [Account membership](../ap/guest.md#instance-discovery) supplies connected peers. Only “This instance” expands into cells. The top bar shows the admitted account’s display name or confirmed email. |
| when a thread was last written to | "Just now" within a run, nothing after a restart: Home does not persist the thread timestamp |
| whether a thread's source checks, and its source's hash | neither: no operation asked of the graph says so of a ref |
| the cells that run a thread | none: a cell follows no ref |
| a thread's change built and run before it lands | Run on a program's page or its `main` builds the program in Garden at the selected session, ref or `main` and starts it under `<program>@<where>`. The page shows "Building..." while its request is queued, compiler diagnostics on failure and its running cells with Stop. |
| an agent's question as a card with the action and Not now | the message alone: an agent asks in words |
| what was selected, kept with a message as its context | the message's first words: "About `<full name>`: ", or "About cell `<n>`, `<label>`: ", which is what an agent reads |
| a definition 8 namespaces deep, or a full name past 128 bytes | not selectable, or cut: the language allows both (`lang/ast.h`), Home's tables hold less |
| a merge that conflicts, resolved | a note in the thread that it needs a person: Home opens no merge session |

Further design work includes Data's pages,
the choice of agent per thread and
Ctrl-Alt-Space to switch display holders. Representing a thread and
its ref as one graph object also remains open. Home currently derives
the ref name from the thread number (section 3).

### Opening work and programs

[Drawings in Home](running.md#drawings-in-home) is a local first step.
The [installed root](../src/sys/garden.g) selects
[`sys.home.session`](../src/sys/home.g), which opens Drawings in Home's
workspace. The packaged entry `sys.home.drawings.main` opens the same
browser in its own workspace. Home uses one of the seven scene slots. Up to six drawings
can each have a window, an input stream and an owner.
Other scene clients share those six slots.
A window keeps its slot, width and pen as focus moves.
Browsers and Project Tools can move independently of the drawings.
The launcher mounts a private, persistent `sys.fs` child under its own named store.
Drawings and Desktop are directories on that volume, with room in this
browser for 128 entries together. This entry can be replaced by a G
launcher with a grant to an existing volume when one is available.

While the local file service starts, Home shows its current step and
elapsed time. Programs, Sources and the rest of the outline are browsable.
After a complete listing Home remembers names, folder membership and file
IDs for this volume. Those labels appear on the next start. Home waits for
the live listing before offering file actions or reporting availability.

Up to three file browsers share a catalog in Home's scene. Each owns
its root, selection, outline, sidebar visibility, name field and 32
visits. A visit records both the root and the selection. Widening the
root leaves the selected file in the inspector. The window that issued
a file operation receives its result even if focus changes in the
meantime. Directory entries are identified by file ID across
renames and listing changes. An alias has its own row and points to
the original session. Sessions lists the originals once.

#### Hosted workers

With an access point that offers [Playbit's machines](machines_plan.md#26-playbits-cloud),
**Instances → Playbit Workers** shows the acting account, the worker's
size, the ten-minute limit, the test and the project that gets the
result. **Run Test** counts only when a person presses it. Without such
an access point the page has no link and everything else in Home is as
before.

```mermaid
sequenceDiagram
    participant P as Person
    participant K as Home's keeper
    participant T as Tool cell
    participant S as Hosting service
    P->>K: Run Test
    K->>K: Read the test's source and build it at main's root
    K->>K: Commit the job with its request IDs
    K->>T: Start with one compute grant
    T->>K: Acquire
    K->>S: ACQUIRE through the AP client
    S-->>K: Allocation, ready boot
    K->>S: CONNECT, push the binary
    T->>K: Run
    K->>S: LAUNCH by the binary's hash, once
    K->>S: OUTCOME until it is final
    K-->>T: Result
    T->>K: Release
    K->>S: RELEASE, then the final usage
    K->>K: Save the result in the project
```

`sys.home.workers`, the keeper, alone talks to the
[service](hosting.md) and changes jobs. It commits a job before each
request that could start something. A job keeps its account, request IDs,
allocation, boot, the root it was built at and the binary's hash. After a
lost answer the keeper asks for the outcome with the same IDs under the
same account. It never sends a launch twice. An outcome that nobody knows
reads differently from a refusal, which says that nothing was started.
A job also keeps what the `-- run:` lines in the test's source say, read at
the root that was built. **Passed** means an exit with 0 and just that
output, without Bedrock's own lines. An exit with 0 after other output reads
**Printed something else**. It reads **Ended with code 0** when the source
has no such lines, or when not all of the output is known: a result holds
the last 2 KiB, and the service can lose it. The result then says so and
does not call it empty. Another account sees neither the job nor its worker,
and the first one picks its job up again when it signs in.

The tool gets a [`std.compute.Grant`](../src/std/compute.g), a bounded
Channel that is good for one worker and one run. It names no account,
size, program or duration, and a second or concurrent request gets a
refusal. Closing it releases the worker. Home keeps the account, the
service, raw administration and the choice to spend.

The list of workers is the service's, separate from the instances that
signed in to the account. It includes those of the person's other Homes,
and a row is an allocation and its boot, not a name. **Stop** names both,
so it does nothing to a later boot. A worker that is still starting shows
no boot, and **Stop** then ends whichever boot it has. Looking wakes no
machine and keeps none running. Home talks to the service only while a
page shows workers or a job is unfinished.

**Instances → This instance → Running Cells** lists the local cells.
Select one to inspect it in the right pane, or open Running Cells in
another browser to compare two runs. Each inspector keeps its own log
and clear position. Back and Forward follow the original cell number
and incarnation. If another run takes that number, the old visit shows
that it ended. Home verifies the slot again after reading capabilities
because the gateway addresses that request by number alone.
Refresh from the title or inspector reads the cell again. When the
gateway returns more than 64 capabilities, the inspector shows the
first 64 and the total count. If the reply exceeds the gateway's
buffer, the inspector shows **Unavailable**.

**Inspect Cell** in a scene client's caption selects that run in a
browser. **Show Window** returns to its rail or fullscreen space, or
reopens a hidden client. **Show Source** opens the revision for a
client launched by source hash or a recorded namespace preview.
For a named run such as `tide_clock.main@main`, **Browse Current Source**
resolves the entry at the named location when clicked. That location
may have changed since the program started.
Private window programs use local scene IDs. Home cannot yet match
those IDs to cell incarnations. Their caption menu still opens the
exact source.

The installed desktop can inspect cells. The packaged Drawings browser
also offers **Pause** and **Resume** for cells the gateway allows it
to manage. Children sharing Home's memory budget, including the Personal
file service, stay view-only. Pause first, then choose **Stop...** and
confirm to end the cell and its children. Closing an inspector leaves
the cell running.

**Option-Command-Space** opens [Settings](../src/sys/home/settings.g)
in the primary browser. Network, Storage, Date & Time and Account are
children of Settings in the outline. The Settings page also links to
each child so they remain accessible with the sidebar hidden.

**Caption → Sources** opens the source graph in the same two-pane browser.
Choose **Garden → Refs → main → tide_clock → next_high**. Open the
definition in another window, select `caption` there and use Up to widen
the root. Each window keeps its own selection, code page and navigation
history. **Reveal in Home** selects the same node in the first browser.

Home checks the project's known refs (`main`, `stable` and `upstream`)
and lists those with a commit. It reads namespaces on demand. Refresh
checks for new heads. Visiting an earlier selection still shows the
commit from that visit. Private branches return to their editable
Source windows. **History** under a ref lists commits from the selected
snapshot. Open any commit to browse the code at that point. **Garden**
lists branches merged into main, newest first. Open one to read the
conversation and its history.

On the current **main** or **stable** ref, **Edit prelude...** opens
the root namespace. **Edit namespace...** on a namespace or one of its
definitions resumes that ref's [draft](#editing-a-namespace). A draft
based on a different commit needs review in Project Tools. Older
snapshots and upstream stay read-only.

Choose **Review Promotion...** on main or **Compare with main...** on
stable. The comparison uses the displayed main commit. **Promote to
stable** merges that commit into stable, creating the ref on first
use. Home checks stable again before requesting the merge. A later
advance of main cannot change the commit being promoted. Existing
drawings and the selected system build keep their revisions.

Under **Instances → This instance**, **Review System...** reads
the commit at main for [operator review](running.md#boot-home-from-a-local-g-root).
The operator chooses whether to stage and boot it.

Select **tide_clock** or **tide_clock.main** and choose **Run Snapshot**
to open a window at the displayed commit. The browser uses the entry
hash from the namespace listing. It offers Run for a direct `main` taking
`std.start.Grants`. The Programs launch path checks that type before
preparation. To run a later commit, open it in History first. Saving a
draft does not change which snapshot runs.

Pressing a definition starts reading its body before the click completes.
Browsers share recent short definitions from the same immutable snapshot.
Selection and pagination stay local to the window. Refresh requests a
fresh read of the selected definition. For namespace or definition reads
taking at least 100 ms, Home logs its queue time and the gateway round trip.

**Sources → Agent Branches → New Conversation** starts a thread from
`main` on the first Send. The message stays in Home while disconnected.
An agent can read it when it connects. Each conversation keeps its own
unsent reply in memory while switching branches and windows. Only sent
messages survive a restart. A private trial is a separate Source session.
Starting a conversation does not grant an agent that trial.

Each Agent branch has four views.

- **Agent** shows the conversation, activity and an inline preview when
  a single definition differs from main.
- **Changes** compares the working session with main while the session
  is open, then the branch ref with main. Select a changed definition
  to compare the text between the common leading and trailing lines.
- **Code** opens a read-only snapshot pinned on first access. Use
  **History** to open a later commit without changing that snapshot.
- **History** follows first parents. A commit opens its own tree in the
  browser. The conversation link returns to the same draft.

**Sources → Agent Branches → New Branch** starts a branch from main
without sending a message. The branch can be edited with no agent
connected. **Project Tools** still opens the older project editor.

Choose **Code → tide_clock → caption → Edit Draft**. The editor reads
the working session. Edit and Commit resume it at the current branch
head when clean and preserve saved edits and pending merges. Its contents
can differ from the pinned Code snapshot. **Save Draft** updates just
that definition. If the session changed, the editor keeps the unsaved
text. **Changes** also opens the editor for a changed definition.

**Run Draft** opens the saved branch version in a separate window.
Choose it after saving an edit started in **Code**. From **Changes**,
return to Code and select the program’s namespace or one of its
definitions to run the saved draft. The namespace in the snapshot
must have a window entry. Home checks the saved session before resolving
that entry, then uses its exact program hash for preparation. With no
session open it resolves the entry at the branch's head. This opens no
session and leaves both branch and main commits alone.
Cancel stops the launch. Running the same revision again raises its
window. A different revision gets another window.

The **Running draft** row follows the rightmost preview of that program
on this branch. **Show Source** there or in the preview's application
menu opens its read-only revision, including after another edit.
**Show Branch** returns to the editable work. The short revision in the
window title distinguishes previews in the **+** menu.

```mermaid
sequenceDiagram
  participant B as Home browser
  participant S as Source
  participant L as Window launcher
  B->>S: Read thread-2-work or use the last save receipt
  B->>S: Resolve tide_clock.main if the session still matches
  S-->>B: Program hash H
  B->>L: Prepare H and open a new window
  B->>S: Save a later edit to thread-2-work
  L->>B: Show Source for H
  B->>S: Read the program pinned by H
```

**Commit** reviews the working session and commits all its edits to
the branch. Source checks the session's ref, base and tree on read,
save and commit. **Merge** shows the branch commit and the differences
from main. Home rechecks the branch and merges the reviewed commit by
ID. A working session must match the reviewed commit’s entire tree,
even if its base differs. A pending merge blocks this operation.
If Source reports a new head or draft during the merge, Home leaves
the thread open for review. The automatic merge applies to the current
main. It does not replace a running application or update existing
drawings.

**Discard** ends the conversation and archives the branch without
merging. The ref, saved draft and messages remain available. Neither
closing the editor nor cancelling a review discards the branch.

```mermaid
sequenceDiagram
  participant B as Home browser
  participant S as Source
  B->>S: Read thread-2-work on thread-2
  S-->>B: Base and draft tree
  B->>S: Save tide_clock.caption if the draft still matches
  S-->>B: Updated tree
  B->>S: Review and commit that draft on thread-2
  S-->>B: Branch commit C
  B->>S: Compare main with C
  B->>S: After confirmation, recheck head and working tree
  B->>S: Merge C into main
  B->>S: Check for concurrent work before closing the conversation
```

```mermaid
sequenceDiagram
  participant H as Home browser
  participant T as Home thread store
  participant S as Source
  H->>T: Send first message from main
  T-->>H: South Pier, thread 2
  H->>S: Compare main with thread-2-work
  S-->>H: Modified tide_clock.caption
  H->>S: Read both definitions
  S-->>H: North Beach and South Pier
  H->>S: Read history after commit
  S-->>H: Commit IDs and messages
  H->>S: Browse the selected commit by ID
```

```mermaid
sequenceDiagram
  participant B as Browser
  participant S as Source
  B->>S: Resolve main
  S-->>B: Commit A
  B->>S: List tide_clock at A
  S-->>B: Names and kinds
  B->>S: Read tide_clock.next_high at A
  S-->>B: Definition
  B->>S: Refresh main
  S-->>B: Commit B
  B->>B: Keep open visits at A and offer B under Refs
```

#### Several versions of one project

A project appears beside Personal under File Systems, with a row for
each version. A version is a branch or one exact revision. Every version
has its own files, though a file keeps its number in all of them, so Home
names the version beside each file and in the title of each window.

**New Branch...** on a version's page starts from exactly what that
version shows: the last save of a branch, or the revision itself. If
somebody saved since Home last looked, no branch is made and the prompt
asks the person to look first. Text not saved yet stays in its window,
and the prompt says so. **Rename...**
and **Close...** act for everybody who has the project. Saves of a closed
branch stay in the project's history. Every project has Main, listed
first, and it cannot be closed. The page says who sees a save, which is
everybody who has the project, and names no one, since Home is given no
list of people.

A branch is an entry in the
[project's own directory](file_system.md#branches-of-a-project), so Home
keeps no list of its own. A cell for each project holds its root, reads
that directory and makes these changes. A slow project therefore keeps no
other waiting while Home lists it. While one of its pages is on screen
Home looks again every two seconds, because a wait covers one file and
there is none for a directory. A project that has not answered yet is
asked as often, and File Systems names it. Home shows eight projects and
127 versions of all of them together, and File Systems says when a
project has more. A closed
branch and an opened revision count until Home starts again.

Open Cove in Main, then its alias First in Draft. Two drawings run, since
an open window belongs to the pair of version and file. Opening Second,
another alias in Draft, raises Draft's window. The text editor follows
the same rule. An exact revision shows a picture or the beginning of the
text and starts no program.

```mermaid
flowchart LR
  M["Cove in Main"] --> A["Main, file 2"]
  F["First in Draft"] --> B["Draft, file 2"]
  S["Second in Draft"] --> B
  P["Cove in Before the edit"] --> C["Read-only picture"]
  A --> W1["One window"]
  B --> W2["Another window"]
```

**Copy Branch Link** follows a branch through later saves and a new
name. **Copy Revision Link** always leads to the same bytes. The two are
spelled differently.

```text
garden:1/branch/12/100/<project>
garden:1/revision/<revision>/100/<project>
```

**Open Link...** on the project's page takes either. A link grants
nothing. Home looks only in the projects it was given, so a branch it
cannot open, one that was closed and one that never was give the same
answer. A closed branch keeps its number, and a new branch that takes
its name does not get its links. A revision link opens even when no
branch shows that revision any more. Home asks the project for it first,
and adds its row only when the project has it.

An open keeps the version it was asked in and Home holds the selection
until it finishes. Home checks its access again after each wait, before
it joins an open window or starts a program. Losing access to a version
stops new opens there. Windows already open keep the session they were
granted.

**Conversation** under a branch belongs to that branch's ID. Rename
Draft to Harbour, or the conversation to Evening light, and the two stay
together. Text not sent yet stays with its branch too. The conversation
is stored like any [thread](#3-threads) but has no ref and no session in
the source graph, so nothing is derived from its number. It stays
readable when access to the branch ends. A new branch that takes the
name starts an empty one. Agents can read it, and write to it while Home
may open the branch. A message waits for one only while
[agents may edit the branch](#agents-in-a-projects-branch).

```mermaid
flowchart LR
  T["Thread 2<br/>Evening light"] -->|"project and branch 12"| H["Harbour<br/>was Draft"]
  N["Draft, branch 19"] -.->|"no thread yet"| E["Empty conversation"]
```

Anna's page says whether Main has everything that was saved there.
**Review Changes...** looks once more, then compares exactly those saves with Main
and opens a row under Anna, the review. The review is stored in the project
([sys.review](source.md)), so it is there after a restart and on every
computer that has the project. Home keeps only what is on screen.

- **Questions** are what both sides changed. Each shows Main's text,
  Anna's and the result's. **Use Main** and **Use Anna** put that side's
  text into the result. **Keep Result** answers with exactly the text
  shown. An edit since then asks again.
- **Changes that need no answer** are already in the result.
- **What Source could not check** is a question too. It has the compiler's
  message, which is not always all: a missing name stops the check before it
  finds other errors. **Keep Result** takes exactly the files that the result
  has then, and a later save asks again. When a version cannot even be read as G, no
  definitions can be compared. The review then goes file by file and says so.
- **The result** is a branch. Its files open, run and save like those of
  any other version. A save there is judged again by itself.
- **Compare Again** takes in what somebody saved in Main meanwhile. The
  earlier answers stay.
- **Apply Changes** makes Main show the result that was judged. It needs
  every question answered and a Main that has not moved. A save in the
  result that has not been judged yet is judged first, and the person
  finishes again. Programs that run, and the installed system, stay as
  they are.

```mermaid
sequenceDiagram
  participant B as Ben, in Home
  participant W as Review's cell
  participant S as Source
  participant P as Project
  B->>W: Review Anna as of A3
  W->>P: keep A3, Main and their common start by revision
  W->>S: compare the three, through Home
  S-->>W: plan and questions
  W->>P: write the result, a branch
  W-->>B: 2 questions
  Note over P: Anna saves A4. The review still names A3
  B->>W: Use Anna for one, Keep Result for the other
  B->>W: Apply Changes
  W->>P: Main shows the result, if Main is still what was compared
  B->>B: Anna's page: Main does not have the latest saves from here
```

A cell of its own runs the one review that Home works on. When another
window shows it, **Compare Here** moves the work to this window's review.
The cell has the project's root and no way to Source. Home copies each of
its questions, checks that the copy is one whole comparison and passes
that on. The page has room for at most 48 rows. Open questions come first,
and answering some shows the next.

Two things stop a review: an alias among the project's files, and a file
with several versions in one branch. The page names the file and the
version that has it. **Show File** leads to such a file's page. A review
cannot be discarded yet. After Anna's branch was closed its unfinished
reviews stay under its row. A Home that never saw the branch open calls it
**Closed branch 12**, by the number that it has on every computer.

**Try It** on a version's page looks once more, so that a save from a moment
ago counts, then builds exactly those files and starts the program in
them. With several programs it asks which. A version that does not build starts
nothing and changes nothing. Its page and its conversation say so, with what the
compiler said, until the next **Try It**. After a newer save they say only that an
earlier one did not build. A program that crashes, or ends with another code than
0, says so on the same pages until the next **Try It** there.
**Try It** on a G file's page starts that file's `main`, which needs only the
files it uses. In a large project it can start although something else there
does not build. A file with several versions, or one that is not on this
computer yet, still stops it. The page says how it went, and the branch's page
has all that runs.
Main, Anna and a review's result can run side by side. A later save
changes none of them, and the page then says that an earlier save is
running. **Its Files** opens the exact revision a running program was
built from. **New Branch...** there starts a copy of your own with the
project's history behind it, as [an update](source_plan.md#editing-a-constant-in-one-file)
needs later.

```mermaid
flowchart LR
  A["Anna, revision A3"] -->|Try It| P["Running program"]
  P -->|Its Files| R["Revision A3, read-only"]
  R -->|New Branch| M["My copy"]
  M -->|Try It| Q["Tried beside the first"]
  M -->|Review| T["Main"]
```

A program started this way gets a window and temporary storage. It gets
no access to the project it came from. The person edits in a program that
Home gave that one file, and only the review writes to Main. Finishing a
review replaces no running program. Choosing one as the replacement for
an installed program is a separate step that Home does not have yet.
Home knows what it started until it starts again.

Ann and Ben change `notes.txt` on one branch while they cannot reach each
other. Once they meet again the project has both saves and the file has no
text of its own. The branch's page lists every such file, also one in a
folder. A review stops at any of them, and **Try It** at one that is G source or
that a constant names. The file's page shows each version with its time and
size, in the same room and with the same buttons. Home does not say which is
newer or better. Their order comes from their bytes, so it is the same for
everybody.

```mermaid
sequenceDiagram
  participant H as Home
  participant P as Project's cell
  participant F as Project
  H->>P: the versions of notes.txt on Anna
  P->>F: every current save of the file
  P-->>H: Ann's text, Ben's text, and revision R that has both
  Note over F: Cleo's save arrives
  H->>P: keep Ben's, if the file still is at R
  F-->>P: it is not
  P-->>H: somebody saved since
  H->>P: the versions of notes.txt
  P-->>H: three texts, and revision S
```

- **Keep This...** saves that version again, whatever kind of file it is.
- **Edit This...** opens the text editor with that text. Saving there
  settles the file even if the text is unchanged. When the file is already
  open there, the editor asks whether to keep the draft.

Either is one save that names the versions it was shown, so it replaces
those and no others. The rest stay in the project's history. A drawing can
be looked at first as the one save that it was. Of any other file that is
no text the page says so, and shows its time, size and the beginning of its
hash. People who saved the same bytes made one version. Home shows up to
four versions. Of a file with more it shows four of them in no set order,
and it settles none.

What was saved apart on a branch has no one revision, also when nobody
changed the same file. The next save in any of its files joins it. Until
then the branch cannot run. When more than three were made apart, it cannot
be reviewed either, and in Main no branch can. The page then says which
branch needs that save.

A laptop that was offline can bring saves for a branch that was closed
meanwhile. No branch has them, so the project's page says so and File
Systems notes **Late saves**. **New Branch...** there opens the revision
that holds them and starts a branch from it. After that the notice is
gone. Nothing else ends it. Home names the closed branch if it showed it
since it started, or if the branch has a conversation, and otherwise gives
only its number. It shows eight such branches of a project
at a time.

##### Work in progress

My Garden begins with **Work**: up to five branches of the projects on this
computer, each with one line that says how it stands. A press opens its
conversation. Home stores nothing for this. It reads the conversations, the
requests and the reviews that it keeps anyway, so a restart changes nothing.

| The line says | When |
|---|---|
| Asks you to review its changes | An agent asked, and Main does not have that version |
| Your review is not finished | A review of the branch was begun |
| Your message waits. Agents cannot open this branch | Nobody let agents edit it |
| What the agent does now | Agents may edit it and one says what it does |
| Waiting for an agent | Agents may edit it and a message has no answer |
| The last message, or "No messages yet" | Otherwise |

They stand in this order, and within one line the branch that was written in
last comes first. Main has a row only while it has a conversation, or when its
project has no other branch.

**New Conversation...** asks what to change. Home starts a branch from what Main
has saved, names it after the first words, and puts the message into its
conversation. A number tells two branches with the same words apart, and
**Rename...** on the branch's page gives another name. Everyone who has a
shared project sees the name, and the prompt says so. The message stays on this
computer. If the prompt is canceled while the project makes the branch, the
message waits unsent in its conversation. It lets no agent in. The
button is in **Work**, where it means the project of the first row and says
which, on a project's page and on Main's.

```mermaid
flowchart LR
  B["Ben: draw a cloud"] --> N["New Conversation... in Weather"]
  N -->|"Main at M7, name: Draw a cloud"| P["the project's cell"]
  P -->|branch 4| H["Home"]
  H -->|"draw a cloud"| T["the conversation of branch 4"]
  T --> W["Work: Weather / Draw a cloud"]
```

##### Agents in a project's branch

**Let Agents Edit** lets agents list, read and save the files of one branch.
It is on the branch's page and beside the message box of its conversation.
Main and an exact revision do not offer it. Both places say what follows
from it. Garden's agent service runs Claude Code
on this Mac, which sends what it reads to Anthropic, as another agent
sends it to its own maker. Before the grant no file of a project leaves
Garden this way, and neither do the name and the messages of its
conversation.

While the grant stands, a person's message in the branch's conversation
waits, and the agent service starts the agent for it. The G model answers
no project's conversation.

```mermaid
sequenceDiagram
  participant B as Ben
  participant H as Home
  participant P as the project's cell
  participant A as agent, on the Mac
  B->>H: Let Agents Edit, on Evening
  B->>H: "say Good night instead"
  A->>H: threads
  H-->>A: thread 2, 1 waiting
  A->>H: read app.g, thread 2
  Note over H: thread 2 belongs to Evening#59; is it still granted?
  H->>P: read app.g in Evening
  P-->>H: the text at revision r1
  H-->>A: the text, r1
  A->>H: save app.g over r1
  Note over H: asked again
  H->>P: save it if app.g is still at r1
  P-->>H: r2, or a conflict
  H-->>A: r2, or read it again
  A->>H: say "It says Good night now"
```

An agent names only the conversation. Home looks up the project and the
branch from it, and asks for the grant at every request, so **Stop
Agents** works at the next one. During a read it also ends what has not
gone out yet. A save that the project had already begun may still land. A
grant is a project and a branch's ID, kept in Home's store. It
survives a rename and a restart. It ends when Home sees that the branch
was closed, and a new branch with the same name does not have it. Home
keeps 64.

The conversation has the rest of the work within reach. **Try It**, **Files** and
**Review Changes...** are above it. After the last message come what an agent asked
a person to review, the newest test result, and the branch's reviews that
are not finished. All of it is the state that the branch's page shows, and
survives a restart. An agent names itself, so that name has a line
of its own there and is never in what Home says. What an agent writes scrolls
above the message box, so it cannot move **Stop Agents** or **Stop Tests**.

The work runs in the project's own cell. Each path starts at the branch's
root and cannot leave it. A save names the revision that the agent
read, and with none it makes a new file. A new name of a G file that Source
would refuse every build for is refused here, since nobody could take the
file away again. A save arrives in pieces, is held in memory and replaces the
file at once after the last piece, so one that is cut off changes nothing. A
file is at most 4 MiB, which Garden's longest text needs. An agent cannot
read a file with several versions until a person settles it on its page. An
agent that may edit cannot run anything. It cannot delete a file, or make,
close, review or merge a branch.

A harness takes only so much text in one answer, 25,000 tokens in Claude
Code, and `src/tests/ui_edit.g` with its 64 KB is more. So an agent can
read some lines of a file and replace one piece of it. `garden mcp`
does both on the Mac, over the requests above. It reads the whole file,
finds the old text, which must be there exactly once, and saves the file
over the revision it just read. What somebody saved before that read
stays, and a save after it makes a conflict. A part comes without a
revision and an edit gives none, so a part cannot be saved over the whole
file by mistake.

A read, also of a part, a save and an edit give the whole file's
[Blob ID](lang.md#blobs). Edit `src/std/paint/blend.wgsl`, and `BLEND` in
`src/std/paint.g` still names the old bytes, which the program then uses
without a word. The agent finds the old ID there and puts the new one in
its place. A constant that names a path needs no change.

**Let Agents Run Tests** is a permission of its own. The same two places offer
it once agents may edit the branch, and take it only from a person. It lets an
agent build the branch and run one program from it, 20 times in all. The
page shows how many are left, and a person can allow 20 more when none are.
A run gets one minute, 256 MiB of memory and storage that is thrown away.
It gets no window, file, network or account, so it works offline. Home runs
one at a time, for all projects together. **Debt:** nothing limits its share
of the processors in that minute.

```mermaid
sequenceDiagram
  participant A as agent, on the Mac
  participant H as Home
  participant W as the run's cell
  participant G as gateway
  participant T as tests.greeting.main
  A->>H: tests of thread 2
  H-->>A: Evening is at A3, 20 runs left
  A->>H: run tests.greeting.main at A3
  Note over H: both permissions, still A3, a run left?<br/>19 are left now, and run 1 is kept
  H-->>A: run 1
  H->>W: the program and A3
  W->>H: exactly A3's files, for Source
  Note over H: both permissions again
  H->>G: start it without a window
  G->>T: one minute, 256 MiB
  Note over A,H: somebody saves A4. Run 1 stays with A3
  T-->>H: its log and its exit code, from Bedrock
  A->>H: run 1?
  H-->>A: passed, at A3
  A->>H: ask for a review of A3
```

An agent names its conversation, a program and the revision that the branch
is at. Home finds the branch from the conversation. It looks once more, so
that a save from a moment ago counts, and refuses a revision that the
branch has left. Both permissions are checked when the request comes, when
the branch has been looked at and before the program starts. A program and
its assets come from that one revision. The result names the revision, the
SHA-256 of the files that were built, and the revision that the branch
shares with Main.

| How it ended | What Home says |
|---|---|
| Exit code 0, and it printed what the `-- run:` lines in its source say | Passed |
| Exit code 0, and its source has no such lines | Ended with code 0 |
| Exit code 0 and other text, another code, or a crash | That, with what it printed |
| It did not build | Did not build, with what the compiler said, also when the compiler itself failed |
| It was stopped, by the agent, a person or the clock | Stopped, and after one minute if that was why |
| Home ended first, or another cell took its place in Bedrock's log | Result lost. That is no failure, and Home does not run it again |
| It was built and not started | Not started, and why |

What a program printed is in Bedrock's log of that cell, with how it ended.
Home reads both at once, and only for the cell it started. The log has the
last 32 pieces of what was printed, each at most 256 bytes, and Home compares
all of them. A program that prints more never passes. A result has the last
2 KiB of it. Home keeps 16 results, for all projects together. A
later save changes none of them, and the page says **an earlier save**. It
shows the newest four until **Show All Tests**. **Its Files** opens the
revision that was run.

A result also names the G files that its build read and that are not in G's
standard layout, the one that `lang fmt` writes. That is a note. It changes no verdict,
and nothing formats a file by itself, neither a save nor a review. Say an agent
saves `src/tests/a.g` with an extra empty line and tests it. The test passes,
and the result says `src/tests/a.g`. A build of Git's tree formats its G files,
so a commit made from that version would change with the first `gmake`. The
agent saves the file in the standard layout and tests that version before it
asks for a review, since a reviewed version stays exactly what was tested.

**D0 target.** Show [the supervisor's verdict](system.md#judging-a-test)
for this revision in the conversation and review. Keep the reason for an
incomplete run visible. Truncating diagnostics alone should leave the
verdict unchanged. The rules above still apply to today's runs.

`garden_thread_layout` tells the agent what that layout is. It takes the
file and the branch's revision, and answers with edits, each a piece of text
to replace and what to put there. For `src/tests/a.g` that is one edit,
which takes the empty line out. Where many edits would be as much work as
saving the file, the answer has the whole text. The agent saves it with the
same tools as any change. The answer also has the Blob ID of the file in the
standard layout, which the last save has to give.

Layout needs every name that the file uses, so Source reads all the G files of
that revision, as for a test. It builds nothing and uses no run. A file among
them that does not parse, or a `use` of something that is not there, is an
error that names the place. A plain name of nothing is left as it is written,
as `lang fmt` does, and a build says so. An agent needs the same permission as
for a test, and Home does one or the other at a time.

```mermaid
sequenceDiagram
  participant A as garden_thread_layout
  participant H as Home
  participant W as a cell
  participant S as Source
  A->>H: src/tests/a.g at revision R
  H->>W: R, src/tests/a.g
  H-->>A: working
  W->>S: R's G files, tests/a.g
  S-->>W: tests/a.g in the standard layout
  W-->>H: the bytes, in a Memory
  A->>H: src/tests/a.g at revision R
  H-->>A: the bytes
  Note over A: compares, and gives the agent edits
```

Source compares the files once they have all been read and checked, before it
builds the program. A set that does not get that far has no note. The note has
at most 512 bytes of paths, and the count of all such files. It covers
only the files that the build read, below the folder with the `bindings`, and
is no report on the whole project. The
[generated](source.md#c-content-leaves) `sys.platform` is not among them. That
can only keep a name in it that is longer than it needs to be from being noticed.

```mermaid
flowchart LR
  F["The version's files<br/>src/tests/a.g"] --> S["Source"]
  S -->|"1 file: tests/a.g"| W["the run's cell"]
  S -->|"the program's hash"| P["the program"]
  W -->|"1 file: src/tests/a.g"| R["the result"]
  P -->|"passed"| R
```

**Stop Tests** takes the permission back and stops a running program. So do
**Stop Agents** and closing the branch. A permission that was taken back
does not come back with the other one. **Stop This Test** ends only the
program. The gateway holds the program to its minute even if Home does
not, and stops it when Home ends. Bedrock stops every cell that the program
started in the same step as the program's own first cell. A program that
passed can have had such a cell crash without saying so, since the result is
of its first cell.

The permission is looked at when the agent asks, when the files are read and
when Home sends them to be built and started. Taken back later than that, a
program that was already being built starts and is stopped at once. While
Source builds something else a stop waits for it, at the most until the
program's minute is over. While init itself waits for a build that somebody
asked for on the agent port, the minute waits too.

An agent can ask for a review of a revision that was tested on the branch.
The request has that revision, the one it shares with Main, one run and a
message, and never changes. A later request for the branch replaces it. The
run is the last at that revision unless the agent names another. The page shows
the message with the run's result, and says when there are newer saves. It also
says how many other runs at that revision did not pass and names the last of
them, among the results that Home still has. Say `tests.edit.main` passed as
run 4 and `tests.panel.main` crashed as run 5. The agent names run 4, and the
page shows that one and **Another run at that version did not pass:
tests.panel.main, Crashed**. **Review These Changes...** opens a [review](#several-versions-of-one-project)
of exactly that revision, whose page shows the results at it. When Main has
other changes, what the review puts together is not what was tested, and the
page says so. The request is over once that review is finished or finds
nothing to review, Main has everything from the branch, or the branch is
closed. Only a person opens, finishes or merges a review. The tools give the
request and the results only while both permissions last, so read them before
**Stop Agents**.

An agent that the service starts for such a conversation has these tools,
the conversation's own and `garden_src`, which only reads
Garden's own source there (`garden mcp project`). It cannot press
buttons or start other programs. Without the first permission the agent port
says only that such a conversation exists and how many messages it has.

In a conversation about Garden's own source the agent also has
`garden_input`, with which it can press what a person can, except **Let
Agents Edit**, **Let Agents Run Tests** and **Allow 20 More**. Home ignores a click there if an agent, or another program
that uses the agent port, pressed or let go any mouse button since all
of them were up, and says so on its console. A click from the Mac's
window, a mouse or a touch screen counts, and so does one in an
[`input=`](m5.md) script that whoever boots Garden names. **Stop Agents**
takes any click.

The **Share** that answers **Share with Ben...** is guarded in the same way. **Open
Here** takes any click, since nothing that was in this Garden before leaves it.

**Debt:** this guards the buttons that give something away. Such an agent can
still change what is on screen before a person clicks. It can also move the pointer, which a
mouse on the computer itself shares, just before a person clicks without
moving it. A click in the Mac's window brings its own place. Who can boot
Garden or replace its Home decides what it runs.

`garden thread export <thread> <directory> [<revision>]` writes all of the
branch's files to a new directory, and says which revision they are. With a
revision it writes exactly that one, whatever was saved since. The branch must
show that revision or have grown from it, so what Main had when the branch was
made can be read, and what another branch or a later Main has cannot. The
directory appears when it is whole. What devices saved apart on a branch has
no revision of its own until the next save there, and an export waits for it.

**A project keeps more than a build needs.** Its G files are in the folder
that has its `bindings`, which is `src` in a project laid out as Garden is
and otherwise the whole project. **Try It** gives Source those files and each
other file under that folder that a constant names, by path or by
[Blob ID](lang.md#blobs). Docs, tests, tools and unused artwork stay out, and
neither their names nor their number can stop a build. Source takes
2,047 G files, 60 such other files and 40 MiB in one build. A review gives
Source the same choice of files, and compares the others itself, by their
hashes. It reads a G file that several versions share once.

```mermaid
flowchart LR
  P["One exact revision<br/>docs, tools, tests, src"] -->|"src has bindings"| R["G files under src"]
  R -->|"blob &quot;./logo.svg&quot;"| A["src/logo.svg"]
  R --> S["Source"]
  A --> S
  S --> B["The program that was asked for"]
```

**A directory can become a project.** `garden project import <name> <directory>`
makes a new project whose Main has exactly the directory's files, such as
Garden's own tree at one commit. What a project cannot keep, or an export could
not write back, stops it by name before anything is sent: links, special
files, empty folders, Git's own data, a file over 4 MiB, a folder with more than
1,024 entries, or an entry at the top with more than 16 MiB or 4,096 files. The
files arrive a folder at a time on a branch that Home does not list. Main shows
all of them in one last step, so an import that is cut off leaves an empty
project, which the same command fills. Of two imports into one project, the
one that began last goes on and the other fails. A project with files takes no
import. This needs no **Let Agents Edit**, since it reads and changes nothing
that anybody has. File modes and the commit are not kept. Whoever made the
directory from Git keeps those.

[Garden's own tree](measurements/project-import.md) is 3,715 files and 35 MB.
A folder opens with any number of files, and the page of a branch shows the
first 128 entries of its top folder. Home keeps the names of 65,000 files and
folders that were opened since it started, in all projects together. A file counts
once for each version that it was seen in, so three projects with all that one has
room for fit with one version open of each. A folder that does not fit says that
it could not be read.
Three limits show at that size. Garden's source names the
[generated](source.md#c-content-leaves) `sys.platform`, which is no tracked
file. **Try It** without a program's name checks every program, and the first one
needs it. On the page of one file, such as `src/sys/ui_gallery.g`, it starts that
program, which does not. Each review of this tree says so too, and the person keeps the
result with that error. Until Source can check the rest of such a tree, an
error that the review did not name can go along. The Text Editor holds
4,096 bytes, so a person cannot change most of these files in Garden yet.
The versions that a project shows at once share room for 16,384 files and
folders, which is four of this tree today and three once it has more than
4,095. A review needs two of them. When other windows leave too little, the
review says that there is no room, and goes on with **Try Again** once one is
closed.
[How long a review takes](measurements/project-review-tree.md). In a Garden with
2 GiB, memory usually ends a review before the limits of Source do. This tree fits, and one with
30 % more G would not, by [estimate](measurements/source-limits-doubled.md#a-review-of-gardens-own-tree).

**New Project...** on File Systems' page takes a name and opens the
project's Main. It starts with `app.g`, a window that says hello, and
`bindings`, which names the [library](source.md) its files may use. The
size of its text is a constant, `SIZE`. A G file in a folder that Home has
read opens with a
[control for each such number](source.md#changing-constants-with-controls)
above the text. Changing one changes the file, and **Try It** shows it. The
library stays as it was when the project was made, so an update of Garden
changes nothing in the project. Home keeps the list of its projects in
its own store and starts one filesystem cell for each. Every cell has a
name of its own, so no program but that one can open its store. A stopped
start is done again at the next one. Home keeps eight projects and cannot
delete or rename one. The pages of a new project say that it is not shared
with anyone.

**Pair with a Garden...** is on the Instances page of a Garden that
`garden boot` started. While it is open the Garden goes by a made-up name such
as Blue Heron, and lists the name of another one that is also looking. One of the
two people chooses the other. Then both screens show the same four words, each under
its picture if the emoji font is there, and each person presses **They Match**. From
then on the two Gardens
[know each other](pairing.md) wherever they are linked, and each person can rename
the other's. If one says that they don't match, both have to press **Look Again**
before there are other words. After three attempts without a pairing the page closes
and says that somebody may be interfering. A Garden knows at most eight others.

**Share with Ben...** is on a project's page, once for each paired Garden. Home asks
first. Ben's Garden can then have the whole project and change it. Say Anna shares
Weather. File Systems' page in Ben's Home says so, and **Open Here** makes it one of
his projects. From then on each gets what the other saves while the two are
connected, and what was saved apart when they meet again. Neither has to be there
for the other to work. **Stop Sharing with Ben** ends that at Anna's side. Ben keeps
what he got, and his page says that her Garden has not opened the project or no
longer shares it. Home cannot tell which.

**Forget...** ends every share with that Garden and deletes what the two know each
other by. **Pair Again** is for a Garden that lost that, say with its disk. It keeps
its name and the projects shared with it. If Ben's disk is lost, he and Anna pair
again, he opens Weather and has his own old saves back.

Only a person's press opens the pairing page, chooses a Garden, looks again, says
that the words match, renames a Garden or shares a project. Home ignores an agent's.
An agent can forget a Garden.

The names of projects that are not shared stay on this computer. A project
opened from another Garden gets another name if Home has one of that name.
Its [`bindings`](source.md) name the library of the Garden it was made on. A
Garden of another version may not have that library, and then cannot run it.
Two Gardens are linked with `garden link` for now, and only if `garden boot`
started both.

[One scenario](running.md#a-project-on-an-installed-garden) goes through
all of this on an installed Garden, with a restart in the middle. Those
for [versions](running.md#two-versions-of-a-project-in-home) and
for [a review](running.md#reviewing-a-branch-in-home) give Home the root
of a project that somebody else also uses.

Opening a file and reading a folder still take Home's
one file worker, so a project that is slow to open also holds up
Personal.

Home identifies a [session](sessions_plan.md#opening-a-session-file) by its common prefix.
The list obtains the opener hash from each pinned read handle. On Open,
Home looks up the selected directory entry by ID, following aliases under
the current grant. The same handle supplies the kind, the full target
FileRef, the revision and the source hash. Only an explicit open requests
the program.

```mermaid
flowchart LR
  Home -->|Look up Cove shortcut| FS[sys.fs]
  FS -->|FileRef A, revision R, opening hash H| Home
  Home -->|Already open, matching A, R and H| Raise[Raise Cypress Cove]
  Home -->|Unopened, H and argument name| Source
  Source -->|Missing pin| Offer[Get and Keep]
  Offer -->|On confirmation, Add H| Source
  Source -->|Installed, recheck A, R and H| Home
  Source -->|Code hash and declaration hash| Home
  Home -->|OpenFile with A, R, H and grant for A| Program
  Program -->|Recheck A, R and H before decoding| FS
  Home -->|Scene endpoints| Program
  Program -->|Private subscription| View
  Program -->|View handle and save receipts| Home
```

[OpenFile](../src/std/open_file.g) supplies the selection, a file-scoped
session and channels for opening a view and checking a save. The program
checks the selection before reading its own data. It gives Home a cell
handle for each view. Closing the input and waiting for that view lets
the program finish its edits before Home checks the save. The program
can give a fresh view to the same owner after a failure.

**Replacement target.** Today [Home](../src/sys/home/drawings.g)
receives the view handle before attaching the client. Qualify the
[actual presentation](system.md#replace-a-view) before offering a
private trial as tested or replacing a working view. Check the current
display again after a reconnect. Explain an incompatible display and
keep the previous view usable. Never silently move the drawing to a
different program. Keep the separate file and revision checks for
Update Session. A fault after publication still reopens the committed
selection.

**New Drawing** starts with [`sourceof sketch.window.main`](lang.md#source-identity)
from the launcher build, labeled **Original**. In **Programs → Sketch**,
the most recent successful private trial is available alongside Original,
the current default and installed revisions. **Make Default for New
Drawings** confirms an exact tested hash. The branch name is a caption.
Home retains that revision on demand and remembers the choice in the local
Garden. **Revert Default** follows the launcher's choice again, including
future updates. It remains available even when the launcher ships the
same revision as the pin.

```mermaid
flowchart LR
  Trial[Pen width trial opens] -->|Tested hash H| Programs[Programs → Sketch]
  Programs -->|Confirm and retain H| Default[Local default]
  Original[Launcher Sketch] -->|Revert| Default
  Default -->|New Drawing| Prepare[Prepare the selected opener]
  Prepare -->|Check OpenFile and create| Spring[Spring with its own saved hash]
  Spring -->|Fresh file grant| Owner[New drawing owner]
  Cove[Cypress Cove] -->|Its own saved hash| Open[Reopen]
```

Home selects the default when Create is submitted. For **New Drawing**
and **Duplicate**, it retains the chosen source on demand and prepares
the exact opener before publishing. Cancellation or failure to prepare
leaves the name free. A manual boot with only preloaded programs can
open existing sessions but needs the preparation service to create new
ones. If the prepared program declines a published file, the file stays
saved. Choose **Keep Offline** to install all of the program's assets.

To use a [saved session as a template](sessions_plan.md#creating-from-a-template),
select it and choose **Duplicate...**. For a closed file Home checks the
revision selected at submission without opening the original. For a live
file it asks the owner to finish saving first. Selecting an alias copies
the drawing it points to. Home checks the target and opener, then copies
the checked revision under a fresh ID. The opener gets access only to
that copy. The new file keeps its own program and state through changes
to the template, the default and `main`.

**Review Existing Drawings** takes the selected Sketch revision as its
target, independently of the default. Each browser keeps its own checklist.
Home lists Personal again without combining conflicting saves. It lists a
drawing once even if Desktop has aliases to it. A duplicate has its own row.
Open owners, conflicts and unrecognized programs stay out of the selection.
Thumbnails come from validated saved strokes and can arrive after the list.

```mermaid
flowchart TD
  Target[Pen width at H] -->|Prepare once| Opener[Local opener]
  Row[Summer House at V] -->|Check identity, revision and program| Copy[Disposable copy with H]
  Opener -->|Fresh grant to copy| Copy
  Copy -->|Opened successfully| Check[Read Summer House again]
  Check -->|Still at V| Save[Conditionally replace V with the same artwork and H]
  Check -->|Changed or conflicted| Skip[Leave the newer save alone]
```

Each selected drawing has its own result. Stop leaves completed updates
in place. A write already in progress can finish. **Revert...** checks one
drawing against Original through the same path. It keeps the current artwork,
including strokes added since the earlier change. This operation is local
to Personal and provides no coordination with other participants.

Each drawing shows its saved hash and, while open, the hash
used by its view. **Show Source** in the inspector follows the saved hash
through an alias. The Drawing menu follows the open view instead. Neither
reads the current definition with the same name on `main`.

```mermaid
flowchart LR
  File[Cypress Cove] -->|Saved hash| Pin[Read-only program]
  View[Drawing menu] -->|Open view hash| Pin
  Pin -->|List or show| Code[Verified definitions]
  Pin -->|Customize| Copy[Pen width]
  Copy -->|Save Draft with expected session state| Draft[Local Source session]
  Programs -->|Open or raise| Copy
```

**Customize** starts a private draft from the exact program closure,
including its dependencies. The copy has no project history. It lives
in a local Source session on a new branch with no commits. The session
stays local, though its immutable objects can replicate with the
[Source store](source.md#5-history-sync-and-merge). Up to three
source windows keep their selection and edits independently. **Save Draft**
replaces one definition and checks the session's base and working tree.
If the draft changed elsewhere, the text stays available to copy before
cancelling the edit and reloading. Sources reopens all private branches.
Programs → Sketch lists Sketch branches. Saving a draft leaves the default,
existing drawings and their open views alone.

For Sketch, **Try Privately** checks the same draft state before asking Source for
the exact hash of `sketch.window.main`. Choose a saved drawing or a blank
page. Home retains that entry on demand and uses the [preparation
service](source-build.md) through a send-only loan from init. Other views
keep accepting edits during preparation. Cancel abandons the reply.
A changed drawing requires a fresh choice.

```mermaid
sequenceDiagram
  participant H as Home
  participant S as Source
  participant I as Init
  participant F as Private volume
  participant T as Trial
  participant C as Compatibility check
  H->>S: Pen width draft digest and Sketch entry
  S-->>H: Exact entry hash H
  H->>I: Prepare H for OpenFile
  I-->>H: Local Program
  H->>F: Copy the chosen saved body under H
  H->>F: Check original and copy again
  F-->>H: Fresh grant to the copy
  H->>T: Start with copy grant
  alt Update Session
    H->>F: Read the latest saved original at revision R
    opt R changed since the trial began
      H->>F: Take a disposable copy under H
      H->>C: Open the copy with the tested program
      C-->>H: Accept or refuse
    end
    H->>H: Review H, R and the affected drawing
    H->>S: On confirmation retain H again for reopening
    H->>F: Replace R with the same body under H
    F-->>H: Same file identity and a fresh grant
  else Keep as Copy
    H->>T: Drain input and save
    H->>F: Verify H and copy the pinned revision into Drawings
    H->>F: Remove scratch file
  else Discard
    H->>F: Remove scratch file
  end
```

Home reserves `Trial` and `Update Check` outside Drawings and Desktop.
Each private opener gets only its own copy. Home removes the check copy
after the reply and clears any interrupted copy before reusing its path.

**Update Session** is available for a trial of a different revision on
one local drawing. The review shows the original's latest saved picture,
its current program, the tested hash and the branch head. The head is
informational. Later edits cannot change the selected program. On
confirmation Home retains the tested hash again so the drawing can reopen
even if the pin was dropped during the trial. It then drains the original
view and checks the file identity, program, conflicts and reviewed save
again. A changed save needs another review. A conditional replace
publishes the tested hash and the original body together. Aliases still
open that drawing. The new owner gets a fresh grant to it. If the view fails after publication, reopen the
updated drawing from Drawings.

The trial remains separate until discarded or kept as a copy. A kept
drawing retains the tested program and its own marks. None of these
actions changes the default for new drawings.

If the pin is missing on explicit Open, Home offers **Get and Keep**.
It shows the file, exact source hash and access the program will get.
Confirmation uses [Add](sharing.md#follow-one-hash) with that hash.
Retry asks for the same version. Cancel stops the open. A transfer
already sent to Source can still finish and leave the pin installed.
After installation Home looks up the original row again. The resolved
FileRef, revision and opening hash must all match before Home tries
the opener again. An unsupported declaration or unavailable executable
still fails the open. The current view stays attached while Home waits
for the new program to accept the file and supply a view.

The [drawing walkthrough](running.md#drawings-in-home) starts the named
volume with `spawn prog`. Home prepares each saved opener by exact source
hash before granting access. A packaged boot with only preloaded programs
uses the checked code binding for ordinary opens. Trials require preparation.
Init can [reuse a verified build or request one](source-build.md#where-a8g-and-g2-meet)
from local Source with the network off.

A duplicate copies the saved revision into an independent file. An alias
raises its target's window. Home keys each open drawing by the resolved
file ID on the mounted volume, so renaming an alias cannot retitle it.
Closing a [window](../src/sys/home/frame.g) drains that view's input
and checks the save before releasing its owner. Other windows remain
available from the **+** menu even when offscreen.

**Devices and offline access.** In the Drawings workspace, choose
**Caption → Devices → Offline Drawings**. The list counts each local drawing
once. Aliases follow the target.

Two things have to be on this computer before a drawing opens without a
compiler or a network. Source keeps the *installed revision*, which is the
program's source and assets. Init keeps a [*hold*](store.md#saved-programs),
which is the exact binaries that revision starts, the editor and every
program it can start in turn.
**Keep Offline** on an on-demand drawing asks for the first and then the
second. It gives the program no file grant and opens no window.

```mermaid
flowchart LR
  F["Personal · Cypress Cove"] -->|Saved program hash| S[Source status]
  S -->|On demand| K[Keep Offline]
  K -->|"First, install the exact revision"| S
  K -->|"Then hold its binaries"| H
  S -->|Installed| D[Verify OpenFile declaration]
  D -->|Different declaration| X[Incompatible program]
  D -->|Matches| H[Init's hold]
  H -->|Complete| O[Available offline]
  H -->|None, or a part is missing| N[Not ready offline]
  N --> K
```

A hold belongs to the installed revision on this computer. It names no
drawing and gives no permission, and nothing about it is written to the
drawing's file. So:

- Drawings and aliases that use one revision share its hold. **Keep Offline**
  on one makes all of them available.
- A program that reaches over 16 programs and blob catalogs, or has a blob
  that cannot be packed, cannot be held. It stays **Not ready offline**.
- A drawing updated to another revision needs that revision held. The earlier
  hold stays for the drawings that still use it.
- Renaming, removing or updating a drawing releases nothing.
  `garden src drop <hash>` ends the installed revision, and then its hold.
  The next collection deletes the bytes. The same drop again ends a hold
  that a restart, a busy Garden or a boot with `buildport=0` left behind.

**Open** checks the selected file, its revision, its grant and the program's
declaration again each time, held or not. A held revision starts only the
binaries in its hold. If no good copy of one is left, the drawing stays closed
and its file unchanged. It then reads **Not ready offline**, and **Keep
Offline** builds the hold again if this Garden has its compiler.

Availability describes the last saved file on this local volume. An
on-demand program may still need data or a build on its next use. A failed
check, unreadable file or unresolved conflict does not count as available.
Source changes invalidate the check even when a reply is in flight.
**Check Again** rereads program status. The
[offline test](running.md#reopen-kept-drawings-offline) runs these cases on
an installed desktop.

The local workspace has no device enrollment service. [Account presence](../src/std/instances.g)
describes boots and can change without changing Personal. It supplies
neither permission nor a sync receipt. [Link](concurrency.md#across-two-instances)
reachability, [filesystem membership and retained bodies](file_system_plan.md#offline-founding)
and [unlocked enrollment credentials](vault_plan.md#offline-space-credentials)
remain distinct inputs for a paired Space. Home has no remote copy to
report for this volume.

**Offline saves.** A listing checks the [filesystem](file_system.md#5-offline-facts-and-the-visible-namespace)
for competing body assignments. The private volume can read both saved
bodies and the latest body assignment their authors both observed.
Only a unique maximal common assignment qualifies as a checkpoint.
An active owner blocks reconciliation. Opening a file or alias checks
for competition again after resolving the opener and before obtaining
a new file grant.

```mermaid
flowchart TD
  A[Two saves for Cypress Cove] --> B{Identical session bytes?}
  B -->|Yes| E[Open without writing]
  B -->|No| C{Packaged Sketch on both sides?}
  C -->|Yes| D{Independent additions to a common save?}
  D -->|Yes| M[Append in stable assignment order]
  M --> W[Replace at the reviewed revision]
  C -->|No| R[Review Changes]
  D -->|No| R
  R -->|Keep Both| K[Save the other version as a new file]
  K -->|Saved| W
```

Concurrent saves of identical bytes open as one view. Their assignments
stay in the conditional revision until the next edit. Two machines
that combine the same changes therefore stop writing after exchanging
the results.

[Sketch](../src/sketch/reconcile.g) checks the version, coordinates,
palette, page limit and complete byte prefix. A new mark on either side
reserves the 8 × 8 pixel tiles in its radius-expanded bounding box.
Sharing a tile sends both saves to review, including eraser edits.
This can ask for review even when the actual lines miss each other.

**Review Changes** shows both Sketch pages. **Use as Original** selects
the version to keep under the original name, file identity and aliases.
**Keep Both** first saves the other version with a numbered name and its
own identity, then conditionally writes the selected version. A failed
second write can leave an extra copy. Neither input is lost. Other
openers keep their exact source hashes and get no automatic content
merge. More than two heads with differing contents stay unresolved.
Each body must fit in one filesystem transfer window. The private
volume has no pairing service.
Reconciliation runs on saves already delivered to the same volume.

**Proposed experience.** People organize their work as files. Programs
give it behavior, cells perform the work and views present it.
On my desktop I can start a new drawing with Sketch or open
[Cypress Cove](sessions_plan.md) to continue a drawing. Either can
have an alias. I can rename the alias without editing Sketch.

| What I choose | What Home opens |
|---|---|
| A function in Source | The selected definition. Offer `main` as a namespace's default. |
| A program file | Start its exact function. Opening Sketch again can start another drawing. |
| A session file | Continue the resolved file's work, even when the sheet is empty. |
| An invitation | The operations the owner offers on that work, subject to my Garden's choices. |

Organize collections in ordinary directories and use filesystem aliases
for shortcuts. A namespace name and comment suffice for browsing.
Home can add titles and icons without changing program identity.
Installed programs come from retained pins. The desktop shows what
I choose to put there.

For [programs and sessions](sessions_plan.md#opening-a-session-file),
Home can offer **Show Source** from the common prefix. Listing files,
showing icons and inspecting source never run the entry. On **Open**,
the caller checks which argument it can supply and which resources
the person approves. Keep application formats out of Home. For ordinary
data like a JPEG, offer **Open With**. A filename alone never selects
executable code.

### When Home cannot run a function

**Proposed experience.** I open a synthesizer effect by hash. Home
knows how to supply a window, but the effect takes a synthesizer.
Show the required type and offer **View source** and **Create launcher**.
Do not guess how to build the instrument from the fields of its type.

Create launcher starts a [normal editing thread](#3-threads) in my
Garden. I can write a G function or ask for one that opens a window,
starts a software synthesizer and connects it to the effect. I review
and run the new function, then share its own hash if I like. The
original definition stays intact. The [launch function](system.md#what-a-program-needs)
runs with the resources I approve for it. Home never loads the effect
or its provider into its own cell.

### Editing a namespace

**Target.** From a running window, [Show Source](system.md#developing-garden-in-garden)
opens the entry that produced it. Let me compare it with my branch and
draft. [Run the draft](source_plan.md#run-a-draft-locally) alongside
the original, including [Home itself](scene.md#a-desktop-in-a-window).
Offer replacement separately. On an authorized machine distinguish
the [requested system from the one actually running](machines_plan.md#deploy-a-facility-map).

Choose a namespace or one of its definitions in **Source**, then
**Edit namespace...**. On a thread page, **Edit prelude...** opens
the root namespace. The editor shows one namespace’s G text, with its
comments, in the same form as a Source export. A child namespace has
its own text and remains intact when its parent changes.

**Save draft** replaces the entire namespace in the working session.
Removing a definition from the text removes it from the draft. **Previous**
and **Next** move through large namespaces without saving. Save includes
all parts. A namespace must fit in one Source request (1,047,200 bytes).
Home refuses a larger text without applying a prefix. If the draft
changed under the editor, copy your edits and reopen the draft.

The editor resumes the session named in its header. A clean session
follows the latest branch commit on open. A draft with saved edits
keeps its own tree and base. For `main` this
is `home-main`, with `home-runtime` for the runtime so you can try
that separately. For `stable` it is `home-stable`. A thread with its
own ref uses its ordinary work session. While the browser shows
`main` before that ref exists, the editor also uses the main draft.

**Commit draft...** reviews changes across the session against the
commit the draft started from. **Commit** saves the changes together
on the branch shown, even if a program fails to build. If concurrent
changes conflict, Source keeps the merge in that session. Inspect it
with `garden src conflicts <session>` and finish the merge before
reopening the editor. Closing the editor leaves saved work in the session.
**Discard edits** discards just the changes since the last save.

### Running an uncommitted draft

In Source, open a program namespace and choose **Edit namespace...**.
Save the draft, then press **Run**. Home asks Source to build the saved
`main` in that namespace, even with `service=0`. If the draft changed,
reopen it before trying again. A failed build leaves the editor open
with its diagnostic. Use **+** to switch between the original and a
preview. Each preview gets an empty heap and default store. A preview
can commit writes during its run. The last close or disk recovery
discards that data.

Select **Show Source** on a preview to read its namespace and tree hash
as launched. Home remembers the association for that cell incarnation
while Home runs. The draft itself survives restart in Source.
[Walkthrough](running.md#running-a-draft-in-home)

### Trying Home in a window

In a Garden with the system source, open **Source → sys → home → frame**.
Choose **Edit namespace...**, change `const BAR int = 24` to `36`,
then **Save draft** and **Run**. The larger caption controls belong to
the inner desktop. Open **+** there to try moving and resizing
sample windows. To try changes to other Home namespaces, save them in
the same draft and run `sys.home.frame` again.

The [window manager](../src/sys/home/frame.g) runs as an ordinary client
in a disposable Cell. Home supplies a window. The inner desktop uses
Home's sample data, including stand-ins for application windows. The
outer desktop keeps the compositor, device input and live services.
Closing a window only hides it. Run the saved draft again to start
fresh. To stop a preview, use **Inspect Cell** → **Pause** →
**Terminate** in the packaged Home or use the operator's `garden stop`
with the preview's slot and incarnation on a source desktop.

### Editing the shared runtime

Open **Edit runtime...** on a running app’s card, or select `sys.runtime`
or one of its three functions under **Source → main**. Home opens
`home-runtime`, a Source session based on `main`, and resumes it on
later visits. The editor uses the draft even when the Source browser
shows the committed definition.

1. Edit `memcmp`, `memcpy` or `memset` in the namespace editor.
   You can test your draft without committing it to `main`.
   Native G copies values whose size is fixed at 8, or 16 to 64, bytes
   without calling `memcpy`.
2. **Build runtime** saves any changes and builds that tree inside Garden.
   If another editor changed the draft, reopen it before saving. A build
   error leaves the editor open with the compiler’s diagnostic.
3. Select a running app and press **Restart cell**. Home preselects the
   app if you opened the editor from its card. The program is rebuilt at
   the ref or session in its label. Only this cell switches runtime.
   Its committed data stays under the same label.

```mermaid
sequenceDiagram
  participant H as Home
  participant G as Gateway
  participant S as Source
  participant I as Init
  H->>S: Save sys.runtime if the draft still matches
  S-->>H: New tree hash
  H->>S: Build runtime at that tree
  S-->>H: Runtime hash
  H->>G: Restart selected cell and incarnation with runtime hash
  G->>S: Link tests.clicker.main at main with that runtime
  S-->>G: App hash
  G->>I: Start app hash for that cell and incarnation
  I-->>G: New cell and incarnation
  G-->>H: Started
```

This needs the current source graph and the guest compiler. It works
with the Mac agent service disabled. The picker uses named G apps
started as `<program>@<where>`. As in the [linker](source-build.md#selecting-a-runtime),
the program must have no direct program dependencies or `bedrock`
declaration. Init refuses system roles and apps with clipboard or vault
grants. Ordinary **Run** still uses the default runtime.

## 8) Trying it

`tools/build-app.sh sys.home.main` builds Home. Its line is in
[the run guide](running.md#choose-a-run): the desktop with
`home=<cell>`, a gateway and a source cell, whose graph
`garden src import src` fills. `garden shot`
gives the picture and `garden input -f tests/home-live.input` walks the
screens; with no gateway on the line Home shows the sample, which
`tests/home.input` walks. The shipping checks also exercised the layout
at 2560 by 1600 logical units at half scale and at scales 3 and 4 on
the 1280-wide display, where the sides collapse. [Home implementation and acceptance runs](https://playbit.garden/historical/pr248.md)

`tests.ui_assets` draws the printable ASCII characters and the icons, an unhinted 11-unit “Open”
label, and the scalable magnifier in two sizes and inks. A kit client can
prepare a closed line/quadratic path with `std.ui.vector.send`, then pass
its resource name, width, height and ink to `std.ui.vector.draw` inside
a UI frame. The outline is a child of the open box and participates in
layout, clipping, scrolling and reconciliation. The compositor validates
the band entries on a private copy and uploads the resource once. Preparation
records the interior crossings of monotone curves so intersecting contours
use the nonzero fill rule. An outline holds up to 256 monotone segments and
255 distinct interior crossing points. The
node supplies the rectangle and ink for each draw.

`tests.ui_demo` exercises
the kit, including the 2,000-element frame. [Kit measurements](measurements/home-kit.md)

`./run.sh` with no arguments opens Home with the agent service, which
answers the threads, and with the llm cell,
whose G model answers the threads instead when the store holds it
([Trying it](llm_plan.md#trying-it)).

## 9) Decisions

1. The sidebar's roots are Source, Data and Instances; the Instances
   tree is ownership.
2. A thread is a conversation and a branch as one thing with one name.
   A branch has at most one conversation. The word is "thread":
   "session" means a shared session in Playbit's other products.
3. One current thread for the window, chosen in the thread menu, under
   Source or in the browser's first column, and named in the top bar;
   selecting Source shows its page.
4. The panel is in one place and stays whatever is selected. No
   composer where the conversation is not shown.
5. A cell's label is what it follows, never its state. A dot means
   changes that have not landed.
6. Share shows and copies the complete base58 source hash. Run and Add show
   that hash before confirmation. Add lists revisions installed for offline use.
7. Home reaches the system through the gateway, by a Channel from init.
8. Home shapes Inter in the program. Buttons use 11 units, menu headings 12, window titles 13 and body text 13.75.
9. The conversation is Garden's data. An existing harness answers it,
   or with `llm=` the G model in Garden.
10. Home describes its window by calls each time it changes, and the
    kit reconciles the changes.

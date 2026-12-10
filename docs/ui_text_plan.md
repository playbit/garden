# Text in Garden's UI: a plan in ten steps

The kit's text fields are built. This is the plan of the text work that
[the UI system's design](scene.md) leaves out by name. A step that
lands takes its section out of this plan and says what it built in the
docs of what it changed. The last one removes the file (AGENTS.md 3.12).

[The UI system](scene.md) · [Home and the kit](home.md#5-the-kit-stdui) ·
[Scalable text and icons](text_plan.md) · [Scene protocol](../cell/scene.h) ·
[Field timings](measurements/ui-fields.md)

## What this covers

Ten steps take the text decisions of 2026-12-08 from decided to built.
Nine need no choice, and one is built only if a measurement asks for it.
None of the ten is built on `main` at `2b86c0b7` of 2026-12-10, the
commit this plan was last checked against.

The plan starts where `docs/scene.md` stops. Its section 3.10 has text
fields in the kit, built in
[playbit/garden#117](https://github.com/playbit/garden/pull/117). Its
section 5 lists as left out what is planned here: a key's own text,
composed text, selecting shown text, text on device pixels and a large
field laid out in slices. The steps are named T1 to T10 so that they do
not collide with the step numbers of the plan that built the scene,
which its measurement entries and pull requests cite.

Three things the egui study asked for came with kit fields and are not
steps here:

- `std.ui.set` and a field's `version`, by which a program says that it
  wrote the text.
- One undo list for the window's fields, 64 steps, each step its
  field's.
- The shaped run of each row of a field, kept by the row's key while it
  says the same (`std.ui.latin.line`), and the row breaks of four fields
  of many lines (`std.ui.edit.laid`).

Each step follows AGENTS.md: one concern a change, a measurement entry
for a claim of speed (2.5), before and after screenshots for what is
drawn (3.10), and exact line links with a request for human review where
`cell/scene.h` or `cell/sys.h` changes (3.9).

## Choices

Choices 1 to 16 are decided, and none is open.

### Decided

Rasmus decided these on 2026-12-08. He took the recommended way for all
but two: he named the face for 9, and for 15 he moved the emoji face to
blob storage.

| # | Choice | Decided | Step |
| --- | --- | --- | --- |
| 1 | How the painter learns where a line starts. A line reaches the scene as several glyph runs of at most 21 glyphs | A glyph run names the first run of its row. The painter rounds that row's start and moves the row's runs by the same amount | T5, T8 |
| 2 | How far a selection of shown text reaches | Within one flagged group, so that a paragraph's rows select as one | T8 |
| 3 | A press on selectable text inside something pressable | The press is the pressable's, and text there is not selected | T8 |
| 4 | What ends a selection of shown text | A press outside it, and any key that goes to a field but the copy chord | T8 |
| 5 | What a composition's sender may read of a field | Nothing in version 1 | T7 |
| 6 | The unit of a composition's delete before the caret | Graphemes, which the caret moves by | T7 |
| 7 | Where text being composed is held | In the kit, drawn in its row. The program's bytes hold only decided text | T7 |
| 8 | What the shared glyph texture holds | Outline curves and bands, and only those for now. Coverage masks in front of them are left for later | T9 |
| 9 | The chain's next face after Inter and the emoji face | Noto CJK. Font data is mapped from blob storage and not embedded in a program's .bss | T10 |
| 10 | Slices or a worker cell for a large field | Slices first. Their unit of work is one a worker could take later | T2 |
| 11 | The Unicode version of the line breaking rules | 16.0.0, the version of `std.text.unicode`'s table | T3 |
| 12 | Which Noto CJK file | The whole family in one variable TrueType file, 36 MB, with Japanese forms first. Outlines are made and kept as glyphs are used, so the family's size costs nothing more | T10 |
| 13 | How a program gets the face's bytes | It maps the blob read-only when it first meets a character that Inter and the emoji face lack. A program that shows no such text maps nothing | T10 |
| 14 | How the blob gets into an instance | Published once as a regular public blob. An instance fetches it by its ID at first need and keeps it | T10 |
| 15 | Whether Inter and the emoji face move to blob storage too | Inter stays in the image, since it is needed before the file system is ready. The emoji face moves to blob storage | T10 |
| 16 | The 21 glyphs of Noto CJK that are over the outline bounds | Left out for now. The bounds stay, and those glyphs draw as the glyph the face lacks | T10 |

Choice 1 was checked against the store's walk and draw at `f2028350`
after it was decided, and it holds. The draw can find a row's first run
by its id among the run's siblings. That run's x and first placement
give the line's start, and the same placement gives the baseline. On
`main` the store still finds a node by its id and keeps a parent's
children as a list, which is what that takes.

## The order

The kit, the protocol and the painter are three groups of steps that do
not wait on each other.

```mermaid
flowchart LR
  subgraph kit["The kit: no protocol change"]
    T1["T1 Measure"] --> T2["T2 Slices"]
    T3["T3 Line breaking"]
    T1 -. if it shows a cost .-> T4["T4 Keep more"]
  end
  subgraph protocol["The protocol: one reviewed change each"]
    T5["T5 Device pixels"] --> T8["T8 Selection"]
    T6["T6 Text of a key"] --> T7["T7 Composed text"]
  end
  subgraph painter["The painter"]
    T9["T9 One outline texture"] --> T10["T10 A chain of faces: Noto CJK"]
  end
```

T1 comes first because T2 and T4 are measured against it, and T10 comes
after T9. Every step can start. Kit fields, which T1 to T4, T6 and T7
build on, are on `main` since
[playbit/garden#117](https://github.com/playbit/garden/pull/117). The
change to blob mapping, which T10's map of the face builds on, is on
`main` since
[playbit/garden#108](https://github.com/playbit/garden/pull/108) of
2026-12-09. The scene's last parts, a canvas that shows a texture and
the backdrop, are on `main` too, and took neither the node flag T8
names nor a reserved word of a node, of which T5 takes one of two.

## The steps

The numbers give a suggested order. Sizes are estimates from the study
unless marked as a guess.

| Step | Change | Replaces | Size | Protocol |
| --- | --- | --- | --- | --- |
| T1 | Measure the kit's text: the shaper by stage, lines shaped again, wrap walks | Nothing. The rows of `ui-fields.md` are its baseline | Timers in `tests.uiedit` and `tests.uifields`, or a benchmark beside them, and one measurement entry | None |
| T2 | A large field laid out in slices | `std.ui.edit.wraps`, the whole-text pass at a new version, room or weight | About 200 lines of G, a guess | None |
| T3 | Row breaks by Unicode's line breaking algorithm | The last-space rule in `std.ui.latin.wrap` and `std.ui.edit.wrap` | About 300 lines of G and a wider property table | None |
| T4 | Keep more shaped work, only what T1 shows to cost | `std.ui.latin.lineof`'s lookup by key, and shown text's two wrap walks | About 100 and 40 lines of G | None |
| T5 | Text on device pixels | "A node may sit between pixels", for baselines, bounds and line starts | Tens of lines in the store's draw and `std.paint.glyphs.run` | `cell/scene.h`: wording, and one word of a glyph run that names its row's first run |
| T6 | A key carries its text and its logical key | The US tables in programs: `std.ui.character` and `cell/keymap.c` | Six places, not sized | `cell/sys.h` `struct sys_input`, `cell/scene.h` `struct scene_msg_key` |
| T7 | Composed text as an event, and the caret's box back | Nothing: none is built | About 150 lines of G in the kit, more for the splice into layout, and the Mac runner's port | `cell/scene.h`: a message each way |
| T8 | Selecting shown text | Nothing: none is built | About 40 lines in the kit and 300 in the compositor | `cell/scene.h`: a node flag and a byte a glyph |
| T9 | Glyph outlines in one texture | A texture and a bind group for each glyph and weight | An experiment, then about 150 lines of G and a few of WGSL | None |
| T10 | A chain of faces | `std.text.mixed`'s pair, Inter and the emoji face | About 30 lines for the chain. The map at first need, format 12 and the map's search, a plan by script, the face's own axis, the new scene resource and the emoji face's move are not sized | A face of outlines as a scene resource |

### T1. Measure the kit's text

T1 changes nothing in the kit. It gives T2 and T4 their before, and it
answers what 0.2 ms for a paragraph of 600 bytes is made of.

- **Does.** Adds three tables to those of
  `docs/measurements/ui-fields.md`, which times a key in the kit's
  engine (`tests.uiedit`) and with its window's description
  (`tests.uifields`). That entry did not take a description's 40 µs
  apart, and its Mac was not quiet.
- **The shaper by stage.** Its time on prose and on a line of brackets,
  which an earlier trial shaped six times slower than words, taken by
  turning lookups off one at a time. HarfBuzz on the same machine beside
  it.
- **Lines shaped again.** The count a description shapes
  (`std.ui.latin.shapes`) over a scripted session of Home and of a field
  being edited.
- **Wrap walks.** The time shown text spends breaking rows in `height`
  and again in `emit`.
- **Done when.** One entry under `docs/measurements/` has the three
  tables from a quiet machine, and says for each half of T4 whether it
  is built.
- **What is known.** By `ui-fields.md`, on a Mac that was not quiet:
  65,520 bytes in 819 paragraphs are shaped and wrapped in 19 to 20 ms,
  which is 0.3 µs a byte, and shaping alone is about 0.2 µs a byte
  (`tests.text`). HarfBuzz 15.2.0 took 0.08 to 0.11 µs a byte on words
  and 1.28 on brackets on a loaded host, and 0.034 on words with `calt`
  off. The two were not taken under the same conditions.
- **A quiet machine.** `docs/measurements/ui-baseline-quiet.md` says
  what quiet was for its series: each boot waited until the Mac had
  been at least 85% idle for two seconds with no build or VM of any
  session running, and gives the load and the time since the last
  input. A frame drew more slowly there than on a busy Mac. So T1's
  tables give the same beside each series and compare within one
  sitting.

### T2. A large field laid out in slices

A field's first description after its text is set lays out the
paragraphs in view and no more.

- **Replaces.** `std.ui.edit.wraps` lays out all of a field's text when
  its version, room or weight changes: 19 to 20 ms for 65,520 bytes in
  819 paragraphs (`tests.uiedit`).
- **Adds.** The paragraphs in view are laid out at once. Every other
  paragraph counts as an estimate of its rows, its bytes over the mean
  bytes of a row laid out so far. A queue lays out a byte budget of them
  a frame, nearest the view first (`std.ui.again`).
- **In view early.** A paragraph that scrolls into view before its turn
  is laid out then.
- **The view holds still.** When rows above the view change in number,
  the scroll moves by their height. `std.ui.set` leaves the caret at the
  text's end. If the view follows it there, most of the queue is above
  the view.
- **The budget.** 4 KiB a frame is a first guess: 1.2 ms at 0.3 µs a
  byte, and 64 KiB done in 16 frames. A budget in bytes, and not in
  time, keeps two runs' frames the same.
- **The unit of work** is one paragraph at one version, room and weight.
  A worker cell would take the same unit (choice 10).
- **Done when.** The row of `ui-fields.md` for all paragraphs laid out
  anew falls to the cost of the paragraphs in view, and the entry says
  what that is. A scripted test sets 64 KiB and hashes the frame when
  the queue is empty: the same hash as with slicing off. The frame right
  after the set shows the rows in view as a whole layout would.
- **Debt.** The scrollbar's thumb settles as paragraphs come. One
  paragraph of 64 KiB is still one unit, 18 to 19 ms.

### T3. Row breaks by Unicode's line breaking algorithm

A row breaks where UAX #14 allows, and the last such place that fits is
taken.

- **Replaces.** The rule both wraps share: break at the row's last
  space, else where a shaping cluster and a grapheme both end. It is one
  function written twice, in `std.ui.latin` and `std.ui.edit`.
- **Adds.** A line break class for each code point, beside the grapheme
  class in `std.text.unicode` and from the same generator,
  `tools/ui-assets/text-properties.py`. The annex's rules as one pass
  over a paragraph in `std.text`, marking each byte a row may break
  before. Both wraps keep the last marked byte that fits.
- **Brings.** Breaks after hyphens and dashes and after the slashes of
  an address. None inside a number with its signs, before closing
  punctuation, inside an emoji sequence or at a no-break space.
- **Done when.** A host script holds Garden's breaks to the annex's test
  file at the version chosen, as `tests/text_shape.py` holds its glyphs
  to HarfBuzz, and every line that fails is named with the rule left
  out. The gallery has a page of wrapped text whose frame is hashed,
  with screenshots before and after.
- **Left out.** Soft hyphens are not break places yet: one that is taken
  needs a hyphen drawn that the text does not have. Thai, Lao, Khmer and
  Burmese break at grapheme edges. Hyphenation by language and CSS's
  strictness levels are not built. A double click's word edges stay the
  engine's own (`wordy`).
- **Unsure.** The rules read more than the class: East Asian width and
  the kind of a quotation mark, from memory of the annex and not checked
  against it. Read the annex at the version chosen. Unicode's licence is
  in `tools/ui-assets/` for the property table: check that it covers the
  annex's test file before the file goes in the tree.
- **With T2.** Both change `std.ui.edit`'s wrap. Land one, then the
  other.

### T4. Keep more shaped work, only what T1 shows to cost

T4 has two halves, and each is built only if T1's tables show the cost.

- **Lines found by what they say.** `std.ui.latin.lineof` finds a shaped
  line by its element's key, so a line that moved under another key is
  shaped again: the rows in view under an inserted row, and `para`'s
  lines after an inserted line. A hash of the bytes and the weight finds
  it instead, and the byte comparison the kit already does confirms it.
  About 100 lines of G.
- **Why it waits.** A field describes only its rows in view, so an Enter
  shapes those rows and no more. By `ui-fields.md`, a letter into a
  field of 1,000 bytes and its window's description take 56 to 63 µs
  together.
- **Row breaks kept for shown text.** A wrapped text is broken into rows
  twice a description. A list of break positions beside its run, good
  for one width, makes that once a change. About 40 lines.
- **Done when.** On T1's scripted session the count of lines shaped
  again falls to the lines whose text changed, and every frame hashes as
  before.

### T5. Text on device pixels

Baselines, a box's bounds and the x where a line starts are on device
pixels, always. The glyphs within a line are not.

- **Replaces.** The protocol's sentence that a node may sit between
  pixels and is drawn by how much of each pixel it covers, for those
  three. The kit puts them on whole units today, which is device pixels
  only at a whole scale and at rest.
- **Adds.** Rounding in the compositor's draw, where a node's place on
  the display and the scale are both known. A box's edges go to the
  nearest pixel, each edge by itself, so that neighbours still touch. A
  run's baseline goes to the nearest pixel row. A line's start goes to
  the nearest pixel column, and every glyph of the line moves by that
  amount. `std.scene.store.snap` is the function, used for the
  scrollbar's thumb today.
- **A row's runs.** A glyph run names the first run of its row in one
  word of `struct scene_node`'s `reserved`, and the kit's `packet` fills
  it. The draw finds that run by its id among the run's siblings. It
  takes the line's start from that run's x and first placement and the
  baseline from the same placement, and moves every run of the row by
  the one amount.
- **A name it cannot use.** A run whose word names no glyph run of its
  own parent is its own row's first. The word is a cell's and is checked
  as any other.
- **Follows.** Text in a scroll or a motion moves by whole pixels.
- **Done when.** Screenshots before and after at 1×, 1.5× and 2×, at
  rest and scrolled by half a unit. At 1.5× a line of 60 glyphs sent as
  three runs gives the same pixels as the line drawn as one run. Frames
  at 1× and 2× at rest hash as before, since the kit already puts
  baselines and line starts on whole units: a hash that differs is a
  finding. A measurement entry against `ui-baseline.md`, since the
  compositor's turn changes.
- **Protocol.** The sentence in `cell/scene.h` and the word of
  `reserved`, flagged for human review.
- **Unsure.** How rounding composes under a moving group at a scale that
  is not whole. Rounded from the display's origin, two blocks can move a
  pixel against each other during a motion. Rounded from the parent's
  rounded origin they keep their distance, but boxes of two groups that
  touch can part by a pixel. Screenshots at 1.5× settle it.

### T6. A key carries its text and its logical key

A key's record says the text the key made and which key it is on the
person's layout. A host decides both where there is one, and a system
key map where there is none.

- **Replaces.** Characters read from a US table in each program:
  `std.ui.character` in the kit and `cell_key_char` in `cell/keymap.c`.
  Both go. The table becomes the system key map, used where no host gave
  the text.
- **The path.** A key crosses two records of 32 bytes: `struct
  sys_input`, from the host through sv to the Input's holder, and
  `struct scene_msg_key`, from the compositor to the client. Both grow
  by the text and the logical key. Scripted input writes the same
  record, so a test can send a key with its text.
- **One record, not two.** sv's queue drops its oldest record when it is
  full. A key and its text sent as two records could be parted there.
- **Chords** match the logical key, as egui's do: with a Dvorak layout
  Cmd-Z is the key that types z.
- **Done when.** With a layout that is not US on the Mac, a gallery
  field takes the character each key types and Cmd-Z undoes. The web
  host fills the same fields. A scripted test types é with one key. With
  no text from a host, the system key map gives what the US table gives
  today. The run is a boot with a window: an offscreen run never reads
  the input port.
- **Size.** Not sized: neither host's key path is read. The places are
  sv's input port, the Mac runner, the web host, the compositor's
  forward, the kit's field and the two tables.
- **Protocol.** `cell/sys.h` is the ABI and `cell/scene.h` the scene's
  protocol. Both are flagged for human review.
- **Unsure.** The text's form. Playbit Engine's `PBSysKeyboardEvent`
  holds 8 code points. A field's text is UTF-8, so bytes and a length
  would need no conversion. One key can make more than one code point.

### T7. Composed text

Text being composed reaches a field as an event of its own, apart from
keys, and the field says back where its caret is.

- **Adds, to the focus.** The marked text, the selected part of it,
  whether it is decided, and how many graphemes before the caret it
  takes the place of.
- **Adds, from the client.** While a field has the keys: the caret's box
  and what the field is, so that a host places its candidates there and
  composes nothing into a secret.
- **The sender reads nothing** of the field in version 1. It has the
  caret's box and what it sent itself.
- **In the kit.** The kit holds the marked text in a buffer of its own,
  for the one field that has the keys, and draws it underlined in its
  row. The program's bytes hold only decided text, so a program that
  reads its text at each description needs to know nothing of composing.
  Decided text goes in as a paste does, as one undo step. About 150
  lines of G before the splice.
- **The splice.** Layout reads the field's text with the marked text in
  place of what it replaces: the selection, or the graphemes before the
  caret that the event names. `std.ui.edit.wraps` lays out a field of
  many lines from a scratch copy already, and the splice goes there.
  Rows after it then count bytes the program's array does not have, and
  each place that maps a row to bytes takes that offset. Not sized.
- **Its first sender** is the Mac runner, with marked text and the
  decided text only. Without a sender the message has no caller
  (AGENTS.md 2.2). Scripted input sends it for the test.
- **Done when.** On the Mac a Japanese or a pinyin input method composes
  in a gallery field with its candidates at the caret. A scripted test
  composes, changes the marked text twice and decides: the program's
  bytes are as they were until it decides, then hold the decided text,
  and one undo takes it out. A decided text that takes the place of one
  grapheme takes out a whole emoji sequence. Escape in the middle leaves
  the text as it was. A secret gets none. Until T10's face is in, the
  marked text of a Japanese or a pinyin input method draws as missing
  glyphs, and a dead key, ´ then e, checks the drawing with Inter alone.
- **Protocol.** Two messages in `cell/scene.h`. The marked text has to
  fit one: a channel's value across cells is 240 bytes at most
  (`docs/cells_plan.md`), so the bound is near 200 bytes unless a Memory
  object carries more.
- **Unsure.** What a program's write to the text does while a
  composition is in flight. The simplest is that the marked text is
  dropped, and the sender then has to be told.
- **After T6.** Decided text and a key's text enter a field the same
  way.

### T8. Selecting shown text

Text that is only shown is selected by a drag and copied where the
program set a flag on it. The scene holds the selection, and the program
has no turn.

- **Adds, to the protocol.** A flag on a group: `0x80` is the next free
  bit after `SCENE_NODE_OPACITY`. For each glyph of a run in a flagged
  group, the byte it stands for in what the run says.
- **Its reach.** A selection stays within one flagged group, so a
  paragraph's rows select as one and two labels do not. The rows are
  known from T5: each run names its row's first run.
- **Adds, to the compositor.** The selection by press and drag, its
  boxes drawn behind the glyphs, and the copy chord answered with the
  selected text. About 300 lines of G.
- **Inside something pressable** a press is the pressable's, and flagged
  text there is not selected.
- **Its end.** A press outside it, or any key that goes to a field but
  the copy chord. A field's selection and the scene's then never both
  show.
- **Adds, to the kit.** `selectable` on a text, and `packet` writing
  each glyph's byte. About 40 lines. Its first caller is a gallery page.
- **Done when.** A scripted drag across two rows of a flagged paragraph
  and the copy chord put those rows' text on the clipboard, joined as
  the text has it. The program's count of descriptions did not move.
  Text with no flag is not selected, nor is flagged text in a button. A
  key typed into a field ends the selection. Screenshots before and
  after.
- **After T5,** for the word that names a row's first run.
- **Left out.** System actions on the selection: reading aloud and a
  dictionary's lookup.
- **Unsure.** How the compositor writes the clipboard. By
  `docs/clipboard.md` a clipboard channel is a client's: init gives Home
  one and a started program its own, and the compositor only routes the
  copy chord to the client that has the keys. In a boot with Home, Home
  is the compositor and holds a channel (`src/sys/home/clip.g`). The
  standalone compositor holds none, so it is given one or copies
  nothing. `cell/clipboard.h` is not read. What sits between two rows, a
  space, a line feed or nothing, is not in what the rows say today. A
  run holds fewer glyphs when each has a byte more: 256 bytes hold 19
  placements of 13 bytes where they hold 21 of 12, before what the run
  says.

### T9. Glyph outlines in one texture

An experiment comes first and decides which text goes round the shared
texture. The build follows it.

- **Replaces.** `std.paint.glyphs` keeps two instances of a glyph, each
  with a texture and a bind group of its own. A third weight gives up
  the older, and a part's draw is split at each change of glyph.
- **The experiment.** Three texts: a screen of Home at rest, a few
  digits at 200 units an em, and the wave of `tests.textwave`. Three
  paths: a texture a glyph as today, the shared texture with its entries
  kept, and outlines written to a place that is rewritten each frame and
  never kept. Counted in draws, bytes uploaded a frame and time a frame,
  in one measurement entry.
- **The build.** An entry's texture becomes a starting word in one
  shared outline texture. The shader's `coverage` and
  `std.outline.prepare` already take a starting word, and the painter
  passes 0. It needs an allocator that gives room back by age, partial
  texture writes, and a bound on how many weights of a glyph are kept.
  About 150 lines of G and a few of WGSL. The shader is the file
  `src/std/outline/gpu.wgsl`, named by a blob constant, so a change to
  it gives that constant a new ID (`lang blob`).
- **Done when.** Home at rest draws its text in fewer draws, with both
  counts in the entry. Its frames hash as before, since the same curves
  are drawn: a hash that differs is a finding. The wave is no slower
  than `docs/measurements/textwave.md` has it. The entry is against
  `ui-baseline.md`.
- **Unsure.** What the draws cost today. The text benchmark's frame of
  2,312 glyphs took the compositor 6.28 ms with its readback, and how
  much of that is draw calls is not measured.

### T10. A chain of faces

A character that the first face lacks is shaped by the next face of a
list that has it.

- **Replaces.** `std.text.mixed`, which shapes with a pair: Inter and
  the emoji face, a COLRv1 font.
- **Adds.** The same choice over a list. The face is chosen before
  shaping and cuts a paragraph into runs by face. About 30 lines of G.
  T9's texture is then keyed by face as well as by glyph and instance.
- **The third face is Noto CJK,**
  [notofonts/noto-cjk](https://github.com/notofonts/noto-cjk). It is the
  list's first caller beyond the pair (AGENTS.md 2.2).
- **Its data is mapped from blob storage** and is not embedded in a
  program's .bss. The face is a blob that a cell maps, so its bytes are
  no part of a binary or of `src/`.
- **The file** is `Sans/Variable/TTF/NotoSansCJKjp-VF.ttf`, the whole
  family with Japanese forms first (choice 12): 36,174,296 bytes,
  SHA-256
  `240c9b83bf7b386edbae39995ae7e068ed4583f484d92e4a74c34158b5f27b1a`. It
  is a TrueType file, the kind `std.text.truetype` and `std.outline`
  take: 20.4 MB of quadratic outlines in `glyf` and 14.3 MB of `gvar`,
  on an em of 1,000 units. It has 65,535 glyphs, none of them composite,
  and a character maps to 44,157 of them.
- **The licence** is the SIL Open Font License 1.1 (`Sans/LICENSE`). The
  face may be given out with Garden when its copyright notice and the
  licence go with it. The licence text goes in `tools/ui-assets/`,
  beside Inter's.
- **How faces arrive today.** Inter and the emoji face are blob
  constants, `const FONT str = blob "<Blob ID>"` in
  `src/std/text/inter.g` and `NOTO_EMOJI` in `src/sys/home.g`. A binary
  holds each one's ID and none of its bytes. Both files are in the
  catalog of the Garden image (`SYSTEM_ASSETS` in the Makefile), and a
  program whose blob constants are all in that catalog maps the catalog
  itself: nothing is copied and no cell is charged for it. Home copies
  the emoji face, 5,038,236 bytes, into a Memory object and sends it to
  the compositor as a scene resource named by its SHA-256
  (`std.ui.font.color`). The compositor hashes what it is sent and keeps
  one of a name for all its clients.
- **How a cell maps a blob.** After `std.fs.pin`, `std.fs.mappayload`
  answers with a status, the file's info and a read-only `str` over the
  store's own blocks, which stays mapped until the cell ends. Nothing is
  copied, and a pin hashes no body. `sv` loads a 2 MiB block at its
  first read and gives every cell that maps it the same pages. Loading
  by the page and giving a mapping back before the cell ends are its
  named debts (`docs/file_system.md`, "Mapping a whole body").
- **Not by a blob constant.** Since
  [playbit/garden#122](https://github.com/playbit/garden/pull/122) a
  blob constant that the image lacks is mapped from the store's blocks
  too, with no copy, and since
  [playbit/garden#138](https://github.com/playbit/garden/pull/138) a
  cell maps it where it first uses the constant, so a program that
  never reads the face would map nothing. But init still asks `sys.fs`
  for each such constant at every start of a program that reaches it,
  a round trip a constant on one of the filesystem's eight session
  leases, and does not start a program when the instance lacks one of
  its blobs (`start_binary` in `apps/init.c`). A constant in `std.text`
  would keep every program of the kit from starting on an instance that
  has not fetched the face. So the face is mapped at first need by the
  program's own call, as choice 13 has it, and the emoji face the same
  way.
- **What the map asks of a caller.** By this file's layout, a line of
  Japanese touches 8 of the face's 18 blocks, which is 16 MiB of pool
  that is shared, charged to no cell and given back under pressure.
  playbit/garden#108 measured 2.3 ms for a block's first read
  (`docs/measurements/blob-map.md`), so by that figure those 8 blocks
  take about 18 ms, once for all cells and again after a block is given
  back. That is longer than a frame, so T10's design says where a
  glyph's blocks are first read. By `docs/file_system.md`, a mapped
  read ends the cell where a block fails its hash or the pool has no
  unit to load it into, and where the cell has no object or window left
  for an extent with fewer than two open. A map takes objects,
  430 bytes each of the mapping cell's share of memory: one for the body, one small
  Memory for a body of two or more extents, and one for each 16 MiB
  extent while the cell has it open, from its first touch. A first map
  of this face, one body in three extents, then costs the mapping cell 2
  objects and up to 3 more as it reads, and `sys.fs` none. The cell
  keeps the first two until it ends, and an extent's until it has 64
  extents open or no object left for another.
- **How the face gets to a program.** It is published once as a regular
  public blob, and an instance fetches it by its ID at first need and
  keeps it (choice 14). A program maps it read-only when it first meets
  a character that Inter and the emoji face lack, so a program that
  shows no such text maps nothing (choice 13). Outlines are made and
  kept as glyphs are used, so the family's size costs no more than what
  is read of it. Publishing the blob is a step Rasmus approves when T10
  is built. By `docs/file_system.md`, `sys.fs` keeps a public blob at
  `SHARE_FETCH`, fetching what it lacks from the provider, and uploads
  one at `SHARE_EXPORT`. The source cell sends both today, for a
  program's blobs. `garden blob put` takes the face: a put goes a piece
  at a time, no cell holds the blob whole, and 64 MiB of new bytes were
  kept in 0.39 s (`docs/measurements/blob-stream.md`). One put or fetch
  runs at a time and a second is refused as busy, so the fetch at first
  need has to take that answer and ask again. A whole fetch of a blob
  this size from the provider is not timed.
  `docs/measurements/public-blob-reads.md` has the transport's own
  figures: 8 MiB down one stream to the guest's provider in 2.7 to
  3.1 s with its receive ring of 512 KiB, at a round trip near 40 ms.
- **Range reads, new since choices 13 and 14.** Since
  [playbit/garden#168](https://github.com/playbit/garden/pull/168)
  `sys.fs` also reads a public blob by range (`SHARE_RANGE`): at most
  2 MiB a call, by a range ID its publisher made with
  `SHARE_EXPORT_RANGE`, each chunk fetched and checked as it is asked
  for, the blob never whole on the instance. A map takes a whole blob
  (`SHARE_GRANT`), so the choices stand as decided: the face is fetched
  whole and mapped. A range read answers with a copy in a Memory object,
  not with the store's blocks, so it would serve only a design that
  copies what it reads of the face.
- **The emoji face moves to blob storage** and is mapped the same way
  (choice 15). Today only Home declares it and sends it to the
  compositor, and `tests.emoji` and `tests.homepanel` open Home's
  constant. `src/sys/noto-emoji.ttf` leaves `src/` and `SYSTEM_ASSETS`,
  the image is 5 MB smaller, and what reads the file from `src/sys/`
  moves with it: `tests/noto` with the Makefile's rule for its pages,
  `tests/resource-launch.py` and `tests/home-latin.py`. An instance
  then draws
  no emoji until it has fetched the face. Inter stays in the image,
  since it is needed before the file system is ready. This is a change
  of its own after the chain works (AGENTS.md 3.2). Not sized.
- **What the face asks of the reader.** `std.text.truetype` reads
  character map format 4 by a walk of its segments, and has no glyph for
  a code point above U+FFFF. This face's format 4 map has 694 segments.
  Its format 12 map has 15,286 groups for 44,810 code points, 2,590 of
  them above U+FFFF, and `std.text.noto` reads format 12 for the emoji
  face. `std.text.variation` holds Inter's weight axis as constants:
  100, 400 and 900. This face's axis runs from 100 to 900 with its
  default at 100, so the axis becomes the face's, and every weight the
  kit draws applies `gvar`. Not sized.
- **What the face asks of the shaper.** Its layout tables name five
  languages, JAN, KOR, ZHH, ZHS and ZHT, under the scripts `hani`,
  `kana`, `hang`, `latn`, `cyrl` and `grek`. So a run is shaped under
  its script, which Inter's one plan does not do. By HarfBuzz's
  defaults, named from memory and not checked, the features that run are
  `locl`, `ccmp`, `liga` and `calt`, with `kern` and `mark` for
  positions. In this file they are single, ligature and chained-context
  substitutions and pair and mark positioning, kinds that
  `std.text.substitute` and `std.text.position` read. Whether each
  subtable's format is one they read is not checked.
- **Done when.** A gallery line that mixes Inter, an emoji and Japanese
  matches HarfBuzz run by run (`tests/text_shape.py`). T7's composition
  from a Japanese input method draws its text. A measurement entry says
  what the mapped face costs a cell that draws one line of Japanese, and
  one that draws none.
- **Protocol.** A face of outlines as a scene resource, which is a new
  kind or the color face's kind widened. A glyph run names its face by
  `resource` already, but the store takes only Inter's name or a color
  face there, and a color face takes no weight. Home sends the emoji
  face as a copy in a Memory object, which the store hashes whole. A
  copy of 36 MB from each client is what the map avoids. So for this
  face the compositor maps the blob itself by the ID a run names, or
  takes from the client the capability that `sys.fs` answered its map
  with, which holds READ and TRANSFER. `std.fs` gives a program the
  mapped `str` today and not that capability. `cell/scene.h` changes, so
  the PR links the lines and asks for human review (AGENTS.md 3.9).
- **Dense glyphs, counted** by the rules of `truetype.contour` and
  `outline.monotone`, at the default weight. Half the glyphs have at
  most 96 points and 81 segments, and 99.9% have at most 274 points and
  218 segments. 21 glyphs are over a bound: all 21 have more than 256
  segments after the split, 19 have more than 256 curves before it, and
  6 have more than 512 points. The densest has 685 points and 561
  segments. A character maps to 9 of the 21, among them U+9F98 at 304
  segments, and the other 12 are reached only by a substitution. Other
  weights were not counted and may split a few curves differently.
- **Left out: the 21 densest glyphs.** T10 keeps the bounds, and those
  glyphs draw as the glyph the face lacks (choice 16). Drawing them
  takes room for 561 segments and 685 points. `std.outline`'s texture
  has nine bits for a band's count and room for 255 ordering events, so
  that is more than two constants.
- **Left out: another language's forms.** Chinese and Korean text draws
  with Japanese forms unless the shaper runs `locl` under one of the
  five languages. `locl` is a single substitution here. Garden's text
  has no language yet. Breaks between ideographs come with T3.
- **Left out: variation sequences.** The face's format 14 map picks a
  form of an ideograph by a selector after it. T10 reads no format 14
  and draws the base form.
- **The cache.** `std.paint.glyphs` has a slot for each of Inter's 284
  glyph IDs. T9's texture holds the glyphs in use and gives room back by
  age, so 65,535 glyphs set no size there.
- **Not read.** Whether a program that Home starts holds a channel to
  `sys.fs`. In `src/` only tests call `std.fs.pin`. If a program holds
  none, giving it one changes a cell's authority, and the PR asks for
  human review (AGENTS.md 3.9). Who but the source cell may send
  `SHARE_FETCH`. How many tuples a glyph has in `gvar`: `std.text.gvar`
  was written for Inter's two.

## Left out, by name

- **Undo among several people.** It waits for how several people edit
  one text. `docs/scene.md` lists it.
- **A layout worker cell.** T2's unit of work is the one it would take.
  Memory for an idle worker cell is not measured (`docs/cells_plan.md`).
- **Garden's own input method and text replacement, and the web host's
  composition.** T7 builds the event and one sender.
- **System actions on a selection.** T8 gives them the text.
- **Soft hyphens, hyphenation and dictionary line breaks** (T3).
- **Hinting.** Decided: none for now.
- **Coverage masks in front of the outlines.** Decided: outlines only
  for now. A cache of a glyph at one size as 4×4 sample bits for each
  pixel, made from its outline and drawn by a gather and a bit count,
  can be put in front of T9's texture to speed up a lot of text of the
  same font instance. It draws faster while sizes hold still, and takes
  more memory and a more complex cache, so it is measured against
  outlines only before it is built. The design is Rasmus's.
- **Rich text.** Decided as a rule, with nothing to build: formatting is
  data beside the text, and a shaping run ends only where the face, its
  size, its axes or its features change.
- **A faster shaper.** T1's profile comes first, and whether a step
  follows is its result.
- **A set that tells the range it changed.** `docs/scene.md` 3.10 has
  it for when a caller wants it.
- **A blinking caret.** It needs a motion the scene repeats, so that a
  blink costs the program no turn.

## What this rests on

Nothing of Garden's was built or run for this plan. Each line says what
was read, and the last what was counted.

- **The kit and the protocol**, read first at `f2028350` on branch
  `ui-5d-kit-fields`: `docs/ui_plan.md` (now `docs/scene.md`),
  `src/std/ui/edit.g`,
  `src/std/ui/latin.g`, `src/std/ui.g`, `src/std/paint/glyphs.g`, the
  walk and the draw of `src/std/scene/store.g`, `cell/scene.h`,
  `cell/sys.h` and `cell/keymap.c`. On `main` at `d4a97552` each
  function, record, flag and number that this plan names was looked up
  again, with `docs/clipboard.md` and `docs/measurements/ui-fields.md`.
  The files were not read whole again. On `main` at `2b86c0b7` of
  2026-12-10, after the scene's last parts merged, they were looked up
  once more: every one is there under its name, the two key records
  are 32 bytes, `0x80` is free after `SCENE_NODE_OPACITY`, a node has
  two reserved words, and the entries' figures are as quoted. Since
  `d4a97552`, `src/std/ui/edit.g`, `src/std/ui/latin.g` and
  `src/std/text` changed only by two re-spellings of G
  ([playbit/garden#142](https://github.com/playbit/garden/pull/142),
  [playbit/garden#144](https://github.com/playbit/garden/pull/144)).
  `src/std/ui.g`, `src/std/scene/store.g` and `cell/scene.h` took the
  scene's last parts as well.
- **Field timings** from `docs/measurements/ui-fields.md` on `main`:
  `tests.uiedit` and `tests.uifields` on an M5 Max that was not quiet,
  the least of eight keys, in three boots.
- **HarfBuzz** 15.2.0, `hb-shape` on Inter with the host under a load of
  6 to 9: one timing and not a measurement entry.
- **The proposals and their sizes** from a study of egui's text, which
  read egui 0.38.0 at `92ccb0e5`. Its K1 and K2 are T4 here, S1 is T3,
  S3 is T10, P1 is T9 and P2 is T5.
- **The decisions** are Rasmus's of 2026-12-08: in comments on that
  study, in `docs/scene.md` section 6, and choices 1 to 16 here.
- **The key event's model** is Playbit Engine's `PBSysKeyboardEvent`.
- **UAX #14** is what CSS Text 3 builds on and what ICU4X's line
  segmenter follows, both looked up for the study. The annex's rules
  were not read again for this plan.
- **The painter's outlines** at `f2028350`: `std.outline`,
  `std.outline.gpu`, `tests.textwave` and
  `docs/measurements/textwave.md`. On `main` since then the shader moved
  to the file `src/std/outline/gpu.wgsl`, and `std.outline` and
  `std.paint.glyphs` are as they were.
- **Faces and blobs** on `main` at `d4a97552`: `docs/file_system.md` on
  mapping a whole body and on blob constants, the blobs section of
  `docs/lang.md`, what `apps/init.c` does for a blob constant,
  `SYSTEM_ASSETS` in the Makefile, the two faces' declarations in
  `src/std/text/inter.g` and `src/sys/home.g`, and `src/std/ui/font.g`.
  At `f2028350`, in files that `main` has not changed since:
  `src/std/text/truetype.g`, `src/std/text.g`, `src/std/outline.g` and
  `tests/noto/README.md`, and the opening comments of `substitute.g`,
  `position.g`, `variation.g` and `gvar.g` in `src/std/text/`. On GitHub
  on 2026-12-09: the state of playbit/garden#123 and its description,
  since merged. On `main` at `9c0df9d0`: what `docs/file_system.md` and
  `docs/measurements/blob-stream.md` say of a put and a fetch. On `main`
  at `2b86c0b7`, read again because these files moved most:
  `docs/file_system.md` on mapping a whole body, on blob constants and
  on verified range reads, the blobs section of `docs/lang.md`,
  `start_binary` and `grant_reply` in `apps/init.c`, and the entries
  `blob-map.md`, `blob-first-use.md`, `blob-constant-start.md` and
  `public-blob-reads.md` under `docs/measurements/`.
- **Noto CJK** from its repository on 2026-12-08: the README,
  `Sans/LICENSE`, the file lists under `Sans/Variable`, and the file
  `Sans/Variable/TTF/NotoSansCJKjp-VF.ttf`, downloaded for the count. A
  script read the file's tables and counted each glyph's points, curves
  and segments by the rules of `truetype.contour` and
  `outline.monotone`. No Garden code was run on it, and `gvar` was not
  applied.

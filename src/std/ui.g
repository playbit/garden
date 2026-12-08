-- std.ui: the kit (docs/home.md 5). A program describes its whole window by
-- calls each time something changed, from the top: boxes, rows and
-- columns, each with a block that describes its children, text, icons
-- and the controls made of them. It keeps no widgets. The kit lays the
-- description out, compares the scene nodes it makes with what the
-- compositor holds, sends the records that differ and presents. The
-- kit's state is globals of ui: a program has one window.
--
-- The window and its loop:
--
--     std.ui.window () -> std.ui.Window      once: the ring, the tile's size, the icons sent
--     std.ui.windowon out wchan std.scene.Msg, inbox rchan std.scene.Msg -> std.ui.Window
--                                    the same on a Channel to the compositor handed to
--                                    the program, in place of the boot endpoint: a
--                                    home's, std.ui.windowon (clone h.out) (clone h.inbox)
--                                    with h from std.gateway.open
--     std.ui.due () -> bool              something changed, and the last frame is on screen
--     std.ui.frame (ref w) { ... }       the block describes the window; laid out, sent, presented
--     std.ui.handle m std.scene.Msg          every message that comes on w.inbox
--     std.ui.again ()                    describe again: inside a description, once more
--                                    before sending (state changed by a click read);
--                                    outside, at the next frame (state changed elsewhere)
--
-- The description, inside std.ui.frame's block; the window is a column:
--
--     std.ui.box b std.ui.Box { ... }        a box; the block describes its children
--     std.ui.rect b std.ui.Box               a box with no children: a spacer, a swatch
--     std.ui.list k int, b std.ui.Box, n int, rowh int { i => ... }
--                                    a column that scrolls, of n rows each rowh high:
--                                    the block describes row i as one box, and is run
--                                    for the rows in view and eight before and after
--                                    them, whatever n is; a row keeps its nodes by its
--                                    number, or by the std.ui.key or press its box has
--     std.ui.rowto i int                 the next list described is scrolled, as little
--                                    as shows it, to have row i in view, when it is
--                                    laid out: also a list not shown before
--     std.ui.memo k int, version u64, b std.ui.Box { ... }
--                                    a box whose children are kept: the block is not
--                                    run again while version is what it was at the
--                                    description before, and what it described then
--                                    stands, its nodes untouched, with the colour a
--                                    std.ui.paint in it gave its box; it is run all the
--                                    same while a press holds something in it, or the
--                                    pointer is on a press in it that watches it, or a
--                                    field in it has the keys, is to take them
--                                    (std.ui.grab) or has something to say, when keys
--                                    wait, when a list asked for rows or a scrolled
--                                    list in it has lost its node
--     std.ui.rule color u64              a line one unit thick across the box it is in
--     std.ui.text s str, color u64       a line of text, as wide as it is long
--     std.ui.title s str, color u64      the same in the weight of a title
--     std.ui.para s str, color u64       text wrapped to the width it is given (FILL)
--     std.ui.paraheight s str, color u64, lineheight int   the same with a given line height
--     std.ui.cut s str, color u64, along Alignment   a line of text as wide as its parent leaves
--                                    (FILL), cut with "..." when longer, placed
--                                    along it at Start, Center or End
--     std.ui.cuttitle s str, color u64, along Alignment   the same in the weight of a title
--     std.ui.wide s str -> int           how wide text s is, in units
--     std.ui.widetitle s str -> int      how wide it is in the weight of a title
--     std.ui.icon i std.ui.icons.Icon, white bool      icon std.ui.icons.<NAME>, black or white
--     std.ui.show c u32, dim bool, b std.ui.Box   a box with no children that shows the
--                                    picture of the client of cell c, which the
--                                    compositor draws there at the box's size, that
--                                    client's tile; dim, in grey at half its brightness:
--                                    a home's alone, one box a cell
--     std.ui.key k int                   the key of the next element, k >= 0
--     std.ui.press k int, b std.ui.Box { p => ... } -> std.ui.Press
--                                    a pressable box keyed k; the block describes its
--                                    children and is given what happened to it, and
--                                    so is the caller
--     std.ui.paint color u64             the colour of the box whose block this is, for
--                                    a press that says what happened to it
--     std.ui.menu k int, open ref bool, b std.ui.Box { ... }
--                                    while open, a box over everything on screen, under
--                                    the box whose block this is; the compositor ends it
--                                    at a press outside it or Escape, and open is then
--                                    false (below, "Menus")
--     std.ui.states hover u64, pressed u64   the text or icon described before it, in a
--                                    press: how it looks while the pointer is on that
--                                    press and while a button holds it, 0 for as it
--                                    is: a text in that colour, an icon its other one
--     std.ui.field k int, f ref std.ui.Field, b std.ui.Box, color u64 -> bool   a line of
--                                    text the person edits; true when this description
--                                    reads it submitted, by Enter in it or by
--                                    std.ui.ask: std.ui.fieldtext[0..std.ui.fieldlen]
--                                    is the text then
--     std.ui.hinted k, f, b, color, hint str, hintcolor u64 -> bool
--                                    a field that shows hint while it is empty
--     std.ui.latin.field k, f, b, color, hint, hintcolor, coord int, flags u32 -> bool
--                                    one at the weight coord with the scene's flags:
--                                    std.scene.FIELD_MULTI for lines that wrap, as
--                                    many as its box's maxh has room for, FIELD_ENTER
--                                    for Enter to submit those too, FIELD_SECRET for
--                                    dots, FIELD_TAKE for a submit to empty it
--     std.ui.park (ref f)                field f's text kept though this description
--                                    shows nothing of it
--     std.ui.paste (ref f) s str         s in place of f's selection, as the person's
--                                    own edit, as far as f has room for it
--     std.ui.selectall (ref f)           f has the keys and all of its text selected:
--                                    a paste after it takes the text's place
--     std.ui.ask (ref f)                 f's text asked for: a description after this
--                                    reads it submitted
--     std.ui.replace (ref f) start int, end int, s str   bytes start..end of f's text,
--                                    as the program last read it, become s
--     std.ui.forget ()                   the text read is erased: after a secret
--     std.ui.grab ()                     the next field described takes the keys
--     std.ui.letgo ()                    no field has the keys: they are the program's
--     std.ui.keys () -> int              how many keys came since the last description,
--                                    or waited behind a
--                                    press, at most KEYS (64) a description, the
--                                    rest waiting for the next, that are the
--                                    program's: std.ui.keycodes[i] (the
--                                    kernel's KEY_* code, std.ui.KEY_UP ...) and
--                                    std.ui.keymods[i] (std.scene.MOD_*) for i below it;
--                                    std.ui.character code, mods -> byte is a key's
--                                    character, 0 for none
--     std.ui.used n int                  the first n of them read: taken out, so that a
--                                    field that takes the keys now (std.ui.grab) has
--                                    the characters after them
--     std.ui.reveal ()                   the box whose block this is brought into view
--                                    in every scroll box it is in, once, when this
--                                    description is sent
--
-- Outside a description, a home's alone:
--
--     std.ui.givekeys (ref w) c u32      the keys to the client of cell c from now on, as a
--                                    press in its picture would give them, also before
--                                    that client is the compositor's (a start)
--     std.ui.takekeys (ref w)            the keys back to the home
--
-- std.ui.Box's fields, each zero when left out: row (else a column); w and h,
-- each HUG (0, the content's size), n > 0 units, FILL or std.ui.fill k (a
-- share by weight of what the parent has left along its axis, or all of
-- its inside across it); pad on every side, padx and pady added to it;
-- gap between children; along and across, Start, Center or End; color,
-- straight linear P3 RGBA16Float (std.scene.Node), 0 for none; radius, its
-- corners', in units, but those of square, TOP or BOTTOM, which stay
-- square; border and bordercolor, a band that wide inside its
-- edge, over its colour; minw, maxw, minh and maxh, which its size stays
-- within whichever way it got it, 0 for none: of the children that share
-- what a parent has left, those whose even share is past a maximum or
-- short of a minimum are given that first and the others share the
-- rest, and where they leave room the parent's along places them in it;
-- curve, with duration in milliseconds and for a spring bounce, by which
-- the box reaches the place, size, corners and colours a later
-- description gives it (cell/scene.h, "Motion"), taking what is in it
-- along: such a box is a group of its own in the scene, and its
-- children are placed in it at once unless they have curves of theirs;
-- enterx, entery and exitx, exity, for a box with a curve, where it
-- comes in from when a description first has it and where it goes out
-- to when one no longer does, in units from its place: it goes out by
-- itself, the scene taking it when it is there, and its key is free at
-- once, so a box shown again while it goes comes in anew; clip; scroll, along the box's
-- axis by the wheel, which the compositor does and the kit keeps; tail,
-- for a scroll box, that it starts at its end and stays there while the
-- content grows, unless the wheel moved it away: a conversation; hover
-- and pressed, for a press and for a box in one, the colour it has
-- while the pointer is on the press, or on anything in it, and while a
-- button holds it or something in it, 0 for its own; named in no
-- press they are nothing; keyed, for a field's box, the colour it has
-- while the field has the keys. The scene shows these states (cell/scene.h,
-- "States") and goes from one look to the other by the box's curve: a
-- press that names one, or has a box, a text or an icon in it that
-- does (std.ui.states), is a group of its own in the scene. A press hears
-- of the buttons only: the pointer's coming, going and moving on it
-- costs the program no turn. watch, for a press, has it told when the
-- pointer comes and goes, so that its Press says hovered: for a
-- program that does something of its own then; shadow, the box's shape
-- in shadowcolor behind it, blurred by a Gaussian of that standard
-- deviation in units and shadowy units lower, which the box's own clip
-- does not cut.
-- std.ui.Press says hovered, for a press that watches, held and clicked; std.ui.Field is what
-- the program keeps of a field, whose text the scene holds: which field
-- it is, whether it has text (full) and the keys (keyed), the ticket of
-- a paste typed in it, and whether this description reads its
-- selection copied (copied). An element is
-- known from one description to the next by its key: its place among its
-- siblings, or the k of std.ui.key, std.ui.press or std.ui.field, mixed with its
-- parent's. A list keys its rows, so that a row keeps its nodes when
-- others come and go. A press reads what happened since the last
-- description, one click at a time: the clicks after it wait for the
-- next description, run again or at the next frame, so that a program
-- counts every click however fast they come. A description reads a
-- press or keys, not both, a press being the button down on a press
-- (held) and its release (clicked): the keys that came after it are read
-- by the description after its, and a press waits while keys that came
-- before it are left, so that keys go where the presses before them gave
-- them. A click that waits is read by its press's key, in the
-- description that reads it, after the clicks before it took effect: a
-- list whose rows a click can change keys them with std.ui.key, so that
-- a click waiting behind it lands on the row that was clicked. Rows
-- keyed by their place can shift under a waiting click, as they can
-- under any click on a frame older than the program's state. A click
-- that changes state calls std.ui.again so that the rows already
-- described show it. A block is left at its end, or by a plain return,
-- which leaves the block and not the function it is in: a return from
-- the function out of a block (return x from f) would leave the box
-- entered, and ends the program.
-- A field is the scene's (cell/scene.h, "Fields"): the compositor holds
-- its text, shows it with its caret and selection, and edits it at the
-- keys, the pointer and the wheel, so that a character typed costs its
-- program nothing. The program hears when a field gets or loses the
-- keys, when its text is none or some and when its rows are more or
-- fewer, and has its text when it is submitted, copied or cut. The
-- field last pressed has the keys, or the one std.ui.grab gave them, or
-- the one Tab and Shift-Tab moved them to, which the scene does among
-- the fields in view, in the order they are described; a
-- press on anything else in the window leaves them with it, and
-- std.ui.letgo and Escape typed in it take them from it, as does a
-- description that parks it or lays it out where nothing of it shows. While a field has the keys the
-- program is sent only the keys the field has no use for; while none
-- has them, all keys are the program's to
-- read in its description, by std.ui.keys, and to take out by std.ui.used as it
-- reads them, so that a description again does not read them twice;
-- what it leaves goes with the description. A character typed before
-- the scene knew of a std.ui.grab comes here and is put into the field
-- after it: it may land after one typed later, in the frame between.
-- A new Field record is a new, empty field, and its text is there while
-- a description has the field, shown or parked (std.ui.park): a field
-- no description has loses its text. A window has at most 8 fields,
-- each of at most 65,536 bytes. A scroll box keeps the
-- offset the wheel gave it; std.ui.reveal moves it, in each scroll box
-- around the box it is called in, as little as shows that box whole,
-- or its start when it is longer than the scroll box; a scroll box
-- between them is what the outer one shows whole, unless it scrolls the
-- other way and is longer than the outer one. The window's own
-- background asks for input, under everything in it: the compositor
-- sends a window its keys once a button was pressed on a node of its
-- that asks, so a field types after the first press anywhere in
-- the window, not before. A field of one line moves its text left to
-- keep the caret in view; Enter in it submits. Each submit is one true,
-- in the order they came, a description reading one text: the texts
-- after it wait for the next, run again or at the next frame, so that
-- a program sees every Enter however fast the keys come.
-- After a frame std.ui.records, std.ui.puts and std.ui.deletes say what it sent, and
-- std.ui.buildticks, std.ui.layoutticks and std.ui.reconcileticks what it took.
--
-- Text is Inter Variable at 13.75 units, the design's one size, in its
-- Medium weight, a title's SemiBold, on lines 16 units high unless a
-- paragraph says its own (std.ui.latin, which shapes it; the scene has
-- the face). The face has Latin and Latin-1: a character it lacks is
-- shown as its missing-glyph box. A text is shaped once and kept by its
-- element's key while it is described and says the same.
--
-- The limits, each said on the log when a description passes it: 4,096
-- elements a description and 4,096 scene nodes, the compositor's for a
-- client, past either of which what was described last is not shown
-- (std.ui.dropped counts those nodes, and std.ui.count is the elements so far,
-- for a program that describes lists of any length and leaves room for
-- what it describes after them); 65,536 bytes of text a description,
-- about what those nodes can show, past which a line is cut and the
-- lines after it are empty; a list of 16,777,216 units, 699,050 rows of 24,
-- past which its last rows are not shown; something inside 32 clip,
-- scroll or moving boxes and presses with looks, one in the other, a
-- box that scrolls and moves or has looks counting twice, which the
-- compositor's scene is not deep enough for,
-- and more than 64 lists, either of which ends the program; 128 button
-- downs, ups and keys waiting for descriptions, past which what comes
-- is lost, a down kept only with room for its up. Nothing says when
-- the kept blocks pass 64, or the 4,096 elements they hold between
-- them: a block past them is described at each description. A clip or scroll box laid out with no width or no
-- height shows nothing of what is in it, and does not move.
--
--     fn main = {
--       var w = std.ui.window ()
--       loop { if std.ui.due () then std.ui.frame (ref w) { screen () } else std.ui.handle (try recv w.inbox) }
--     }
--
--     fn screen = {
--       use std.ui
--       ui.box ui.Box { row = true, w = ui.FILL, h = ui.FILL } {
--         ui.list 1 ui.Box { w = 240, h = ui.FILL, color = GREY, pad = 8 } names.len 24 { i =>
--           ui.press i ui.Box { row = true, padx = 8, gap = 8, across = ui.Center } { p =>
--             if p.clicked && selected != i then {
--               selected = i
--               ui.again ()
--             }
--             if selected == i then ui.paint BLACK
--             ui.icon ui.icons.File (selected == i)
--             ui.text names[i] (if selected == i then WHITE else BLACK)
--           }
--         }
--         ui.box ui.Box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12, scroll = true } {
--           ui.para about INK
--           if ui.field 1 (ref query) ui.Box { w = ui.FILL, h = 24, padx = 6, pady = 4, color = WHITE } INK then search ()
--         }
--       }
--     }

-- ---- The description: boxes, text, icons ----

-- A size on one axis: HUG, the content's; n > 0, n units; FILL, or fill
-- k for a weight k, a share of what the parent has left on its main axis,
-- or the whole of its inside across it.
const HUG int = 0

const FILL int = -1

-- The corners a box's square names: the two at its top, or at its bottom.
const TOP u32 = 3

const BOTTOM u32 = 12

fn fill weight int -> int = -weight

-- Where children go in a box, along its axis and across it.
type Alignment = enum#u32 Start#0 | Center#1 | End#2

-- A box: a column of its children, or a row when row is set. Every field
-- left out is zero: a column that hugs its content, no padding, no gap,
-- its children at the start, no colour. pad pads every side, padx and
-- pady add to it on the left and right and on the top and bottom. A box
-- with a colour or a border is a BOX node, its corners radius round; a
-- box that clips or scrolls holds its children in a GROUP, which a
-- scroll box scrolls along its axis by the wheel.
type Box = rec
  row bool,
  w int,
  h int,
  pad int,
  padx int,
  pady int,
  gap int,
  along Alignment,
  across Alignment,
  color u64,
  radius int,
  border int,
  bordercolor u64,
  minw int,
  maxw int,
  minh int,
  maxh int,
  curve scene.Curve,
  duration int,
  bounce f32,
  enterx int,
  entery int,
  exitx int,
  exity int,
  hover u64,
  pressed u64,
  keyed u64,
  watch bool,
  clip bool,
  scroll bool,
  tail bool,
  overlay bool,
  shadow int,
  shadowy int,
  shadowcolor u64,
  square u32

-- What happened to a pressable since the last description: whether the
-- pointer is on it, which only one whose box says watch is told;
-- whether a press holds it, from the description that
-- reads the button's down to the one that reads its up, through those
-- between that read the keys typed meanwhile; and whether the click this
-- description reads is on it, the clicks after that one waiting.
type Press = rec hovered bool, held bool, clicked bool

-- What a program keeps of a field (cell/scene.h, "Fields"): which one
-- it is, 0 until a description has it, so that a new record is a new,
-- empty field; and what the description that had it last read: whether
-- it has text and whether it has the keys; that a paste's key was
-- typed in it, and the key's ticket for the program to redeem, 0 when
-- the key came with none; and that its selection was copied or cut,
-- which is fieldtext then, for the program's clipboard. limit is the
-- program's to say: the most bytes the field holds, 0 for the scene's
-- most.
type Field = rec
  id u64,
  full bool,
  keyed bool,
  pasted bool,
  ticket u32,
  copied bool,
  limit int

-- The window's handles: the two ends of its Channel to the compositor and
-- the ring of node records, mapped.
type Window = rec out wchan scene.Msg, inbox rchan scene.Msg, remote opt Ring

type Ring = rec ring cap Memory, bytes view byte in ring

const ELEMENTS int = 4096

type ElementKind = enum#u32 EmptyElement#0 | BoxElement#1 | TextElement#2 | IconElement#3 | OutlineElement#4

-- An element of the description: what the call said, then what the
-- layout made of it. Sizes and places are in units, places on the
-- window, unscrolled.
type El = rec
  kind ElementKind,
  parent int,
  key u64,
  kids int,
  b Box,
  press bool,
  off int,
  wrap bool,
  lineheight int,
  cut bool,
  fieldid u64,
  fieldflags u32,
  coord int,
  color u64,
  icon icons.Icon,
  white bool,
  resource arr 32 byte,
  hw int,
  hh int,
  w int,
  h int,
  x int,
  y int,
  cw int,
  ch int,
  fw int,
  fh int,
  ww int,
  wh int,
  leftw int,
  lefth int,
  wleft int,
  hleft int,
  takenw int,
  takenh int,
  boundw bool,
  boundh bool,
  scoped bool,
  heldw bool,
  heldh bool,
  cursor int,
  node u32,
  gx int,
  gy int,
  hidden bool,
  depth int,
  shows bool,
  cell u32,
  dim bool,
  floats bool

global els arr 4096 El = arr 4096 El
global count int = 0
global current int = 0

-- Past ELEMENTS a description goes on with nothing added: sunk counts the
-- boxes opened there, so that each close still meets its open; lost
-- counts what was not added, and saidlost is whether the log said so of
-- the last description. saidcut is whether it said that its text was
-- cut (std.ui.latin.TEXTMAX).
global sunk int = 0

global lost int = 0
global saidlost bool = false
global saidcut bool = false
global haskey bool = false
global nextkey u64 = 0
global winw int = 0
global winh int = 0

-- The program's own cell, as the compositor's INFO says it: the one cell
-- a home's show must not name.
global mycell int = -1

global iconname arr 32 byte = arr 32 byte

-- The key of the next element, mixed with its parent's in place of its
-- place among its siblings: what keeps a row its nodes when rows come
-- and go before it.
fn key k int = {
  haskey = true
  nextkey = u64 k
}

-- The element the last call described, or the last a kept block put
-- back: what std.ui.states is for. -1 when the description had no
-- room for it, and before a description's first.
global said int = -1

-- An element of kind under the box open now: its index, or -1 when the
-- description is full, or inside a box that was not added.
fn add kind ElementKind -> int = {
  if count == ELEMENTS || sunk > 0 then {
    lost = lost + 1
    haskey = false
    said = -1
    return -1
  }
  said = count
  let p = current
  els[p].kids = els[p].kids + 1
  let k = if haskey then mix els[p].key (nextkey ^ 0x8000000000000000) else mix els[p].key (u64 els[p].kids)
  haskey = false
  els[count] = El { kind = kind, parent = p, key = k, lineheight = latin.LINE }
  count = count + 1
  count - 1
}

-- A key mixed into another: xorshift, which is one to one, so that the
-- children of one parent never share a key.
fn mix a u64, b u64 -> u64 = scramble (scramble a ^ b)

fn scramble v u64 -> u64 = {
  var x = v ^ 0x9E3779B97F4A7C15
  x = x ^ x << 13
  x = x ^ x >> 7
  x = x ^ x << 17
  x
}

-- A box: what the block describes is its children.
fn box b Box, body (fn) = {
  enter b
  body ()
  leave ()
}

-- A box with no children: a spacer, a swatch.
fn rect b Box = {
  enter b
  leave ()
}

-- The two halves of box, which the kit's own containers are made of: a
-- box entered, what is described until leave being its children. A
-- program writes box.
fn enter b Box = {
  let i = add BoxElement
  if i < 0 then {
    sunk = sunk + 1
    return
  }
  els[i].b = b
  current = i
  if b.hover != 0 || b.pressed != 0 || b.keyed != 0 then looker i
}

-- The elements of this description that name a look for a state, a
-- box its hover, pressed or keyed fill, a text or an icon by std.ui.states:
-- what scopes goes through, so that a description that names none
-- pays nothing for them. Each once: an element is named by the call
-- that made it or by std.ui.states calls right after it.
global lookers arr 4096 int = arr 4096 int

global nlookers int = 0

fn looker i int = {
  if nlookers == ELEMENTS || nlookers > 0 && lookers[nlookers - 1] == i then return
  lookers[nlookers] = i
  nlookers = nlookers + 1
}

-- Each element that names a look has the press it is, or is in, show
-- states (scoped): the scene's group for them is that press's (emit).
-- One in no press names a look nothing would show, and has none. A
-- field's box that names a keyed fill shows states itself, and any
-- other box names one for nothing. Once
-- a description, before its nodes are made, so that it is the same
-- for what a block described and what a kept block put back.
fn scopes = {
  for q in 0..nlookers {
    let i = lookers[q]
    if els[i].b.keyed != 0 then {
      if els[i].fieldid != 0 then els[i].scoped = true else els[i].b.keyed = 0
    }
    if els[i].b.hover == 0 && els[i].b.pressed == 0 then continue
    var a = i
    while a > 0 && !els[a].press { a = els[a].parent }
    if a > 0 then els[a].scoped = true else {
      els[i].b.hover = 0
      els[i].b.pressed = 0
    }
  }
}

-- The text or icon described last shows hover while the pointer is on
-- the press it is in, and pressed while a button holds that press, 0
-- for as it is: a text its ink in that colour, an icon its other one,
-- white for black. The scene shows it (cell/scene.h, "States"), and the
-- program is not told of the pointer's coming and going.
fn states hover u64, pressed u64 = {
  if sunk > 0 || said < 0 then return
  if els[said].kind != TextElement && els[said].kind != IconElement then panic "ui: FAILED: states is for the text or the icon described before it\n"
  els[said].b.hover = hover
  els[said].b.pressed = pressed
  if hover != 0 || pressed != 0 then looker said
}

fn leave = {
  if sunk > 0 then {
    sunk = sunk - 1
    return
  }
  if current == 0 then panic "ui: FAILED: a box left that was not entered\n"
  current = els[current].parent
}

-- The box whose block this is filled with color: for a pressable, whose
-- colour follows what happened to it.
fn paint color u64 = {
  if sunk > 0 then return
  els[current].b.color = color
  if current == memoat then memopaint = true
}

-- A rule across the box whose block this is, one unit thick, in color.
fn rule color u64 = if els[current].b.row then rect Box { w = 1, h = FILL, color = color } else rect Box { w = FILL, h = 1, color = color }

-- ---- Lists ----

-- How many rows before and after those in view a list describes, so
-- that the wheel finds rows there before the program has described the
-- ones it brings.
const OVERSCAN int = 8

-- A list with key k: a column that scrolls, of n rows each rowh high.
-- The block describes one row, given its number, as one box, which is
-- made rowh high and as wide as the list. It is run for the rows in
-- view and OVERSCAN before and after them, and the room of the others
-- is left empty: a list of any length costs what its view does, up to
-- the 16,777,216 units a scene's numbers go to, 699,050 rows of 24,
-- past which the log says the rest are not shown. The
-- scene scrolls it without the program, which describes the rows the
-- wheel brings when they are near. A row is keyed by its number, so it
-- keeps its nodes while it is described; a list has no gap, a row pads
-- itself.
fn list k int, b Box, n int, rowh int, body (fn int) = {
  let first, last = rows k b n rowh
  for i in first..last {
    key i
    let before = count
    body i
    row before rowh
  }
  rowsend last rowh
}

-- The lists of this description: the element each is, its rows and
-- their height, the rows described, the row it is to have in view, one
-- more than its number, 0 for none, and its padding above the rows.
type Rows = rec
  el int,
  rowh int,
  rows int,
  first int,
  last int,
  wish int,
  pad int

-- The longest a list is, in units: what a scene's numbers go to
-- (cell/scene.h, SCENE_UNIT_MAX). Whether the log said a list passed it.
const LONGEST int = 16777216

global saidlong bool = false

-- The rows this description's lists did not show for their length.
global cutrows int = 0

const LISTS int = 64

global lists arr 64 Rows = arr 64 Rows
global nlists int = 0

-- The list that element i is, among this description's, or -1.
fn listof i int -> int = {
  for l in 0..nlists { if lists[l].el == i then return l }
  -1
}

-- The row the next list described is to have in view, -1 for none; and
-- once a list was described with one, that list's key and the row,
-- which outlive a description again, until the description is sent.
global wantrow int = -1

global rowkey u64 = 0
global rowwish int = 0

-- The next list described is scrolled, as little as shows it, to have
-- row i in view: a row picked by a key or from elsewhere, which may be
-- far from the rows the list last described.
fn rowto i int = { wantrow = i }

-- A list's box entered and the room of the rows before the first one
-- described: which rows to describe, from where the scene has the list
-- scrolled to and how tall it last was, the window's height before it
-- was ever laid out.
fn rows k int, b Box, asked int, rowh int -> int, int = {
  if rowh < 1 then panic "ui: FAILED: a list's rows are at least a unit high\n"
  var bb = b
  bb.row = false
  bb.scroll = true
  bb.tail = false
  bb.gap = 0
  key k
  enter bb
  if sunk > 0 then return 0, 0
  let pad = padh current
  let n = min asked (max 0 ((LONGEST - 2 * pad) / rowh))
  if n < asked then cutrows = cutrows + asked - n
  var off = 0
  var view = winh
  let g = int (find (mix els[current].key 2))
  if g != 0 && sent[g].shown then {
    off = int (-sent[g].n.scrolly)
    view = int sent[g].n.h
  }
  if wantrow >= 0 then {
    rowkey = els[current].key
    rowwish = wantrow
  }
  wantrow = -1
  var wish = 0
  if rowkey == els[current].key && rowwish < n then {
    wish = rowwish + 1
    off = toshow rowwish rowh pad off view
  }
  off = clamp off 0 (max 0 (n * rowh + 2 * pad - view))
  let first, last = rowsof off view rowh pad n
  if nlists == LISTS then panic "ui: FAILED: more than 64 lists in a description\n"
  lists[nlists] = Rows { el = current, rowh = rowh, rows = n, first = first, last = last, wish = wish, pad = pad }
  nlists = nlists + 1
  if first > 0 then rect Box { w = FILL, h = first * rowh }
  first, last
}

-- The rows a list scrolled to off describes for a view that high: those
-- in it and OVERSCAN before and after, of n rows of rowh under pad.
fn rowsof off int, view int, rowh int, pad int, n int -> int, int = {
  let top = max 0 (off - pad)
  let first = clamp (top / rowh - OVERSCAN) 0 n
  first, clamp ((top + view) / rowh + 1 + OVERSCAN) first n
}

-- The offset nearest off at which row i of rowh, under pad, is whole in
-- a view that high.
fn toshow i int, rowh int, pad int, off int, view int -> int = {
  let above = i * rowh
  let below = above + rowh + 2 * pad
  if above < off then above else if below > off + view then below - view else off
}

-- The row a list's block described since the description had before
-- elements: one box, made the row's height and the list's width.
fn row before int, rowh int = {
  haskey = false
  if sunk > 0 || count == before then return
  if els[before].kind != BoxElement || els[before].parent != current then panic "ui: FAILED: a list's block describes a row as one box\n"
  for i in before + 1..count {
    if els[i].parent == current then panic "ui: FAILED: a list's block describes a row as one box\n"
  }
  els[before].b.w = FILL
  els[before].b.h = rowh
  els[before].b.minh = 0
  els[before].b.maxh = 0
}

-- The room of the rows after the last one described, and the list left.
fn rowsend last int, rowh int = {
  let l = if sunk == 0 then listof current else -1
  if l >= 0 && last < lists[l].rows then rect Box { w = FILL, h = (lists[l].rows - last) * rowh }
  leave ()
}

-- ---- Kept blocks ----

-- How many kept blocks a description may have. A kept block past the
-- 64th is described at each description.
const MEMOS int = 64

-- A kept block: its box's key, the version it was described at, and
-- where its children are in the half of keptels that the description
-- stamp wrote, with the lists among them in the same half of keptlists.
-- A text among them keeps its shaped line by the slot it had
-- (std.ui.latin.keep); hot when something in it was hovered, held,
-- clicked or had the keys, so that it is described once more when that
-- ends.
type Memo = rec
  key u64,
  version u64,
  stamp int,
  first int,
  n int,
  kids int,
  rowsat int,
  rowsn int,
  hot bool,
  painted bool,
  paint u64

global memos arr 64 Memo = arr 64 Memo
global keptels arr 8192 El = arr 8192 El
global kepttop int = 0

-- The lists in kept blocks, in two halves as keptels: each as the
-- description had it (lists), its element as how far after the block's
-- first child it is. A block put back is so the lists it was described
-- with, whether or not the scene has a group for each: a list that had
-- no node, for want of a free one or of any height, asks for its rows
-- when it gets one (group). One that was scrolled when its node went is
-- described anew (recall): a new node starts at its top, where the
-- rows kept are not.
global keptlists arr 128 Rows = arr 128 Rows

global keptliststop int = 0

-- The description's number, which says which half of keptels it writes;
-- the kept block being described now, -1 for none, and where its
-- children start; whether a press or a field in it had something to
-- say; and whether a list asked for rows since the last description,
-- which describes every kept block again.
global describing int = 0

global memoat int = -1
global memofrom int = 0
global memohot bool = false
global memopaint bool = false
global relist bool = false

-- A box with key k whose children are kept: the block describes them,
-- and is not run again while version is what it was at the description
-- before, the children it described then standing in its place, laid
-- out and compared afresh, so their nodes stay. version is the
-- program's word for everything the block reads: a count it raises
-- when that changes, or a hash of it. The block is run all the same
-- when the pointer is on a press in it that watches it (Box's watch),
-- or a press or a click is on one in it, or a field in it has the
-- keys, a text to read or something new the scene said of it, or had
-- at the description before; when keys wait to be read;
-- when a list asked for rows, or a list in it that was scrolled has no
-- node in the scene any more; and when the description has no room
-- left for its text, or an element before it that the program gave the
-- same key shaped a line of its text to say something else. A kept
-- block in a kept block is part of it.
fn memo k int, version u64, b Box, body (fn) = {
  if !recall k version b then {
    body ()
    retain version
  }
}

-- The kept block's box entered, and its children put back and the box
-- left when they stand: true then, and false when the block is to
-- describe them, which retain ends.
fn recall k int, version u64, b Box -> bool = {
  key k
  enter b
  if sunk > 0 || memoat >= 0 then return false
  memoat = current
  memofrom = count
  memohot = false
  memopaint = false
  let me = els[current].key
  var m = -1
  for i in 0..MEMOS { if memos[i].key == me && memos[i].stamp == describing - 1 then m = i }
  if m < 0 || memos[m].version != version || memos[m].hot || keyn > 0 || relist || grabbing then return false
  let e = memos[m]
  if count + e.n > ELEMENTS || nlists + e.rowsn > LISTS then return false
  let half = (describing + 1) % 2 * ELEMENTS
  var bytes = 0
  for i in 0..e.n {
    let c = ref keptels[half + e.first + i]
    if c.press && (c.key == hover || c.key == held || c.key == click || c.key == down) then return false
    if c.fieldid != 0 && fieldhot c.fieldid then return false
    if c.key == revealkey && revealkey != 0 then return false
    if c.floats then { for q in 0..nended { if endedkeys[q] == c.key then return false } }
    if c.kind == TextElement then {
      if latin.taken c.off then return false
      bytes = bytes + latin.keptbytes c.off
    }
  }
  if bytes > latin.TEXTMAX - latin.said then return false
  for l in 0..e.rowsn {
    let r = keptlists[(describing + 1) % 2 * LISTS + e.rowsat + l]
    let g = int (find (mix keptels[half + e.first + r.el].key 2))
    if r.first > 0 && (g == 0 || !sent[g].shown) then return false
  }
  for i in 0..e.n {
    var c = keptels[half + e.first + i]
    c.parent = if c.parent < 0 then current else count + i - c.parent
    els[count + i] = c
    if c.kind == TextElement then latin.keep (count + i)
    if c.fieldid != 0 then {
      let t = fieldat c.fieldid
      if t >= 0 then fieldtab[t].seen = describing
    }
    if c.b.hover != 0 || c.b.pressed != 0 || c.b.keyed != 0 then looker (count + i)
  }
  for l in 0..e.rowsn {
    var r = keptlists[(describing + 1) % 2 * LISTS + e.rowsat + l]
    r.el = count + r.el
    r.wish = 0
    lists[nlists] = r
    nlists = nlists + 1
  }
  count = count + e.n
  if e.n > 0 then said = count - 1
  els[current].kids = e.kids
  if e.painted then {
    els[current].b.color = e.paint
    memopaint = true
  }
  retain version
  true
}

-- The children described since recall, kept for the next description
-- under the box's key and version, and the box left. Their parents are
-- kept as how far before each its parent is, the box's own children
-- as -1, and the lists among them. A block at whose end the
-- description's elements had run out or its text had been cut is not
-- kept: what it holds may be cut short, and the next description may
-- have the room.
fn retain version u64 = {
  if sunk > 0 || memoat != current then {
    leave ()
    return
  }
  let me = els[current].key
  let n = count - memofrom
  let keepable = kepttop + n <= ELEMENTS && lost == 0 && !latin.textcut
  var m = -1
  for i in 0..MEMOS {
    if memos[i].key == me then m = i
    if m < 0 && (memos[i].key == 0 || memos[i].stamp < describing - 1) then m = i
  }
  if m >= 0 && keepable then {
    let half = describing % 2 * ELEMENTS
    let first = kepttop
    for i in memofrom..count {
      var c = els[i]
      c.parent = if c.parent == current then -1 else i - c.parent
      keptels[half + kepttop] = c
      kepttop = kepttop + 1
    }
    let rowsat = keptliststop
    for l in 0..nlists {
      if lists[l].el >= memofrom && lists[l].el < count then {
        var r = lists[l]
        r.el = r.el - memofrom
        keptlists[describing % 2 * LISTS + keptliststop] = r
        keptliststop = keptliststop + 1
      }
    }
    memos[m] = Memo { key = me, version = version, stamp = describing, first = first, n = n, kids = els[current].kids, rowsat = rowsat, rowsn = keptliststop - rowsat, hot = memohot, painted = memopaint, paint = els[current].b.color }
  } else if m >= 0 && memos[m].key == me then memos[m] = Memo { }
  memoat = -1
  leave ()
}

-- A line of text in color, as wide as it is long.
fn text s str, color u64 = { let _ = latin.line s color NOWRAP (latin.medium ()) }

-- A line of text in color in the weight of a title.
fn title s str, color u64 = { let _ = latin.line s color NOWRAP (latin.semibold ()) }

-- A paragraph: text as wide as its parent lets it be, wrapped at spaces
-- to that width, a word longer than a line broken where the line ends.
-- A "\n" in it starts another line.
fn para s str, color u64 = paraheight s color latin.LINE

-- A paragraph with each line lineheight high, at least a line's own.
fn paraheight s str, color u64, lineheight int = {
  var start = 0
  var many = false
  for j in 0..s.len { if s[j] == 10 then many = true }
  if many then enter Box { w = FILL }
  for j in 0..s.len + 1 {
    if j == s.len || s[j] == 10 then {
      if j == start && many then rect Box { h = max latin.LINE lineheight } else {
        let i = latin.line s[start..j] color NOWRAP (latin.medium ())
        if i >= 0 then {
          els[i].wrap = true
          els[i].lineheight = max latin.LINE lineheight
          els[i].b.w = FILL
        }
      }
      start = j + 1
    }
  }
  if many then leave ()
}

-- A line of text in color as wide as its parent leaves it, FILL, cut with
-- "..." where it is longer, and placed along that width at Start, Center
-- or End where it is not.
fn cut s str, color u64, along Alignment = cutat s color along (latin.medium ())

-- A cut line (cut) in the weight of a title.
fn cuttitle s str, color u64, along Alignment = cutat s color along (latin.semibold ())

-- A cut line (cut) at the weight coord.
fn cutat s str, color u64, along Alignment, coord int = {
  let i = latin.line s color NOWRAP coord
  if i < 0 then return
  els[i].cut = true
  els[i].b.w = FILL
  els[i].b.along = along
}

-- How wide text s is as a line of text, in units: for a program that
-- sizes a box by what it will say. It shapes s, so a program keeps
-- what it asks often.
fn wide s str -> int = latin.width s (latin.medium ())

-- How wide text s is as a line in the weight of a title, in units.
fn widetitle s str -> int = latin.width s (latin.semibold ())

-- Icon i of std.ui.icons, black, or white when white is set.
fn icon i icons.Icon, white bool = {
  let e = add IconElement
  if e < 0 then return
  els[e].icon = i
  els[e].white = white
  els[e].b.w = icons.SIZE
  els[e].b.h = icons.SIZE
}

-- A box with no children that shows the picture of the client of cell c,
-- in grey at half its brightness when dim: a CELL node at the box's place and
-- size, its corners the box's radius round (cell/scene.h, SCENE_NODE_CELL),
-- which only a home may put, one a
-- cell, and which the compositor draws that client's tree in, telling the
-- client the box's size as its tile's. Its node is known by the cell, not
-- by its place, so that a picture that moves elsewhere in a description
-- is the same node and never two at once. The compositor refuses the
-- home's own cell (mycell) there, and a refusal ends the program.
fn show c u32, dim bool, b Box = {
  enter b
  if sunk == 0 then {
    els[current].shows = true
    els[current].cell = c
    els[current].dim = dim
  }
  leave ()
}

-- The keys to the client of cell c from now on, as a press in its picture
-- would give them (cell/scene.h, SCENE_MSG_KEYS): a home's alone, as when
-- it starts an app, whose client may not be the compositor's yet.
fn givekeys w ref Window, c u32 = {
  try send w.out (encode scene.Up { kind = scene.MsgKeys, cell = c })
}

-- The keys back to the home.
fn takekeys w ref Window = givekeys w scene.KEYS_HOME

-- A pressable box with key k, what the block describes its children:
-- its BOX takes the pointer, so a press on anything in it is its own.
-- The block is given what happened to it since the last description,
-- one click at a time (Press), and so is the caller.
fn press k int, b Box, body (fn Press) -> Press = {
  let p = pressed k b
  body p
  leave ()
  p
}

-- A pressable box with key k entered, and what happened to it: press
-- and the fields are made of it.
fn pressed k int, b Box -> Press = {
  key k
  enter b
  if sunk > 0 then return Press { }
  els[current].press = true
  let me = els[current].key
  if hover == me || held == me || click == me then memohot = true
  Press { hovered = hover == me, held = held == me, clicked = click == me }
}

-- ---- Menus (cell/scene.h, "Surfaces") ----

-- A menu with key k, there while open is true: box b, what the block
-- describes its children, on a surface of the scene, so over everything
-- on screen, clipped by nothing but the display and kept on it. It hangs
-- from the box whose block this is, its anchor, and takes no room in
-- it: its left edge at the anchor's and its top at the anchor's bottom,
-- or, for a menu described in a menu, from the anchor's right edge with
-- its first child level with the anchor. Its width is b's, FILL for the
-- anchor's, and its height its content's or b's. While a menu is on
-- screen the compositor gives the pointer and the keys to nothing else:
-- a press outside it or Escape ends it, as does another menu that is
-- not in it, any program's. open is then false, and the window is
-- described once more, for what the program said of it before this
-- call. An end is read in its turn with the presses and the keys: a
-- click made before it is read while the menu is there, and one made
-- after it, on the box that opens the menu say, by the description
-- after the one that read the end. A menu in a menu that is not open is not described, and its
-- open stays as the program left it. A row of it is a press like any
-- other, and the program that reads its click sets open false.
-- A description shows four menus, the scene's count of surfaces
-- (cell/scene.h, SCENE_SURFACES_MAX): a fifth, in the order of the
-- calls, is not shown, its open as the program left it, and the log
-- says so. A menu whose anchor scrolls hangs from the anchor's place
-- and not from what scrolls in it: from the group the anchor is in, or
-- from the anchor's own surface when the anchor is a menu. A menu that
-- closes goes at once: the exit of its box (exitx, exity) is not
-- played.
fn menu k int, open ref bool, b Box, body (fn) = {
  if sunk > 0 then return
  if ended k then {
    if copy open then again ()
    open = false
  }
  if !copy open then return
  key k
  enter b
  float ()
  body ()
  leave ()
}

-- Whether the compositor ended the menu with key k under the box whose
-- block this is.
fn ended k int -> bool = {
  let me = mix els[current].key (u64 k ^ 0x8000000000000000)
  for e in 0..nended { if endedkeys[e] == me then return true }
  false
}

-- The box entered last is a menu: on a surface, and no child that its
-- parent lays out or counts.
fn float = {
  if sunk > 0 then return
  els[current].floats = true
  let p = els[current].parent
  els[p].kids = els[p].kids - 1
}

-- The menus the compositor ended that this description read, by their
-- elements' keys (readinputs): each is described no more in it, so that
-- its surface goes with it, and a menu opened again is a new one. An
-- end waits its turn with the presses and the keys (inputs), so that a
-- click before it is read while its menu is there still and one after
-- it once the menu is gone; one whose menu a description let go before
-- reading it, which came while that menu closed, goes with it (changes).
-- Eight: the scene's four surfaces twice over; ends past them are the
-- next description's.
global endedkeys arr 8 u64 = arr 8 u64

global nended int = 0

-- The surfaces the scene holds of the last description, and of this
-- one's menus how many have a surface and how many of those are new to
-- the scene. A menu past scene.SURFACES is not shown: lostmenus counts
-- them, and saidmenus is the count the log last said. renaming is that
-- the description's nodes are named a second time (changes): a menu
-- whose surface the scene holds has its place then, among those the
-- first naming kept, and a new one only what they leave.
global heldmenus int = 0

global nmenus int = 0
global newmenus int = 0
global lostmenus int = 0
global renaming bool = false
global saidmenus int = 0

-- ---- Fields (cell/scene.h, "Fields") ----

-- A field with key k, f's, its text in color: one line in a box as b
-- says, the whole box the field's to press. True when this description
-- reads its text submitted, by Enter in it or by ask: fieldtext is the
-- text then.
fn field k int, f ref Field, b Box, color u64 -> bool = hinted k f b color "" color

-- A field that shows hint in hintcolor while it is empty, true as field
-- is.
fn hinted k int, f ref Field, b Box, color u64, hint str, hintcolor u64 -> bool = latin.field k f b color hint hintcolor (latin.medium ()) 0

-- How many fields a window has at most, shown or parked: what a scene
-- holds (cell/scene.h, SCENE_FIELDS_MAX). One past them is not shown,
-- and the log says so.
const FIELDS int = 8

-- What the kit knows of a field: whose it is, a Field's id, 0 for a
-- free entry; its node in the scene, 0 while it has none; whether it
-- has text and how high its rows are, as the scene last said; the
-- revision of its text as the program last read it; the description
-- that last had it and the one that last parked it; news, that the
-- scene said something of it no description has read; and the most
-- bytes it holds, as its program says.
type Fielded = rec
  id u64,
  node u32,
  full bool,
  high int,
  told u32,
  seen int,
  parked int,
  news bool,
  limit int

global fieldtab arr 8 Fielded = arr 8 Fielded
global nextfield u64 = 0
global saidfields bool = false

-- A field's node is known by its record's id, whatever box it is in, so
-- that it keeps its node, and with it its text, when its box moves.
const FIELDKEY u64 = 0x4649454C44

-- Where a parked field's node is: under the root, this far left of it.
const PARKED f32 = -1048576.0

-- The colour behind a field's selection.
const SELECTED u64 = 0x3C003B0039003500

-- The entry of the field with this id, -1 for none.
fn fieldat id u64 -> int = {
  for t in 0..FIELDS { if id != 0 && fieldtab[t].id == id then return t }
  -1
}

-- Field f's entry, made when it has none, and this description's: -1
-- when the window has FIELDS fields already.
fn fieldfor f ref Field -> int = {
  if f.id == 0 then {
    nextfield = nextfield + 1
    f.id = nextfield
  }
  var t = fieldat f.id
  if t < 0 then {
    for q in 0..FIELDS { if t < 0 && fieldtab[q].id == 0 then t = q }
    if t < 0 then {
      if !saidfields then print "ui: more than 8 fields in a window: the rest are not shown\n"
      saidfields = true
      return -1
    }
    fieldtab[t] = Fielded { id = f.id }
  }
  if f.limit < 0 || f.limit > scene.FIELD_MAX then panic "ui: FAILED: a field's limit is 0, for the most a field holds, to 65536 bytes\n"
  fieldtab[t].seen = describing
  fieldtab[t].limit = f.limit
  t
}

-- Whether the field with this id has something for a description to
-- read: the keys, a paste's ticket, something the scene said, or the
-- oldest text that waits.
fn fieldhot id u64 -> bool = {
  let t = fieldat id
  focus == id || pastefor == id || t >= 0 && fieldtab[t].news || ntexts > 0 && load u64 texts 0 == id
}

-- Field f's text kept though this description shows nothing of it: its
-- node stays in the scene, under the root and out of sight, and it has
-- the keys no more. A field described where nothing of it shows is
-- parked too. A kept block that parks a field is described again the
-- next time: put back as it stood, it would park nothing, and the
-- field would go.
fn park f ref Field = {
  let t = fieldat f.id
  if t < 0 then return
  fieldtab[t].seen = describing
  fieldtab[t].parked = describing
  if memoat >= 0 then memohot = true
  if focus == f.id then letgo ()
}

-- The fields this description parked and did not show, each put as it
-- was last sent, but under the root at PARKED: for changes, after it
-- named the description's nodes.
fn parkfields = {
  for t in 0..FIELDS {
    let e = ref fieldtab[t]
    let id = int e.node
    if e.id == 0 || e.parked != describing || id == 0 || !sent[id].live || sent[id].stamp == stamp || sent[id].key != mix FIELDKEY e.id then continue
    var n = sent[id].n
    n.parent = 0
    n.x = PARKED
    n.y = 0
    let _ = queue (claim sent[id].key 0) n 0 0
  }
}

-- The entries of fields that have no node and that this description
-- did not have are free again: for changes, after its sweep.
fn freefields = {
  for t in 0..FIELDS {
    let e = ref fieldtab[t]
    let id = int e.node
    if e.id == 0 then continue
    if id != 0 && (!sent[id].live || sent[id].key != mix FIELDKEY e.id) then e.node = 0
    if e.node == 0 && e.seen != describing then {
      if focus == e.id then focus = 0
      fieldtab[t] = Fielded { }
    }
  }
}

-- What the program does to its fields, which whoever sends a
-- description's nodes sends after them (fieldout): to a field by its
-- id, or the next part of a text asked of the node that said it. The
-- bytes of each are fieldbytes[off..off + len]. A part asked for has
-- the last of FIELDOUTS to itself: the scene tells a program one text
-- at a time, and one that asks for no next part hears no other. typed
-- is that the bytes are characters the person typed (fieldkeys), which
-- the next one joins.
type FieldOut = rec
  id u64,
  node u32,
  verb scene.FieldVerb,
  revision u32,
  start u32,
  end u32,
  off int,
  len int,
  typed bool

const FIELDOUTS int = 32

global fieldouts arr 32 opt FieldOut = arr 32 opt FieldOut
global fieldoffs arr 32 int = arr 32 int
global nfieldouts int = 0
global fieldbytes arr 131072 byte = arr 131072 byte
global nfieldbytes int = 0
global saidfieldouts bool = false

fn fieldop o FieldOut, s str = {
  let most = if o.verb == scene.FieldRead then FIELDOUTS else FIELDOUTS - 1
  if nfieldouts >= most || nfieldbytes + s.len > fieldbytes.len || s.len > scene.FIELD_MAX then {
    if !saidfieldouts then print "ui: more than 31 changes to fields, or 131072 bytes of them, wait for a frame, or one is of more than 65536 bytes: lost\n"
    saidfieldouts = true
    return
  }
  for i in 0..s.len { fieldbytes[nfieldbytes + i] = s[i] }
  var q = o
  q.off = nfieldbytes
  q.len = s.len
  fieldouts[nfieldouts] = Some q
  fieldoffs[nfieldouts] = nfieldbytes
  nfieldouts = nfieldouts + 1
  nfieldbytes = nfieldbytes + s.len
  changed = true
}

-- Change i's record for the scene: of node 0, which whoever sends
-- leaves out, when its field has no node.
fn fieldout i int -> scene.FieldDone = {
  if let o = fieldouts[i] then {
    var node = o.node
    if o.id != 0 then {
      let t = fieldat o.id
      node = if t < 0 then 0 else fieldtab[t].node
    }
    return scene.FieldDone { id = node, verb = o.verb, revision = o.revision, start = o.start, end = o.end, size = u32 o.len }
  }
  scene.FieldDone { id = 0, verb = scene.FieldBlur }
}

-- Character c, typed before the scene said the field with the keys has
-- them, put into that field: with the characters typed just before it
-- where they are the last change, so that what a description's keys
-- typed is one change however many they were, and one step to undo.
fn typed c byte = {
  if nfieldouts > 0 && nfieldbytes < fieldbytes.len then {
    if let o = fieldouts[nfieldouts - 1] then {
      if o.typed && o.id == focus && o.off + o.len == nfieldbytes then {
        fieldbytes[nfieldbytes] = c
        nfieldbytes = nfieldbytes + 1
        var q = o
        q.len = o.len + 1
        fieldouts[nfieldouts - 1] = Some q
        return
      }
    }
  }
  onebyte[0] = c
  fieldop FieldOut { id = focus, verb = scene.FieldInsert, typed = true } onebyte[0..1]
  onebyte[0] = 0
}

-- The changes went, and their bytes are erased.
fn fieldssent = {
  erasebytes fieldbytes[0..nfieldbytes]
  nfieldouts = 0
  nfieldbytes = 0
  saidfieldouts = false
}

-- s in place of field f's selection, as the person's own edit: what a
-- paste gives. A text longer than the field has room for goes in as
-- far as it fits. Nothing for a field no description has had.
fn paste f ref Field, s str = if f.id != 0 then fieldop FieldOut { id = f.id, verb = scene.FieldInsert } s

-- Field f has the keys, with all of its text selected: a paste after
-- it takes the text's place, and is one step to undo. Nothing for a
-- field no description has had.
fn selectall f ref Field = if f.id != 0 then {
  if focus != f.id then {
    focus = f.id
    confirmed = false
  }
  fieldop FieldOut { id = f.id, verb = scene.FieldFocus, start = scene.FIELD_ALL } ""
}

-- Field f's text asked for, as its submit chord asks: a description
-- after this reads it submitted.
fn ask f ref Field = if f.id != 0 then fieldop FieldOut { id = f.id, verb = scene.FieldSubmit } ""

-- Bytes start..end of field f's text as the program last read it
-- become s, moved past what the person typed since; at 0, 0, s goes
-- before the text whatever came since. start is not after end: the
-- scene refuses such an edit, and a refusal ends the program (handle).
fn replace f ref Field, start int, end int, s str = {
  let t = fieldat f.id
  if t >= 0 then fieldop FieldOut { id = f.id, verb = scene.FieldEdit, revision = fieldtab[t].told, start = u32 start, end = u32 end } s
}

-- The texts the scene told that no description has read, the oldest
-- first: each the id of its field, what it is (scene.TEXT_SUBMIT and
-- the others), its field's revision and its length, TEXTHEAD bytes,
-- then its bytes. ntexts whole ones are the first textsn bytes; the one
-- being told in parts is after them, partial bytes of it here so far,
-- -1 for none, and skipping is that it has no field or no room and is
-- read to its end for nothing. headage is how many descriptions the
-- oldest has waited: one no description's field reads goes after four.
const TEXTS int = 131072

const TEXTHEAD int = 24

global texts arr 131072 byte = arr 131072 byte
global textsn int = 0
global ntexts int = 0
global partial int = -1
global skipping bool = false
global headage int = 0

-- The text a description read from a field, submitted, copied or cut:
-- fieldtext[0..fieldlen], until a description reads another. tookat is
-- the description that read it: each reads one.
global fieldtext arr 65536 byte = arr 65536 byte

global fieldlen int = 0
global tookat int = 0

-- The text read is erased: for a program that read a secret.
fn forget = {
  erasebytes fieldtext[0..fieldlen]
  fieldlen = 0
}

-- The oldest text taken out of texts, the one in parts moving up with
-- the rest, and where the last of them were erased.
fn droptext = {
  let n = TEXTHEAD + int (load u32 texts 16)
  let end = textsn + (if partial >= 0 && !skipping then TEXTHEAD + partial else 0)
  for i in n..end { texts[i - n] = texts[i] }
  erasebytes texts[end - n..end]
  textsn = textsn - n
  ntexts = ntexts - 1
  headage = 0
}

-- A part of a text the scene tells (scene.TextSaid), kept until the
-- text is whole, and the part after it asked for.
fn textsaid m scene.Msg = {
  if m.len < scene.TEXT_BYTES then return
  let t = try decode scene.TextSaid m[0..scene.TEXT_BYTES]
  let n = int t.size
  let total = int t.total
  if m.len != scene.TEXT_BYTES + n || int t.offset + n > total then return
  if t.offset == 0 then {
    var id = u64 0
    for q in 0..FIELDS {
      if fieldtab[q].id != 0 && fieldtab[q].node == t.node then id = fieldtab[q].id
    }
    skipping = id == 0 || total > fieldtext.len || textsn + TEXTHEAD + total > TEXTS
    if skipping && id != 0 then print "ui: a field's text of " total " bytes has no room here: lost\n"
    partial = 0
    if !skipping then {
      store texts textsn id
      store texts (textsn + 8) t.what
      store texts (textsn + 12) t.revision
      store texts (textsn + 16) (u32 total)
    }
  }
  if partial != int t.offset then return
  if !skipping then {
    for i in 0..n { texts[textsn + TEXTHEAD + partial + i] = m[scene.TEXT_BYTES + i] }
  }
  partial = partial + n
  if partial < total then {
    fieldop FieldOut { node = t.node, verb = scene.FieldRead, revision = t.serial, start = u32 partial } ""
    return
  }
  partial = -1
  if skipping then return
  textsn = textsn + TEXTHEAD + total
  ntexts = ntexts + 1
  changed = true
}

-- What the scene says of a field (scene.FieldSaid): whether it has
-- text, how high its rows are and whether it has the keys, for the
-- next description. The field the scene says has the keys has them
-- here; one that lost them has them here no more, unless the program
-- gave it them since (grab) and the scene has not said so yet.
fn fieldsaid f scene.FieldSaid = {
  for t in 0..FIELDS {
    let e = ref fieldtab[t]
    if e.id == 0 || e.node != f.node then continue
    e.full = f.len > 0
    e.high = int f.height
    e.news = true
    if f.flags & scene.FIELD_KEYS != 0 then {
      focus = e.id
      confirmed = true
    } else if focus == e.id && confirmed then focus = 0
    changed = true
  }
}

-- The scene has said that the field that has the keys here has them:
-- until then the characters typed come here (fieldkeys). The field a
-- paste's key was typed in, and the key's ticket, until that field's
-- description says it.
global confirmed bool = false

global pastefor u64 = 0
global pasteticket u32 = 0
global onebyte arr 1 byte = arr 1 byte

-- The keys that wait, read for the field that has the keys, at its
-- description: Escape takes the keys from it, and those after it are
-- the program's; a paste's key is the field's to say, with its ticket;
-- and until the scene has said the field has the keys, a character,
-- which the scene sent here before it knew, is put into the field. The
-- rest are left for the program: the scene sent them on because the
-- field has no use for them.
fn fieldkeys = {
  var left = 0
  for q in 0..keyn {
    let code = keycodes[q]
    let mods = keymods[q]
    let c = character code mods
    var mine = focus != 0
    if !mine then { } else if code == KEY_ESC then letgo () else if mods == scene.MOD_META && code == KEY_V then {
      pastefor = focus
      pasteticket = keygestures[q]
    } else if !confirmed && c != 0 then typed c else mine = false
    if mine then continue
    keycodes[left] = code
    keymods[left] = mods
    keygestures[left] = keygestures[q]
    left = left + 1
  }
  keyn = left
}

-- Field f read by this description, its entry t: the keys it takes
-- (grab), what the scene last said of it, the paste typed in it, and
-- its text when the oldest that waits is its and this description has
-- read none: true for one submitted.
fn fieldread f ref Field, t int -> bool = {
  let e = ref fieldtab[t]
  e.news = false
  if grabbing then {
    grabbing = false
    if focus != f.id then {
      focus = f.id
      confirmed = false
      fieldop FieldOut { id = f.id, verb = scene.FieldFocus } ""
    }
  }
  if focus == f.id then fieldkeys ()
  f.full = e.full
  f.keyed = focus == f.id
  f.pasted = false
  f.ticket = 0
  f.copied = false
  if pastefor == f.id then {
    f.pasted = true
    f.ticket = pasteticket
    pastefor = 0
  }
  var submitted = false
  if ntexts > 0 && tookat != describing && load u64 texts 0 == f.id then {
    let what = load u32 texts 8
    e.told = load u32 texts 12
    fieldlen = int (load u32 texts 16)
    for i in 0..fieldlen { fieldtext[i] = texts[TEXTHEAD + i] }
    droptext ()
    tookat = describing
    if what == scene.TEXT_SUBMIT then submitted = true else f.copied = true
  }
  if f.keyed || submitted || f.copied || f.pasted then memohot = true
  submitted
}

-- ---- Keys ----

const KEYS int = 64

global keycodes arr 64 u32 = arr 64 u32
global keymods arr 64 u32 = arr 64 u32
global keygestures arr 64 u32 = arr 64 u32
global keyn int = 0

-- The kernel's KEY_* codes the kit and its programs read.
const KEY_ESC u32 = 1

const KEY_ENTER u32 = 28
const KEY_V u32 = 47
const KEY_UP u32 = 103
const KEY_LEFT u32 = 105
const KEY_RIGHT u32 = 106
const KEY_DOWN u32 = 108

-- The number of keys that came since the last description, or waited
-- behind a press, at most KEYS a description and the rest waiting for
-- the next, and are the program's, keycodes[0..n] and keymods[0..n]:
-- all of them while no field has the keys and none is about to take
-- them (grab), else none. What a field that has the keys leaves of
-- them is in keycodes[0..keyn] after its description, for a program
-- that reads keys beside its fields.
fn keys -> int = if focus == 0 && !grabbing then keyn else 0

-- The first n of the keys taken out: the program read them. A field that
-- takes the keys in this description (grab) has the characters after
-- them, and a description again does not read them twice.
fn used n int = {
  let k = min n keyn
  for q in k..keyn {
    keycodes[q - k] = keycodes[q]
    keymods[q - k] = keymods[q]
    keygestures[q - k] = keygestures[q]
  }
  keyn = keyn - k
}

-- No field has the keys: they are the program's (keys).
fn letgo = {
  if focus != 0 then fieldop FieldOut { id = focus, verb = scene.FieldBlur } ""
  focus = 0
  grabbing = false
}

-- The character of a key on a US keyboard, shifted when SHIFT is held: the
-- letters, the digits, the main block's punctuation and the space; 0 for
-- any other key, and for any key with another modifier held, so that a
-- shortcut is never typed. By code from KEY_1, 2, to KEY_SLASH, 53.
const PLAIN str = "1234567890-=\0\0qwertyuiop[]\0\0asdfghjkl;'`\0\\zxcvbnm,./"

const SHIFTED str = "!@#$%^&*()_+\0\0QWERTYUIOP{}\0\0ASDFGHJKL:\"~\0|ZXCVBNM<>?"

fn character code u32, mods u32 -> byte = {
  if mods & (0xFFFFFFFF ^ scene.MOD_SHIFT) != 0 then return 0
  if code == 57 then return 32
  if code < 2 || code > 53 then return 0
  if mods & scene.MOD_SHIFT != 0 then SHIFTED[int code - 2] else PLAIN[int code - 2]
}

-- ---- Layout ----

fn min a int, b int -> int = if a < b then a else b
fn max a int, b int -> int = if a > b then a else b

-- A size as its parent counts it before it shares out what is left: a
-- fixed one, else the content's.
fn base n int, hug int -> int = if n > 0 then n else hug

-- v no more than hi where there is one, and no less than lo: a box's
-- size within its minimum and maximum, the minimum the stronger.
fn bound v int, lo int, hi int -> int = {
  let a = if hi > 0 && v > hi then hi else v
  if a < lo then lo else a
}

fn padw i int -> int = els[i].b.pad + els[i].b.padx
fn padh i int -> int = els[i].b.pad + els[i].b.pady
fn gaps i int -> int = if els[i].kids > 1 then els[i].b.gap * (els[i].kids - 1) else 0

-- The tree laid out, in passes over the flat array: the hugged widths
-- last to first, the widths first to last, then the heights the same
-- way, which wrapped text needs the widths for, and the places.
-- A box's size stays within its minimum and maximum, whichever way it
-- got it. Of the children that share what a parent has left (FILL),
-- those whose even share is past their maximum or short of their
-- minimum are given that first, and the others share what then is
-- left, the same again among them; where its children leave room the
-- parent's alignment along its axis places them in it.
fn layout = {
  widths false
  var i = count - 1
  while i >= 0 {
    hugh i
    i = i - 1
  }
  for j in 0..count { heightof j }
  for j in 0..count { place j }
}

-- May also be queried during description, before admitting more content.
fn widths provisional bool = {
  var i = count - 1
  while i >= 0 {
    hugw i
    i = i - 1
  }
  for j in 0..count { widthof j }
  if provisional then {
    for j in 0..count {
      els[j].cw = 0
      els[j].fw = 0
      els[j].ww = 0
    }
  }
}

fn hugw i int = {
  let kind = els[i].kind
  if kind == TextElement then els[i].hw = latin.wide i else if kind == IconElement then els[i].hw = icons.SIZE else {
    let inner = if els[i].b.row then els[i].cw + gaps i else els[i].cw
    els[i].hw = bound (base els[i].b.w (inner + 2 * padw i)) els[i].b.minw els[i].b.maxw
  }
  let p = els[i].parent
  if p < 0 || els[i].floats then return
  let b = els[i].hw
  if els[p].b.row then {
    els[p].cw = els[p].cw + b
    if els[i].b.w < 0 then {
      els[p].ww = els[p].ww - els[i].b.w
      if els[i].b.minw != 0 || els[i].b.maxw != 0 then els[p].boundw = true
    } else els[p].fw = els[p].fw + b
  } else els[p].cw = max els[p].cw b
}

fn widthof i int = {
  let p = els[i].parent
  if p < 0 then els[i].w = winw else if els[i].floats then els[i].w = if els[i].b.w < 0 then bound els[p].w els[i].b.minw els[i].b.maxw else els[i].hw else {
    let n = els[i].b.w
    if els[p].b.row then {
      if n < 0 && !els[i].heldw then {
        let share = bound (els[p].leftw * -n / els[p].wleft) els[i].b.minw els[i].b.maxw
        els[p].leftw = max 0 (els[p].leftw - share)
        els[p].wleft = els[p].wleft + n
        els[p].takenw = els[p].takenw + share
        els[i].w = share
      } else if n >= 0 then els[i].w = els[i].hw
    } else els[i].w = if n < 0 then bound (max 0 (els[p].w - 2 * padw p)) els[i].b.minw els[i].b.maxw else els[i].hw
  }
  if els[i].kind == BoxElement && els[i].b.row then {
    els[i].leftw = max 0 (els[i].w - 2 * padw i - gaps i - els[i].fw)
    els[i].wleft = els[i].ww
    els[i].takenw = 0
    if els[i].boundw then hold i true
  }
}

-- Box p's children that share what it has left along its axis, the
-- width when wide, else the height, and whose even share is past their
-- maximum or short of their minimum: those are given that, held, and
-- the others share what is left after them, which may put another past
-- its bound, so they are looked through again until none is, at most
-- once a child. Where some are short of a minimum and others past a
-- maximum, the side that is out by more is held first and the other
-- looked at again with what that leaves, as CSS's flexible boxes do:
-- a minimum then takes from a sibling that had a maximum to spare. The
-- sizes do not depend on the children's order but for the units a
-- share's rounding leaves, which the later to share take, each within
-- its maximum. A box's children come after it with what is in them, up
-- to the first element that is not in it.
fn hold p int, wide bool = {
  var j = p + 1
  while j < count && els[j].parent >= p {
    if els[j].parent == p then { if wide then els[j].heldw = false else els[j].heldh = false }
    j = j + 1
  }
  for _ in 0..els[p].kids {
    let left = if wide then els[p].leftw else els[p].lefth
    let weights = if wide then els[p].wleft else els[p].hleft
    var over = 0
    var under = 0
    j = p + 1
    while j < count && els[j].parent >= p {
      if shares j p wide then {
        let even = left * -(if wide then els[j].b.w else els[j].b.h) / weights
        let b = bounded j even wide
        if b > even then over = over + b - even else under = under + even - b
      }
      j = j + 1
    }
    if over == 0 && under == 0 then break
    j = p + 1
    while j < count && els[j].parent >= p {
      if shares j p wide then {
        let n = if wide then els[j].b.w else els[j].b.h
        let even = left * -n / weights
        let b = bounded j even wide
        if b > even && over >= under || b < even && under >= over then {
          if wide then {
            els[j].heldw = true
            els[j].w = b
            els[p].leftw = max 0 (els[p].leftw - b)
            els[p].wleft = els[p].wleft + n
            els[p].takenw = els[p].takenw + b
          } else {
            els[j].heldh = true
            els[j].h = b
            els[p].lefth = max 0 (els[p].lefth - b)
            els[p].hleft = els[p].hleft + n
            els[p].takenh = els[p].takenh + b
          }
        }
      }
      j = j + 1
    }
  }
}

-- Whether element j is a child of p that shares what p has left along
-- its axis and is not yet held.
fn shares j int, p int, wide bool -> bool = {
  if els[j].parent != p || els[j].b.overlay || els[j].floats then return false
  if wide then els[j].b.w < 0 && !els[j].heldw else els[j].b.h < 0 && !els[j].heldh
}

-- A share within element j's minimum and maximum along the axis.
fn bounded j int, share int, wide bool -> int = if wide then bound share els[j].b.minw els[j].b.maxw else bound share els[j].b.minh els[j].b.maxh

fn hugh i int = {
  let kind = els[i].kind
  if kind == TextElement then els[i].hh = latin.height i else if kind == IconElement then els[i].hh = icons.SIZE else {
    let inner = if els[i].b.row then els[i].ch else els[i].ch + gaps i
    els[i].hh = bound (base els[i].b.h (inner + 2 * padh i)) els[i].b.minh els[i].b.maxh
  }
  let p = els[i].parent
  if p < 0 || els[i].b.overlay || els[i].floats then return
  let b = els[i].hh
  if !els[p].b.row then {
    els[p].ch = els[p].ch + b
    if els[i].b.h < 0 then {
      els[p].wh = els[p].wh - els[i].b.h
      if els[i].b.minh != 0 || els[i].b.maxh != 0 then els[p].boundh = true
    } else els[p].fh = els[p].fh + b
  } else els[p].ch = max els[p].ch b
}

-- An element's height, from its parent's, and what a column has left
-- for its children that share.
fn heightof i int = {
  let p = els[i].parent
  if p < 0 || els[i].b.overlay then els[i].h = winh else if els[i].floats then els[i].h = els[i].hh else {
    let n = els[i].b.h
    if !els[p].b.row then {
      if n < 0 && !els[i].heldh then {
        let share = bound (els[p].lefth * -n / els[p].hleft) els[i].b.minh els[i].b.maxh
        els[p].lefth = max 0 (els[p].lefth - share)
        els[p].hleft = els[p].hleft + n
        els[p].takenh = els[p].takenh + share
        els[i].h = share
      } else if n >= 0 then els[i].h = els[i].hh
    } else els[i].h = if n < 0 then bound (max 0 (els[p].h - 2 * padh p)) els[i].b.minh els[i].b.maxh else els[i].hh
  }
  if els[i].kind == BoxElement && !els[i].b.row then {
    els[i].lefth = max 0 (els[i].h - 2 * padh i - gaps i - els[i].fh)
    els[i].hleft = els[i].wh
    els[i].takenh = 0
    if els[i].boundh then hold i false
  }
}

-- An element's place, from its parent's, a menu's from its anchor's
-- (menu); then where its own children start along its axis, after its
-- padding and as far as its alignment along it moves them in what they
-- leave.
fn place i int = {
  let p = els[i].parent
  if p < 0 || els[i].b.overlay then {
    if p >= 0 then assert p == 0
    els[i].x = 0
    els[i].y = 0
  } else if els[i].floats then {
    var a = p
    while a > 0 && !els[a].floats { a = els[a].parent }
    els[i].x = if a > 0 then els[p].x + els[p].w else els[p].x
    els[i].y = if a > 0 then els[p].y - padh i else els[p].y + els[p].h
  } else if !els[p].b.row then {
    els[i].x = els[p].x + padw p + max 0 (els[p].w - 2 * padw p - els[i].w) * int (u32 els[p].b.across) / 2
    els[i].y = els[p].y + els[p].cursor
    els[p].cursor = els[p].cursor + els[i].h + els[p].b.gap
  } else {
    els[i].x = els[p].x + els[p].cursor
    els[i].y = els[p].y + padh p + max 0 (els[p].h - 2 * padh p - els[i].h) * int (u32 els[p].b.across) / 2
    els[p].cursor = els[p].cursor + els[i].w + els[p].b.gap
  }
  if els[i].kind != BoxElement then return
  let inner = if els[i].b.row then els[i].w - 2 * padw i else els[i].h - 2 * padh i
  let fixed = if els[i].b.row then els[i].fw else els[i].fh
  let taken = if els[i].b.row then els[i].takenw else els[i].takenh
  let used = fixed + gaps i + taken
  let start = if els[i].b.row then padw i else padh i
  els[i].cursor = start + max 0 (inner - used) * int (u32 els[i].b.along) / 2
}

-- The content's extent along a box's axis from its start, its padding at
-- both ends included: what a scroll box scrolls over.
fn extent i int -> int = {
  let pad = if els[i].b.row then padw i else padh i
  let end = if els[i].kids > 0 then els[i].cursor - els[i].b.gap else els[i].cursor
  end + pad
}

-- ---- Text ----

const NOWRAP int = 1073741824

-- ---- Reconciliation: the scene's nodes ----

const NODES int = 4096
const SLOTS int = 8192

-- What was last sent for node id: the node's key, the element it is of,
-- the record and, at (id - 1) * 256 in senttext, its text. stamp is the
-- description that last named it; one older at its end goes.
type Sent = rec
  live bool,
  shown bool,
  stamp int,
  key u64,
  owner u64,
  n scene.Node,
  styled bool,
  outx f32,
  outy f32,
  rowh int,
  rows int,
  rowfirst int,
  rowlast int,
  rowpad int

global sent buffer 4097 Sent = buffer 4097 Sent
global senttext arr 1048576 byte = arr 1048576 byte
global slots arr 8192 u16 = arr 8192 u16

-- The ids no node has, in a ring: one is taken at its head and given
-- back at its tail, so that an id is used again as late as may be. A
-- box that leaves by a motion (Box's exitx, exity) keeps its node in
-- the scene until the motion rests, with what was under it, while its
-- ids are free here: leaving marks the id of such a node and of each
-- node under it, and the description that takes one of them first has
-- whatever the scene still holds under it go (changes).
global free arr 4096 u16 = arr 4096 u16

global freehead int = 0
global freecount int = 0
global leaving arr 4097 bool = arr 4097 bool
global stamp int = 0

-- The records the last description sent: node puts and deletes. dropped
-- counts the nodes of it that had no id, which are not shown; saiddropped
-- is the count the log last said.
global records int = 0

global puts int = 0
global deletes int = 0
global dropped int = 0
global saiddropped int = 0

-- What the last description took, in ticks: the program's calls, the
-- layout, and the comparison and the records.
global buildticks int = 0

global layoutticks int = 0
global reconcileticks int = 0

-- The node of key k, or 0.
fn find k u64 -> u32 = {
  var s = int (k & 8191)
  for _ in 0..SLOTS {
    let id = slots[s]
    if id == 0 then return 0
    if sent[int id].key == k then return u32 id
    s = (s + 1) % SLOTS
  }
  0
}

fn insert k u64, id u32 = {
  var s = int (k & 8191)
  while slots[s] != 0 { s = (s + 1) % SLOTS }
  slots[s] = u16 id
}

-- The node claim would give key k that is there already, or 0.
fn had k u64 -> u32 = {
  var key = k
  var id = find key
  while id != 0 && sent[int id].stamp == stamp {
    key = mix key 77
    id = find key
  }
  id
}

-- The node of key k for element owner in this description: the one it
-- had, or a new one; 0 when every id is taken. A key named twice in one
-- description is mixed again, so that the second has a node of its own.
fn claim k u64, owner u64 -> u32 = {
  var key = k
  var id = find key
  while id != 0 && sent[int id].stamp == stamp {
    key = mix key 77
    id = find key
  }
  if id == 0 then {
    if freecount == 0 then {
      dropped = dropped + 1
      return 0
    }
    id = u32 free[freehead]
    freehead = (freehead + 1) % NODES
    freecount = freecount - 1
    let slot = Sent { live = true, key = key, n = scene.Node { kind = scene.Group } }
    if int id == sent.len then push sent slot else sent[int id] = slot
    insert key id
  }
  sent[int id].stamp = stamp
  sent[int id].owner = owner
  id
}

-- Node id as n with its payload bytes: a record when it
-- differs from what was last sent.
fn update id u32, n scene.Node, bytes str -> bool = {
  let len = bytes.len
  if id == 0 then return false
  var m = n
  m.id = id
  m.textsize = u32 len
  let i = int id
  if sent[i].shown && same sent[i].n m && sametext i bytes then return false
  sent[i].n = m
  sent[i].shown = true
  for k in 0..len { senttext[(i - 1) * 256 + k] = bytes[k] }
  puts = puts + 1
  true
}

fn same a scene.Node, b scene.Node -> bool = {
  if a.kind != b.kind || a.parent != b.parent || a.order != b.order || a.x != b.x || a.y != b.y || a.w != b.w || a.h != b.h then return false
  if a.color != b.color || a.bordercolor != b.bordercolor || a.border != b.border || a.paint != b.paint || a.flags != b.flags || a.blur != b.blur then return false
  if a.scrollx != b.scrollx || a.scrolly != b.scrolly || a.contentw != b.contentw || a.contenth != b.contenth then return false
  if a.em != b.em || a.weight != b.weight || a.textsize != b.textsize || a.saidsize != b.saidsize || a.cell != b.cell then return false
  for i in 0..4 { if a.radii[i] != b.radii[i] || a.source[i] != b.source[i] then return false }
  a.kind != scene.Outline && a.kind != scene.GlyphRun || scene.samename a.resource b.resource
}

fn sametext i int, bytes str -> bool = {
  for k in 0..bytes.len { if senttext[(i - 1) * 256 + k] != bytes[k] then return false }
  true
}

-- The nodes of this description, in the order of the calls, before
-- their orders are given and they are compared: the node's id, its record
-- and where its payload is in the description's (payload); where it comes in from and goes out to;
-- and how it looks in its states (want): hovered, pressed and keyed
-- the colour, 0 for as it is, or for an icon hovered or pressed (flip)
-- its other one, whose row of the atlas is flipy.
type Out = rec
  id u32,
  n scene.Node,
  off int,
  len int,
  inx f32,
  iny f32,
  outx f32,
  outy f32,
  hover u64,
  pressed u64,
  keyed u64,
  flip bool,
  flipy f32

global outs buffer 4096 Out = buffer 4096 Out
global nout int = 0

-- The look last sent for a node in a state, at three times its id for
-- hovered, one more for pressed and two more for keyed: the fields of
-- cell/scene.h's struct scene_state, 0 for none, and the colour or the
-- source.
type Look = rec fields u32, color u64, source arr 4 f32

global looks arr 12291 Look = arr 12291 Look

-- The node of element i queued last shows the element's states, when
-- it names any: a box its hover, pressed and keyed fills, a text's
-- nodes its inks, an icon its other one.
fn want i int = {
  let o = ref outs[nout - 1]
  o.hover = els[i].b.hover
  o.pressed = els[i].b.pressed
  o.keyed = els[i].b.keyed
  if els[i].kind == IconElement && (o.hover != 0 || o.pressed != 0) then {
    o.flip = true
    o.flipy = f32 (icons.srcy (int (u32 els[i].icon)) (!els[i].white))
  }
}

-- The look node j of this description is to have in state s, 0 hovered,
-- 1 pressed and 2 keyed.
fn lookfor j int, s int -> Look = {
  let color = if s == 0 then outs[j].hover else if s == 1 then outs[j].pressed else outs[j].keyed
  if color == 0 then return Look { }
  if !outs[j].flip || s == 2 then return Look { fields = scene.STATE_COLOR, color = color }
  var l = Look { fields = scene.STATE_SOURCE, source = outs[j].n.source }
  l.source[1] = outs[j].flipy
  l
}

fn samelook a Look, b Look -> bool = {
  if a.fields != b.fields || a.color != b.color then return false
  for i in 0..4 { if a.source[i] != b.source[i] then return false }
  true
}

-- The states' records this description sends, for the caller of
-- changes to write after the nodes' own (frame): a node's look in each
-- state where it is not the one last sent, hovered, pressed and
-- focused (cell/scene.h, "States"), none taking one back. Three a node
-- at most.
global stateouts arr 12288 scene.State = arr 12288 scene.State

global nstates int = 0

-- The looks of this description's nodes held against the ones last
-- sent, and stateouts made of what differs. A node that is new to the
-- scene, or of another kind than it was, which the scene makes anew,
-- has none there. Nothing to do when no element names a look and no
-- node had one at the description before (styled).
fn restyle = {
  if nlookers == 0 && !styled then return
  styled = false
  for j in 0..nout {
    let id = int outs[j].id
    let named = outs[j].hover != 0 || outs[j].pressed != 0 || outs[j].keyed != 0
    if !sent[id].shown || sent[id].n.kind != outs[j].n.kind then {
      for st in 0..3 { looks[3 * id + st] = Look { } }
    }
    if !named && !sent[id].styled then continue
    for st in 0..3 {
      let wanted = lookfor j st
      if !samelook wanted looks[3 * id + st] then {
        looks[3 * id + st] = wanted
        stateouts[nstates] = scene.State { id = outs[j].id, state = u32 (st + 1), fields = wanted.fields, color = wanted.color, source = wanted.source }
        nstates = nstates + 1
      }
    }
    sent[id].styled = named
    if named then styled = true
  }
}

-- Whether a node had a look when restyle last went through them.
global styled bool = false

-- A node of this description, and whether it is one: none when it has
-- no id.
fn queue id u32, n scene.Node, off int, len int -> bool = {
  if id == 0 || nout == NODES then return false
  let entry = Out { id = id, n = n, off = off, len = len }
  if nout == outs.len then push outs entry else outs[nout] = entry
  nout = nout + 1
  true
}

-- The orders: each node's after the one before it under the same parent,
-- as the calls were, which is all the compositor needs to draw them in
-- that order. A node keeps the order it was sent with while that is
-- still after the one before it, so that a node that comes or goes
-- among them changes no other; else it is given one between the one
-- before and the next one that keeps its own, or STEP past the one
-- before. Orders only grow so; past 2^31 every node is given one anew,
-- once.
const STEP int = 65536

global lastorder arr 4097 int = arr 4097 int
global nextsame arr 4096 int = arr 4096 int

fn orders = {
  for p in 0..NODES + 1 { lastorder[p] = -1 }
  var j = nout - 1
  while j >= 0 {
    let p = int outs[j].n.parent
    nextsame[j] = lastorder[p]
    lastorder[p] = j
    j = j - 1
  }
  if !give false then assert give true
}

-- The orders given, kept where they may be unless fresh: false when one
-- passed 2^31.
fn give fresh bool -> bool = {
  for p in 0..NODES + 1 { lastorder[p] = 0 }
  for j in 0..nout {
    let p = int outs[j].n.parent
    let lo = lastorder[p]
    let was = kept j p
    var o = 0
    if !fresh && was > lo then o = was else {
      var hi = lo + 2 * STEP
      let nx = nextsame[j]
      if !fresh && nx >= 0 && kept nx p > lo + 1 then hi = kept nx p
      o = lo + (hi - lo) / 2
    }
    if o > 2147483647 then return false
    outs[j].n.order = u32 o
    lastorder[p] = o
  }
  true
}

-- The order node j of the list was last sent with under parent p, or 0.
fn kept j int, p int -> int = {
  let id = int outs[j].id
  if sent[id].shown && int sent[id].n.parent == p then int sent[id].n.order else 0
}

-- Element i's nodes: a menu's SURFACE, which the rest of it goes under,
-- itself under its anchor's group, or, when that scrolls, under the
-- group the anchor is in;
-- a box's shadow, a BOX with a blur behind its own; a box's BOX when it
-- has a colour or a border, is
-- pressable or names a look, and its GROUP when it clips or scrolls,
-- which its children go under; a text's GLYPH_RUN nodes, the first of a row saying the row;
-- a field's FIELD, whose text and caret the scene draws; an icon's BOX, which its image fills. Each under the nearest
-- group of an ancestor, placed
-- from that group's origin, in the order of the calls.
-- A node under d groups is d + 1 deep in the scene, which is at most
-- std.scene.DEPTH_MAX deep: the compositor refuses a deeper one.
-- A box that clips to nothing, or whose group has no id, shows nothing
-- of what is in it: its children are not let out under its parent.
fn emit i int = {
  let p = els[i].parent
  var parent = if p < 0 then u32 0 else els[p].node
  let gx = if p < 0 then 0 else els[p].gx
  let gy = if p < 0 then 0 else els[p].gy
  var x = i32 (els[i].x - gx)
  var y = i32 (els[i].y - gy)
  let me = els[i].key
  els[i].node = parent
  els[i].gx = gx
  els[i].gy = gy
  els[i].depth = if p < 0 then 0 else els[p].depth
  els[i].hidden = p >= 0 && els[p].hidden
  if els[i].hidden then {
    parkhidden i
    return
  }
  if els[i].depth >= scene.DEPTH_MAX then panic "ui: FAILED: clip, scroll and moving boxes and presses with looks nested 32 deep with something in them: the compositor's scene is at most 32 deep (cell/scene.h, SCENE_DEPTH_MAX)\n"
  let kind = els[i].kind
  if kind == TextElement then {
    latin.emit i parent x y
    return
  }
  if kind == OutlineElement then {
    let n = scene.Node { kind = scene.Outline, parent = parent, x = f32 x, y = f32 y, w = f32 els[i].w, h = f32 els[i].h, color = els[i].color, resource = els[i].resource }
    let _ = queue (claim (mix me 1) me) n 0 0
    return
  }
  if kind == IconElement then {
    let icon = int (u32 els[i].icon)
    var n = scene.Node { kind = scene.Box, paint = scene.ImagePaint, parent = parent, x = f32 x, y = f32 y, w = f32 icons.SIZE, h = f32 icons.SIZE, resource = iconname }
    n.source[0] = f32 (icons.srcx icon)
    n.source[1] = f32 (icons.srcy icon els[i].white)
    n.source[2] = f32 icons.PX
    n.source[3] = f32 icons.PX
    if queue (claim (mix me 1) me) n 0 0 then want i
    return
  }
  let ww = max 0 els[i].w
  let hh = max 0 els[i].h
  if els[i].floats then {
    if ww == 0 || hh == 0 || els[i].depth + 1 >= scene.DEPTH_MAX then {
      els[i].hidden = true
      return
    }
    let old = had (mix me 5)
    let stays = renaming && old != 0 && sent[int old].shown
    if !stays && nmenus == scene.SURFACES then {
      lostmenus = lostmenus + 1
      els[i].hidden = true
      return
    }
    if els[p].b.scroll && els[p].floats then {
      parent = find (mix els[p].key 5)
      x = i32 (els[i].x - els[p].x)
      y = i32 (els[i].y - els[p].y)
    } else if els[p].b.scroll then {
      let q = els[p].parent
      parent = if q < 0 then u32 0 else els[q].node
      x = i32 (els[i].x - (if q < 0 then 0 else els[q].gx))
      y = i32 (els[i].y - (if q < 0 then 0 else els[q].gy))
    }
    let s = claim (mix me 5) me
    if s == 0 then {
      els[i].hidden = true
      return
    }
    if !stays then nmenus = nmenus + 1
    if !sent[int s].shown then newmenus = newmenus + 1
    let _ = queue s scene.Node { kind = scene.Surface, parent = parent, x = f32 x, y = f32 y, w = f32 ww, h = f32 hh } 0 0
    els[i].depth = els[i].depth + 1
    els[i].node = s
    els[i].gx = els[i].x
    els[i].gy = els[i].y
    parent = s
    x = 0
    y = 0
  }
  var radii = scene.round (f32 els[i].b.radius)
  for c in 0..4 { if els[i].b.square & u32 1 << u32 c != 0 then radii[c] = 0 }
  let bordered = els[i].b.border > 0 && els[i].b.bordercolor != 0
  let grouped = els[i].b.clip || els[i].b.scroll
  let empty = grouped && (ww == 0 || hh == 0)
  let moves = !empty && els[i].b.curve != scene.NoCurve && els[i].b.duration > 0
  let own = moves || els[i].scoped && !empty
  let shadowed = els[i].b.shadow > 0 && els[i].b.shadowcolor != 0
  let apart = els[i].b.scroll || shadowed && grouped
  var under = parent
  var ox = f32 x
  var oy = f32 y
  if own then {
    if els[i].depth + 1 >= scene.DEPTH_MAX then panic "ui: FAILED: clip, scroll and moving boxes and presses with looks nested 32 deep with something in them: the compositor's scene is at most 32 deep (cell/scene.h, SCENE_DEPTH_MAX)\n"
    let g = if apart then shell i parent x y else group i parent x y ww hh true
    if g == 0 then {
      els[i].hidden = true
      return
    }
    under = g
    ox = 0
    oy = 0
  }
  if shadowed then {
    var n = scene.Node { kind = scene.Box, parent = under, x = ox, y = oy + f32 els[i].b.shadowy, w = f32 ww, h = f32 hh, radii = radii, color = els[i].b.shadowcolor, blur = f32 els[i].b.shadow }
    if moves then motion i (ref n)
    let _ = queue (claim (mix me 6) me) n 0 0
  }
  if els[i].b.color != 0 || bordered || els[i].press || els[i].b.hover != 0 || els[i].b.pressed != 0 || els[i].b.keyed != 0 then {
    let flags = if !els[i].press then 0 else if els[i].b.watch then scene.NODE_INPUT else scene.NODE_INPUT | scene.NODE_QUIET
    var n = scene.Node { kind = scene.Box, parent = under, x = ox, y = oy, w = f32 ww, h = f32 hh, radii = radii, color = els[i].b.color, flags = flags }
    if bordered then {
      n.border = f32 els[i].b.border
      n.bordercolor = els[i].b.bordercolor
    }
    if moves then motion i (ref n)
    if queue (claim (mix me 1) me) n 0 0 then want i
  }
  if els[i].shows then {
    let n = scene.Node { kind = scene.Cell, parent = under, x = ox, y = oy, w = f32 ww, h = f32 hh, radii = radii, cell = els[i].cell, flags = (if els[i].dim then scene.NODE_DIM else 0) }
    let _ = queue (claim (mix SHOWN (u64 els[i].cell)) me) n 0 0
  }
  if els[i].fieldid != 0 then {
    let t = fieldat els[i].fieldid
    let padx = padw i
    let pady = padh i
    var id = u32 0
    if t >= 0 && ww > 2 * padx && hh > 2 * pady && els[i].depth + 1 < scene.DEPTH_MAX then id = claim (mix FIELDKEY els[i].fieldid) me
    if !queue id scene.Node { kind = scene.Field, parent = under, x = ox, y = oy, w = f32 ww, h = f32 hh, color = els[i].color, bordercolor = SELECTED, em = latin.EM, weight = u32 (els[i].coord + std.text.variation.ONE), field = els[i].fieldflags, limit = (if t >= 0 then u32 fieldtab[t].limit else 0), line = f32 latin.LINE, padx = u16 padx, pady = u16 pady, resource = (if latin.emoji.cmap.len > 0 then std.text.noto.name () else arr 32 byte) } 0 0 then {
      els[i].hidden = true
      parkhidden i
      return
    }
    fieldtab[t].node = id
    els[i].node = id
    els[i].gx = els[i].x + padx
    els[i].gy = els[i].y + pady
    els[i].depth = els[i].depth + 1
    return
  }
  if !grouped || own && !apart then return
  if empty then {
    els[i].hidden = true
    return
  }
  let g = if own then group i under 0 0 ww hh false else group i parent x y ww hh false
  if g == 0 then els[i].hidden = true
}

-- Element i is not shown: a field it is keeps its node, parked, and
-- has the keys no more, as one that std.ui.park parks: what is typed
-- is not to go where nothing shows it.
fn parkhidden i int = {
  if els[i].fieldid == 0 then return
  let t = fieldat els[i].fieldid
  if t >= 0 then fieldtab[t].parked = describing
  if focus == els[i].fieldid then letgo ()
}

-- The group of a box that scrolls, or clips and has a shadow, and also
-- moves or shows states, under parent at x, y: the box's own, the one
-- that moves, with where the box comes in from and goes out to, and
-- whose states what is under it shows. The box's shadow, its own BOX
-- and its clip or scroll group go under it, so that what scrolls is the
-- content and not the box, and its clip does not cut its shadow. Its
-- id, or 0 when none was free.
fn shell i int, parent u32, x i32, y i32 -> u32 = {
  let g = claim (mix els[i].key 4) els[i].key
  if g == 0 then return 0
  var n = scene.Node { kind = scene.Group, parent = parent, x = f32 x, y = f32 y }
  if els[i].scoped then n.flags = scene.NODE_STATES
  let curved = els[i].b.curve != scene.NoCurve && els[i].b.duration > 0
  if curved then motion i (ref n)
  if queue g n 0 0 && curved then presence i
  els[i].depth = els[i].depth + 1
  els[i].node = g
  els[i].gx = els[i].x
  els[i].gy = els[i].y
  g
}

-- Where box i comes in from and goes out to, on its node queued last.
fn presence i int = {
  outs[nout - 1].inx = f32 els[i].b.enterx
  outs[nout - 1].iny = f32 els[i].b.entery
  outs[nout - 1].outx = f32 els[i].b.exitx
  outs[nout - 1].outy = f32 els[i].b.exity
}

-- Element i's curve, duration and bounce into its record n.
fn motion i int, n ref scene.Node = {
  n.curve = els[i].b.curve
  n.duration = u32 els[i].b.duration
  if n.curve == scene.Spring then n.bounce = els[i].b.bounce
}

-- Box i's GROUP under parent at x, y, which its children go under: its
-- clip, ww by hh, when the box clips or scrolls, with a scroll box's
-- content and offset; and for a box with a curve the node that moves,
-- which takes what is in the box with it, with where it comes in from
-- and goes out to, and the one whose states what is under it shows, when
-- moves says this group is the box's own. The group's id, or 0 when
-- none was free.
fn group i int, parent u32, x i32, y i32, ww int, hh int, moves bool -> u32 = {
  let g = claim (mix els[i].key 2) els[i].key
  if g == 0 then return 0
  let grouped = els[i].b.clip || els[i].b.scroll
  var n = scene.Node { kind = scene.Group, parent = parent, x = f32 x, y = f32 y }
  if grouped then {
    n.w = f32 ww
    n.h = f32 hh
  }
  if moves && els[i].scoped then n.flags = scene.NODE_STATES
  if els[i].b.scroll then {
    n.flags = n.flags | scene.NODE_SCROLL
    let content = extent i
    let was = sent[int g]
    if els[i].b.row then {
      n.contentw = f32 (max ww content)
      n.contenth = f32 hh
      let lo = f32 (min 0 (ww - content))
      let atend = !was.shown || was.n.scrollx <= was.n.w - was.n.contentw + ATEND
      n.scrollx = if els[i].b.tail && atend then lo else clampf was.n.scrollx lo 0
    } else {
      n.contentw = f32 ww
      n.contenth = f32 (max hh content)
      let lo = f32 (min 0 (hh - content))
      let atend = !was.shown || was.n.scrolly <= was.n.h - was.n.contenth + ATEND
      n.scrolly = if els[i].b.tail && atend then lo else clampf was.n.scrolly lo 0
    }
  }
  if els[i].b.scroll && revealing > i then bring i (ref n)
  let l = if els[i].b.scroll then listof i else -1
  if l >= 0 && lists[l].wish > 0 then n.scrolly = clampf (-f32 (toshow (lists[l].wish - 1) lists[l].rowh lists[l].pad (int (-n.scrolly)) hh)) (f32 (min 0 (hh - extent i))) 0
  let first = !sent[int g].shown
  let curved = moves && els[i].b.curve != scene.NoCurve && els[i].b.duration > 0
  if curved then motion i (ref n)
  if queue g n 0 0 && curved then presence i
  if l >= 0 then {
    sent[int g].rowh = lists[l].rowh
    sent[int g].rows = lists[l].rows
    sent[int g].rowfirst = lists[l].first
    sent[int g].rowlast = lists[l].last
    sent[int g].rowpad = lists[l].pad
    let lo, hi = rowsof (int (-n.scrolly)) hh lists[l].rowh lists[l].pad lists[l].rows
    if !inview (int g) n.scrolly n.h || first && (lo != lists[l].first || hi != lists[l].last) then {
      changed = true
      relist = true
    }
  }
  els[i].depth = els[i].depth + 1
  els[i].node = g
  els[i].gx = els[i].x
  els[i].gy = els[i].y
  g
}

-- Whether the rows list group g was described with are the ones in its
-- view, h tall and scrolled to scrolly. A list first laid out is held
-- to more (group): the rows its own height asks for, where it was
-- described for the window's.
fn inview g int, scrolly f32, h f32 -> bool = {
  let off = max 0 (int (-scrolly) - sent[g].rowpad)
  let top = min sent[g].rows (off / sent[g].rowh)
  let bottom = min sent[g].rows ((off + int h) / sent[g].rowh + 1)
  top >= sent[g].rowfirst && bottom <= sent[g].rowlast
}

-- What a CELL node's key is mixed from, with the cell's number.
const SHOWN u64 = 0x53484F574E

fn clamp v int, lo int, hi int -> int = if v < lo then lo else if v > hi then hi else v
fn clampf v f32, lo f32, hi f32 -> f32 = if v < lo then lo else if v > hi then hi else v

-- How near its end a scroll counts as at it, for a box that follows its
-- tail: an eighth of a unit, under a pixel at every scale. A wheel moves
-- by pixels, which are fractions of a unit at a scale that is not whole,
-- and a scroll that came back to its end by them is there only to a
-- binary32's rounding.
const ATEND f32 = 0.125

-- ---- Bringing into view ----

-- The element reveal named, by its key, which outlives a description
-- again, and its index in the description laid out, -1 for none.
global revealkey u64 = 0

global revealing int = -1

-- The box open now brought into view in every scroll box it is in, when
-- this description is sent: each scrolls as little as shows the box
-- whole along its axis, or its start where the box is longer than the
-- scroll box. Once: a description that does not call it leaves the
-- offsets where the wheel put them.
fn reveal = { if sunk == 0 then revealkey = els[current].key }

-- Scroll box i's offset in its group record n moved to show the element
-- revealed, when it is inside i. What i shows is the element with i's own
-- padding around it, so that its first child brings i to its start, or,
-- when a scroll box lies between them, that box whole: it brings the
-- element into view inside itself, and is what is seen of it in i. A
-- scroll box between them of the other axis is shown so only while it
-- fits in i: it moves nothing along i's axis, so of one longer than i
-- the element itself is what i shows.
fn bring i int, n ref scene.Node = {
  var r = revealing
  var target = revealing
  let view = if els[i].b.row then int n.w else int n.h
  while r > i {
    r = els[r].parent
    if r > i && els[r].b.scroll && (els[r].b.row == els[i].b.row || (if els[i].b.row then els[r].w else els[r].h) <= view) then target = r
  }
  if r != i then return
  let own = target == revealing
  if els[i].b.row then {
    let lo = if n.w < n.contentw then n.w - n.contentw else f32 0
    let pad = if own then padw i else 0
    n.scrollx = clampf (shown (f32 (els[target].x - els[i].x - pad)) (f32 (els[target].w + 2 * pad)) n.scrollx n.w) lo 0
  } else {
    let lo = if n.h < n.contenth then n.h - n.contenth else f32 0
    let pad = if own then padh i else 0
    n.scrolly = clampf (shown (f32 (els[target].y - els[i].y - pad)) (f32 (els[target].h + 2 * pad)) n.scrolly n.h) lo 0
  }
}

-- The offset nearest to off, a box's content moved by it, that shows
-- the span of size from pos whole in size view, or its start.
fn shown pos f32, size f32, off f32, view f32 -> f32 = {
  if pos + off < 0 || size > view then return -pos
  if pos + size + off > view then return view - pos - size
  off
}

-- The nodes no element named in this description go: a delete each,
-- but for those under a node that goes too, which go with it. A box's
-- own group that says where it goes out to (Box's exitx, exity) is put
-- there instead, to go when its motion rests with what is under it
-- (cell/scene.h, SCENE_NODE_EXIT): the scene moves it out while the
-- program sleeps. A cell's picture under it goes at once, and before
-- the box's put, which the scene may act on before it has the delete:
-- a cell has one picture, and the box may be shown again before it has
-- gone. So does a menu's surface under it: the scene counts a surface
-- until it is deleted, and the kit knows of none it has no node for
-- (heldmenus). What is under such a surface goes with it, a menu's menu
-- and a cell's picture in a menu too, and has no delete of its own,
-- which the scene would refuse. No node that stays is under one that
-- goes when a node goes here: the puts moved it, and a sweep that
-- comes before them (lifts) first puts each such node under the root,
-- as it was last sent but for that (lifted). What a pass writes for a
-- node is sweeps' to say, and what the nodes that went leave is
-- swept's: a function that is given a block is compiled where it is
-- called, the block in it, so what is written here is compiled twice
-- for each caller of changes, and those two once.
fn sweep lifts bool, send (fn bool, u32, scene.Node, str) = {
  for pass in (if lifts then -1 else 0)..2 {
    for id in 1..sent.len {
      let does = sweeps pass id
      if does != NoRecord then send (does == DeleteRecord) (u32 id) sent[id].n (if does == PutRecord then lasttext id else "")
    }
  }
  swept ()
}

-- What a pass of sweep writes for a node.
type Swept = enum#u32 NoRecord#0 | DeleteRecord#1 | PutRecord#2

-- What pass of a sweep writes for node id, whose record is made ready
-- for it here: pass -1 the put under the root of a node that stays
-- under one that goes (lifted); pass 0 the delete of a cell's picture
-- or a surface under a node that goes out by a motion; pass 1 the
-- delete of a node that goes, or its put where it goes out to.
fn sweeps pass int, id int -> Swept = {
  if pass < 0 then {
    if !lifted id then return NoRecord
    sent[id].n.parent = 0
    puts = puts + 1
    return PutRecord
  }
  if !sent[id].live || sent[id].stamp == stamp || !sent[id].shown then return NoRecord
  let top = topgone id
  let goes = deleting id
  let picture = goes && top != id
  if picture != (pass == 0) || top != id && !picture then return NoRecord
  if goes then {
    deletes = deletes + 1
    return DeleteRecord
  }
  sent[id].n.x = sent[id].n.x + sent[id].outx
  sent[id].n.y = sent[id].n.y + sent[id].outy
  sent[id].n.flags = sent[id].n.flags | scene.NODE_EXIT
  puts = puts + 1
  PutRecord
}

-- Node id's payload as it was last sent.
fn lasttext id int -> str = senttext[(id - 1) * 256..(id - 1) * 256 + int sent[id].n.textsize]

-- After a sweep's records: the id of every node that went is free
-- again, an exit's and those of what is under it marked (leaving), and
-- the table of keys is made anew from the nodes left.
fn swept = {
  for id in 1..sent.len {
    if sent[id].live && sent[id].stamp != stamp && sent[id].shown then {
      let top = topgone id
      if sent[top].outx != 0 || sent[top].outy != 0 then leaving[id] = true
    }
  }
  for id in 1..sent.len {
    if sent[id].live && sent[id].stamp != stamp then {
      sent[id] = Sent { n = scene.Node { kind = scene.Group } }
      for st in 0..3 { looks[3 * id + st] = Look { } }
      free[(freehead + freecount) % NODES] = u16 id
      freecount = freecount + 1
    }
  }
  for s in 0..SLOTS { slots[s] = 0 }
  for id in 1..sent.len { if sent[id].live then insert sent[id].key (u32 id) }
}

-- The highest node over id, or id itself, that goes in this sweep with
-- it: every node from id up to it is of no element of this description.
fn topgone id int -> int = {
  var top = id
  var a = int sent[id].n.parent
  var steps = 0
  while a != 0 && steps < 64 && sent[a].stamp != stamp {
    top = a
    a = int sent[a].n.parent
    steps = steps + 1
  }
  top
}

-- Whether a surface is over node id, under top.
fn insurface id int, top int -> bool = {
  var a = int sent[id].n.parent
  var steps = 0
  while a != 0 && a != top && steps < 64 {
    if sent[a].n.kind == scene.Surface then return true
    a = int sent[a].n.parent
    steps = steps + 1
  }
  false
}

-- Whether this sweep writes a delete for node id: it goes, and is the
-- highest of the nodes that go with it, unless that one goes out by a
-- motion; or it is a cell's picture or a surface under one that does.
fn deleting id int -> bool = {
  if !sent[id].live || sent[id].stamp == stamp || !sent[id].shown then return false
  let top = topgone id
  let exits = sent[top].outx != 0 || sent[top].outy != 0
  if top == id then return !exits
  exits && (sent[id].n.kind == scene.Cell || sent[id].n.kind == scene.Surface) && !insurface id top
}

-- Whether the scene has node id, which this description named, under
-- a node that goes: its parent there is of no element of this
-- description. A sweep that comes before the puts first puts such a
-- node under the root, as it was last sent but for that, with what is
-- under it: what goes then takes nothing that stays, by its delete, by
-- its motion's rest, or when its id, free from that sweep on, is put
-- as another node. The node's own put, with the rest, has it where
-- this description has it.
fn lifted id int -> bool = {
  let p = int sent[id].n.parent
  sent[id].live && sent[id].stamp == stamp && sent[id].shown && p != 0 && sent[p].live && sent[p].stamp != stamp
}

-- ---- A frame ----

global changed bool = true
global inflight bool = false
global redo bool = false

-- Whether the window wants describing: something changed since the last
-- description, and the compositor has shown the last one.
fn due -> bool = changed && !inflight

-- The window described again: in a description, once more before it is
-- sent, for a program whose state changed while it described, by a click
-- it read; outside one, at the next frame, for a program whose state
-- changed by something else, an answer that came.
fn again = {
  redo = true
  changed = true
}

-- A frame: body describes the window, from the root, a column the
-- window's size; again in it describes it once more, up to four times,
-- and an again in the fourth makes the next frame due, as presses or
-- keys that wait do.
-- The keys the description leaves go with it, and a field's text that
-- waits behind the one it read makes the next frame due.
-- The description laid out, its nodes compared with what the compositor
-- holds and what differs sent, what the program did to its fields after
-- them, then a present.
-- No id was free for a node while nodes of the last description that
-- are not in this one still held theirs, or its new menus and the
-- surfaces the scene still holds are more than the scene takes. Those
-- go first, and the
-- description's nodes are named once more, the ones named already by
-- their keys, and of its menus first the ones whose surfaces that left
-- in the scene, so that the puts make no surface more than the scene
-- takes: a new menu that had no id before may be the one not shown,
-- whichever comes first. A node that goes takes what the compositor holds under it,
-- and here it goes before this description's puts, which would have
-- moved out what stays: so what stays under a node that goes is moved
-- out from under it first (lifted), and nothing of it is made anew: a
-- box keeps where it was scrolled to and a node its looks. What is in a
-- box that had no id for a node of its own in the first naming is not
-- named there (emit): it goes with the rest and is made anew, which
-- leaves the box's node the ids what is in it held.
-- An element that went while the pointer was on it or held it is not
-- hovered or held when it comes back: no message says so of a node
-- that is gone. A press that went while the button held it ends there,
-- a release with no click put after the inputs that wait, so that its
-- button's up, which the compositor sends to the node it pressed, is no
-- click even when the same press is back under that node's id.
-- A flush reads what the scene says, and a part of a text read
-- there asks for the next: a change more, sent here too.
fn frame w ref Window, body (fn) = {
  describe { body () }
  if let r = w.remote then {
    changes { remove id n bytes =>
      loop {
        let went = if remove then scene.trydelete r.bytes id else scene.tryput r.bytes n bytes
        if went then break
        flush w
      }
    }
    for i in 0..nstates { while !scene.trystate r.bytes stateouts[i] { flush w } }
    var i = 0
    while i < nfieldouts {
      let d = fieldout i
      while d.id != 0 && !scene.tryfield r.bytes d fieldbytes[fieldoffs[i]..fieldoffs[i] + int d.size] {
        flush w
      }
      i = i + 1
    }
    fieldssent ()
    w.remote = Some r
  } else panic "ui: a remote frame needs a ring"
  present w
}

fn present w ref Window = {
  try send w.out (encode scene.Up { kind = scene.MsgPresent })
  inflight = true
}

fn describe body (fn) = {
  var t0 = cpuTicks ()
  for _ in 0..4 {
    begin ()
    t0 = cpuTicks ()
    body ()
    if current != 0 || sunk != 0 then panic "ui: FAILED: a box not left at the end of a description: a block of it returned from the function it is in\n"
    if !redo then break
  }
  changed = redo || inputn > 0 || ntexts > 0
  relist = false
  if lost > 0 && !saidlost then print "ui: more than 4096 elements in a description: the last " lost " are not shown\n"
  saidlost = lost > 0
  if latin.textcut && !saidcut then print "ui: more than 65536 bytes of text in a description: the rest is cut\n"
  saidcut = latin.textcut
  if cutrows > 0 && !saidlong then print "ui: a list of more than 16777216 units: its last " cutrows " rows are not shown\n"
  saidlong = cutrows > 0
  let t1 = cpuTicks ()
  layout ()
  keyn = 0
  buildticks = t1 - t0
  layoutticks = cpuTicks () - t1
}

-- Deliver changed nodes in order to a local tree or to the scene writer.
-- The records a node is sent as, in their order: one whose id an exit's
-- node had is first put and deleted as an empty group, which takes
-- whatever the scene still held under that id; one that comes in from
-- somewhere (Box's enterx, entery) is put there with no motion and then
-- at its place with its own, in one present (cell/scene.h, "Motion").
-- One write of the caller's block serves all four, since a block is
-- inlined where it is called. The nodes' looks in their states are not
-- written here, nor what the program did to its fields: the caller
-- writes stateouts and then fieldouts after the nodes, which their
-- records need there (frame).
fn changes write (fn bool, u32, scene.Node, str) = {
  let started = cpuTicks ()
  stamp = stamp + 1
  nout = 0
  nstates = 0
  puts = 0
  deletes = 0
  dropped = 0
  revealing = -1
  if revealkey != 0 then { for i in 0..count { if els[i].key == revealkey then revealing = i } }
  latin.placed = 0
  scopes ()
  nmenus = 0
  newmenus = 0
  lostmenus = 0
  for i in 0..count { emit i }
  parkfields ()
  if dropped > 0 || heldmenus + newmenus > scene.SURFACES then {
    sweep true { remove id n bytes => write remove id n bytes }
    stamp = stamp + 1
    nout = 0
    dropped = 0
    latin.placed = 0
    nmenus = nmenus - newmenus
    newmenus = 0
    lostmenus = 0
    renaming = true
    for i in 0..count { emit i }
    renaming = false
    parkfields ()
  }
  if dropped > 0 && dropped != saiddropped then print "ui: " dropped " nodes of the description are not shown: the compositor holds 4096 a client\n"
  saiddropped = dropped
  if lostmenus > 0 && lostmenus != saidmenus then print "ui: more than 4 menus in a description: the last " lostmenus " are not shown\n"
  saidmenus = lostmenus
  revealkey = 0
  revealing = -1
  rowkey = 0
  orders ()
  restyle ()
  for j in 0..nout {
    let o = ref outs[j]
    let bytes = payload o
    let id = int o.id
    let fresh = !sent[id].shown
    let was = leaving[id]
    let sends = update o.id o.n bytes
    let comes = sends && fresh && (o.inx != 0 || o.iny != 0)
    if was then {
      leaving[id] = false
      puts = puts + 1
      deletes = deletes + 1
    }
    if comes then puts = puts + 1
    sent[id].outx = o.outx
    sent[id].outy = o.outy
    if was || sends then {
      for k in 0..4 {
        if k < 2 && !was || k == 2 && !comes || k == 3 && !sends then continue
        var n = if k < 2 then scene.Node { id = o.id, kind = scene.Group } else sent[id].n
        if k == 2 then {
          n.x = n.x + o.inx
          n.y = n.y + o.iny
          n.curve = scene.NoCurve
          n.duration = 0
          n.bounce = 0
        }
        write (k == 1) o.id n (if k >= 2 then bytes else "")
      }
    }
  }
  sweep false { remove id n bytes => write remove id n bytes }
  freefields ()
  heldmenus = nmenus
  var later = 0
  for q in 0..inputn {
    if inputs[q].kind == EndedInput && find (mix inputs[q].owner 5) == 0 then continue
    inputs[later] = inputs[q]
    later = later + 1
  }
  inputn = later
  nended = 0
  if hover != 0 && find (mix hover 1) == 0 then hover = 0
  if held != 0 && find (mix held 1) == 0 then held = 0
  if down != 0 && find (mix down 1) == 0 then {
    down = 0
    enqueue Input { kind = ReleaseInput } 1
  }
  records = puts + deletes
  reconcileticks = cpuTicks () - started
}

fn payload o ref Out -> str = latin.placements[o.off..o.off + o.len]

-- A new description: the root, the window's size, open; what it reads
-- of the inputs that wait (readinputs).
fn begin = {
  latin.begin ()
  describing = describing + 1
  nlists = 0
  wantrow = -1
  cutrows = 0
  kepttop = 0
  keptliststop = 0
  nlookers = 0
  said = -1
  memoat = -1
  redo = false
  if ntexts > 0 then {
    headage = headage + 1
    if headage > 4 then droptext ()
  }
  count = 1
  sunk = 0
  lost = 0
  current = 0
  haskey = false
  els[0] = El { kind = BoxElement, parent = -1, key = 1, press = true, b = Box { w = max 1 winw, h = max 1 winh } }
  click = 0
  readinputs ()
}

-- What a description reads of the inputs that wait, in the order they
-- came: when no keys are left and the oldest is the button's, a press
-- (held) and its release, the click when it is one; when it is a menu's
-- end, that and the ends next to it (endedkeys); else the keys up to
-- the button's next, at most KEYS, the rest waiting. A description reads
-- a press or keys, not both: the keys after a press are read once its
-- description has read the press, so that keys go where the presses
-- before them gave them. And one that read an end
-- reads nothing after it: what a click after the end opens is a menu
-- anew, of the description after the one that let the ended one go.
fn readinputs = {
  if nended > 0 then return
  var take = 0
  if keyn == 0 && inputn > 0 && inputs[0].kind == EndedInput then {
    while take < inputn && inputs[take].kind == EndedInput && nended < endedkeys.len {
      endedkeys[nended] = inputs[take].owner
      nended = nended + 1
      take = take + 1
    }
  } else if keyn == 0 && inputn > 0 && inputs[0].kind != KeyInput then {
    var reading = true
    while reading && take < inputn && (inputs[take].kind == PressInput || inputs[take].kind == ReleaseInput) {
      let i = inputs[take]
      take = take + 1
      if i.kind == PressInput then held = i.owner else {
        held = 0
        click = i.owner
        reading = false
      }
    }
  } else {
    while take < inputn && inputs[take].kind == KeyInput && keyn < KEYS {
      keycodes[keyn] = inputs[take].code
      keymods[keyn] = inputs[take].mods
      keygestures[keyn] = inputs[take].gesture
      keyn = keyn + 1
      take = take + 1
    }
  }
  for q in take..inputn { inputs[q - take] = inputs[q] }
  inputn = inputn - take
  if inputn == 0 then saidinputs = false
}

-- The window on the compositor channel, direct or inside init's service grants.
fn window -> Window = {
  std.start.read ()
  let grants = ref std.start.grants
  if let tx = grants.sceneout then if let rx = grants.scenein then return windowon tx rx
  let out, inbox = endpoint scene.Msg
  windowon out inbox
}

-- The window on a Channel to the compositor that the program was handed,
-- out and inbox its two ends: the ring made and sent, the tile's size
-- asked, the icons sent. Ends the cell when there is no
-- compositor at the other end.
fn windowon out wchan scene.Msg, inbox rchan scene.Msg -> Window = {
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some (clone ring))
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgInfo then panic "ui: FAILED: opening the scene: run beside the compositor, as its client\n"
  start info (icons.send (clone out))
  Window { out = out, inbox = inbox, remote = Some Ring { ring, bytes } }
}

fn start info scene.Info, icons arr 32 byte = {
  winw = int info.w
  winh = int info.h
  mycell = int info.cell
  iconname = icons
  if sent.len == 0 then push sent Sent { n = scene.Node { kind = scene.Group } }
  freehead = 0
  freecount = NODES
  for id in 1..NODES + 1 { free[id - 1] = u16 id }
}

-- A present, and the messages that come until its frame, each handled:
-- what the kit does when the ring has no room for a record.
fn flush w ref Window = {
  try send w.out (encode scene.Up { kind = scene.MsgPresent })
  inflight = true
  while inflight { handle (try recv w.inbox) }
}

-- ---- Input ----

global hover u64 = 0
global held u64 = 0
global click u64 = 0
global focus u64 = 0
global grabbing bool = false

-- The press the left button holds now, as the compositor said: its
-- release on it is a click, unless the press's node went before it
-- (changes ends the press then). held is what descriptions see, read in
-- order from the inputs (readinputs).
global down u64 = 0

type InputKind = enum#u32 KeyInput#0 | PressInput#1 | ReleaseInput#2 | EndedInput#3

-- What no description has read yet: a key; the left button down on a
-- press, owner its key; the button up, owner the press's key when it
-- is a click, else 0; or a menu the compositor ended, owner its key.
type Input = rec
  kind InputKind,
  owner u64,
  code u32,
  mods u32,
  gesture u32

-- The inputs that wait for descriptions, in the order they came
-- (readinputs). 128 of the buttons and the keys: two input writes of
-- SYS_INPUT_WRITE_MAX records, a button down, a button up or a key
-- each; what comes past them is lost, and the log says so once until
-- none wait. A down is kept only with room for its up after it, which
-- the queue holds for it (enqueue), so that a down read always has its
-- up and held ends. And past those, room that only a menu's end takes,
-- one for each surface a program has: an end is told once, and one lost
-- would leave its menu open in the program and gone from the display.
const INPUTS int = 132

global inputs arr INPUTS Input = arr INPUTS Input
global inputn int = 0
global saidinputs bool = false

-- An input that came, put after those that wait when there are n free
-- slots for it, and the window due; else lost, and the log says so. The
-- buttons and the keys have their 128 slots, less the one a kept down
-- holds for its up, and the ends theirs: neither takes the other's.
fn enqueue i Input, n int = {
  var ends = 0
  for q in 0..inputn { if inputs[q].kind == EndedInput then ends = ends + 1 }
  let room = if i.kind == EndedInput then scene.SURFACES - ends else INPUTS - scene.SURFACES - (inputn - ends) - (if down != 0 then 1 else 0)
  if room >= n then {
    inputs[inputn] = i
    inputn = inputn + 1
    changed = true
  } else if !saidinputs then {
    print "ui: more than 128 button presses, releases and keys wait for a description: the rest are lost\n"
    saidinputs = true
  }
}

-- The next field described takes the keys.
fn grab = { grabbing = true }

-- A message from the compositor: a frame shown, the tile's new size, the
-- pointer, a key, a scroll group moved, a menu ended, what a field
-- says, a part of a field's text, or a refusal, which ends the cell: a
-- bug of the kit's, or a description that had the scene work over more
-- field text than it takes of one present (std.scene.FIELD_WORK), which
-- eight edits or puts of a line of 64 KiB of words do not come to and
-- ten do.
fn handle m scene.Msg = {
  if let kind = scene.kind m then {
    if kind == scene.MsgFrame then {
      scene.tail = int (try decode scene.Frame m).tail
      inflight = false
    } else if kind == scene.MsgInfo then {
      let info = try decode scene.Info m
      if int info.w != winw || int info.h != winh then {
        winw = int info.w
        winh = int info.h
        changed = true
      }
    } else if kind == scene.MsgPointer then pointer (try decode scene.Pointer m) else if kind == scene.MsgKey then {
      let k = try decode scene.Key m
      if k.value != scene.KeyUp then enqueue Input { code = k.code, mods = k.modifiers, gesture = k.gesture } 1
    } else if kind == scene.MsgScrolled then {
      let s = try decode scene.Scrolled m
      if s.node >= 1 && int s.node < sent.len && sent[int s.node].live then {
        sent[int s.node].n.scrollx = s.scrollx
        sent[int s.node].n.scrolly = s.scrolly
        if sent[int s.node].rowh > 0 && !inview (int s.node) s.scrolly sent[int s.node].n.h then {
          changed = true
          relist = true
        }
      }
    } else if kind == scene.MsgEnded then {
      let id = int (try decode scene.Ended m).node
      if id >= 1 && id < sent.len && sent[id].live && sent[id].n.kind == scene.Surface then enqueue Input { kind = EndedInput, owner = sent[id].owner } 1
    } else if kind == scene.MsgField then fieldsaid (try decode scene.FieldSaid m) else if kind == scene.MsgText then textsaid m else if kind == scene.MsgRefused then {
      let r = try decode scene.Refused m
      print "ui: FAILED: the compositor refused " (u32 r.what) " seq " r.seq " for reason " (u32 r.reason) "\n"
      panic "ui: FAILED: a refusal\n"
    }
  }
}

-- A pointer message, on the BOX of a pressable: which one it is over,
-- and the button down and up on it, in order with the keys (Input), a
-- click being a press and a release on it.
-- Of a node that went since: the button is up all the same.
fn pointer p scene.Pointer = {
  let id = int p.node
  let left = p.button == scene.BUTTON_LEFT
  if id < 1 || id >= sent.len || !sent[id].live then {
    if p.what == scene.PointerUp && left && down != 0 then {
      down = 0
      enqueue Input { kind = ReleaseInput } 1
    }
    return
  }
  let owner = sent[id].owner
  if p.what == scene.PointerEnter then {
    hover = owner
    changed = true
  } else if p.what == scene.PointerLeave then {
    if hover == owner then hover = 0
    changed = true
  } else if p.what == scene.PointerDown && left then {
    let before = inputn
    enqueue Input { kind = PressInput, owner = owner } 2
    if inputn > before then down = owner
  } else if p.what == scene.PointerUp && left && down != 0 then {
    let inside = p.x >= 0 && p.y >= 0 && p.x < sent[id].n.w && p.y < sent[id].n.h
    let clicked = down == owner && inside
    down = 0
    enqueue Input { kind = ReleaseInput, owner = (if clicked then owner else 0) } 1
  }
}

type Asset = rec desc scene.Resource, object cap Memory

fn sendasset ch wchan scene.Msg, a Asset -> arr 32 byte = {
  let r = a.desc
  try sendraw ch (encode scene.Up { kind = scene.MsgResource, resource = r, tag = 1 }) (Some (clone a.object))
  r.hash
}

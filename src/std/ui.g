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
--     std.ui.window (ref grants) -> std.ui.Window      once: the ring, the tile's size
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
--     std.ui.canvas k int, w int, h int, version u64 { ... }
--                                    a rectangle the block draws in freely
--                                    (std.ui.draw): run when version is not what
--                                    the canvas was last drawn with
--     std.ui.image.show s std.wgpu.shared.Shared, w int, h int
--                                    a rectangle that shows a texture the program
--                                    draws with a GPU device of its own, as it
--                                    last presented it
--     std.ui.shimmer { ... }             what the block describes waits: its text and
--                                    its boxes' fills shimmer, drawn by the scene
--                                    while the program sleeps
--     std.ui.memo k int, version u64, b std.ui.Box { ... }
--                                    a box whose children are kept: the block is not
--                                    run again while version is what it was at the
--                                    description before, and what it described then
--                                    stands, its nodes untouched, with the colour a
--                                    std.ui.paint in it gave its box; it is run all the
--                                    same while a press holds something in it, or the
--                                    pointer is on a press in it that watches it, or a
--                                    field in it has the keys or is to
--                                    take them (std.ui.grab), when keys wait, when a
--                                    list asked for rows or a scrolled list in it has
--                                    lost its node
--     std.ui.rule color u64              a line one unit thick across the box it is in
--     std.ui.text s str, color u64       a line of text, as wide as it is long
--     std.ui.title s str, color u64      the same in the weight of a title
--     std.ui.para s str, color u64       text wrapped to the width it is given (FILL)
--     std.ui.label s str, color u64, size int, bold bool   a single line at a whole-unit size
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
--     std.ui.field k int, f ref std.ui.Field, b std.ui.Box, color u64 -> bool   true at an Enter;
--                                    the keys after it wait for the next description
--     std.ui.hinted k, f, b, color, hint str, hintcolor u64 -> bool
--                                    a field that shows hint while it is empty
--     std.ui.grab ()                     the next field described takes the keys
--     std.ui.letgo ()                    no field has the keys: they are the program's
--     std.ui.keys () -> int              how many keys came since the last description,
--                                    or waited after a field's Enter or behind a
--                                    press, at most KEYS (64) a description, the
--                                    rest waiting for the next, that are the
--                                    program's: std.ui.keyevents[i] holds the physical code,
--                                    logical key, modifiers and UTF-8 text
--     std.ui.used n int                  the first n of them read: taken out, so that a
--                                    field that takes the keys now (std.ui.grab) edits
--                                    those after them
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
-- description gives it (docs/scene.md 3.4), taking what is in it
-- along: such a box is a group of its own in the scene, and its
-- children are placed in it at once unless they have curves of theirs;
-- enterx, entery and exitx, exity, for a box with a curve, where it
-- comes in from when a description first has it and where it goes out
-- to when one no longer does, in units from its place: it goes out by
-- itself, the scene taking it when it is there, and its key is free at
-- once, so a box shown again while it goes comes in anew; clip, to the
-- box's edge and its round corners, which cut everything in it but an
-- emoji, cut at the edge alone; scroll, along the box's axis by
-- the wheel, which the compositor does and the kit keeps, clipped so
-- too. scrollto sets the distance from the start on that axis for this
-- description, clamped to the content. Leave it out to keep the offset.
-- fade, how much of the box and of what is in it is taken away,
-- 0 to 1, as of one thing (docs/scene.md 3.5), by the box's curve
-- where it has one: such a box is a group of its own too, and a menu
-- described in it, which the scene shows above every group, is not
-- faded; tail,
-- for a scroll box, that it starts at its end and stays there while the
-- content grows, unless the wheel moved it away: a conversation; hover
-- and pressed, for a press and for a box in one, the colour it has
-- while the pointer is on the press, or on anything in it, and while a
-- button holds it or something in it, 0 for its own; named in no
-- press they are nothing. The scene shows these states (docs/scene.md 3.9)
-- and goes from one look to the other by the box's curve: a
-- press that names one, or has a box, a text or an icon in it that
-- does (std.ui.states), is a group of its own in the scene. A press hears
-- of the buttons only: the pointer's coming, going and moving on it
-- costs the program no turn. watch, for a press, has it told when the
-- pointer comes and goes, so that its Press says hovered: for a
-- program that does something of its own then; shadow, the box's shape
-- in shadowcolor behind it, blurred by a Gaussian of that standard
-- deviation in units. spread grows the shadow on each edge before
-- blurring. shadowx and shadowy move it right and down. With shadowpixels,
-- spread and both offsets are whole device pixels. The box's
-- own clip does not cut it; backdrop, glass: the box is filled with what the
-- display shows under it, blurred by a Gaussian of that standard
-- deviation in units, with the box's color over it.
-- std.ui.Press says hovered, for a press that watches, held and clicked; std.ui.Field is the program's
-- line of text, its bytes in text[0..len], its caret and where its selection
-- starts. An element is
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
-- entered, or the shimmer's block, and ends the program.
-- The field last pressed has the keys,
-- or the one std.ui.grab gave them; a press on anything else leaves them
-- where they are. std.ui.letgo takes them from the field, and so does Escape
-- typed in it; while no field has them, the keys are the program's to
-- read in its description, by std.ui.keys, and to take out by std.ui.used as it
-- reads them, so that a description again does not read them twice;
-- what it leaves goes with the description. A scroll box keeps the
-- offset the wheel gave it; std.ui.reveal moves it, in each scroll box
-- around the box it is called in, as little as shows that box whole,
-- or its start when it is longer than the scroll box; a scroll box
-- between them is what the outer one shows whole, unless it scrolls the
-- other way and is longer than the outer one. The window's own
-- background asks for input, under everything in it: the compositor
-- sends a window its keys once a button was pressed on a node of its
-- that asks, so a field types after the first press anywhere in
-- the window, not before. A field is one line: text longer than it is
-- wide moves left to keep the caret in view. An Enter ends the line: the
-- field edits up to it and is true, and the keys after it wait for the
-- field's next description, run again or at the next frame, so that a
-- program sees every Enter however fast the keys come.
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
-- scroll, moving or fading boxes and presses with looks, one in the
-- other, a box that moves, fades or has looks and also clips or
-- scrolls counting twice, which the compositor's scene is not deep
-- enough for,
-- and more than 64 lists, either of which ends the program; 128 button
-- downs, ups and keys waiting for descriptions, past which what comes
-- is lost, a down kept only with room for its up. Nothing says when
-- the kept blocks pass 64, or the 4,096 elements they hold between
-- them: a block past them is described at each description. A clip or scroll box laid out with no width or no
-- height shows nothing of what is in it, and does not move.
--
--     fn main startup std.start.Grants = {
--       var grants = startup
--       var w = std.ui.window (ref grants)
--       loop { if std.ui.due () then std.ui.frame (ref w) { screen () } else std.ui.handle (try recv w.inbox) }
--     }
--
--     fn screen = {
--       use std.ui
--       ui.box { row = true, w = ui.FILL, h = ui.FILL } {
--         ui.list 1 { w = 240, h = ui.FILL, color = GREY, pad = 8 } names.len 24 { i =>
--           ui.press i { row = true, padx = 8, gap = 8, across = ui.Center } { p =>
--             if p.clicked && selected != i then {
--               selected = i
--               ui.again ()
--             }
--             if selected == i then ui.paint BLACK
--             ui.icon ui.icons.File (selected == i)
--             ui.text names[i] (if selected == i then WHITE else BLACK)
--           }
--         }
--         ui.box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12, scroll = true } {
--           ui.para about INK
--           if ui.field 1 (ref query) { w = ui.FILL, h = 24, padx = 6, pady = 4, color = WHITE } INK then search ()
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
-- scroll box scrolls along its axis by the wheel, and which clips to
-- the box's round corners, an emoji to its edge alone (docs/scene.md 3.5).
-- fade takes that much of the box and of what
-- is in it away, 0 for nothing to 1 for all of it, as of one thing:
-- what overlaps in it does not show through itself (docs/scene.md 3.5).
-- blend combines the whole box and its contents with what
-- was drawn behind it, once, after the fade. A box that has a curve fades by it. What is faded takes
-- the pointer as it did. keyed is the colour of a field's box while
-- the field has the keys, in place of color, as hover and pressed are
-- a pressable's looks; on a box that is no field's it is nothing.
-- backdrop makes the box glass: it is filled with what the display
-- shows under it, another program's picture too, blurred by a
-- Gaussian of that standard deviation in units, 64 at most, with color
-- over it, which is the glass's tint and may be none, and the border
-- over that (std.scene.BackdropPaint). The compositor makes
-- the picture, anew in every frame it draws, and the program sees
-- none of it. A box that fades with such a box in it puts its fade on
-- each thing in it: what overlaps there shows through while it fades.
-- Layout measures whole units. offsetx/y translate the box and its
-- descendants after layout. keepgroup retains the translation group
-- through zero so a drag can cross its origin without reparenting
-- the children. trimw/h take the unused fraction off the
-- right and bottom of its paint, hit box, shadow and clip.
-- On a press, touch requests scene.MsgTouches in the window inbox.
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
  border f32,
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
  touch bool,
  clip bool,
  scroll bool,
  scrollto opt f32,
  tail bool,
  overlay bool,
  shadow f32,
  shadowx f32,
  shadowy f32,
  spread f32,
  shadowpixels bool,
  shadowcolor u64,
  square u32,
  fade f32,
  blend scene.Blend,
  backdrop int,
  keepgroup bool,
  offsetx f32,
  offsety f32,
  trimw f32,
  trimh f32

-- What happened to a pressable since the last description: whether the
-- pointer is on it, which only one whose box says watch is told;
-- whether a press holds it, from the description that
-- reads the button's down to the one that reads its up, through those
-- between that read the keys typed meanwhile; and whether the click this
-- description reads is on it, the clicks after that one waiting. written
-- says that a program made some of that click, as an agent does, for a
-- press that only a person may give.
type Press = rec
  hovered bool,
  held bool,
  clicked bool,
  written bool

-- What a program keeps of a field beside its text, which is bytes in an
-- array of the program's own that it hands the field with this record
-- at each description (field). The program's to write: flags, what the
-- field is (FIELD_MULTI, FIELD_ENTER, FIELD_SECRET), and len, how many
-- of the array's bytes are its text, with the text, and version, which
-- says that it did: the kit reads no text to see whether it changed,
-- so a program that writes the text or len gives version another
-- value, as memo's is, and set does all three. What the kit kept of
-- the text as it was, its rows and the steps that undo, is then no
-- more. The selection is
-- the kit's and the program's both: caret, where the caret is, and
-- anchor, where the selection starts, the caret's own place when
-- nothing is selected; a program that writes them names graphemes'
-- edges, and the kit moves a place that is not one to the next. The
-- rest is the kit's: upstream, whether a caret where a row was wrapped
-- inside a word is at that row's end; goal, the x the moves up and
-- down began at; scrollx, how far a single line is scrolled; and id,
-- which field this is, 0 until it is first described. A record made
-- anew is a new field.
type Field = rec
  flags u32,
  len int,
  version u64,
  caret int,
  anchor int,
  upstream bool,
  goal int,
  scrollx int,
  id u64

-- A field of many lines, wrapped at its width, where a field has one;
-- of those, one whose Enter submits and whose Shift-Enter breaks the
-- line, where Enter breaks it and Cmd-Enter submits; and a secret,
-- drawn as dots, of which nothing is shaped or said to the scene and
-- no undo step kept. A secret is one line.
const FIELD_MULTI u32 = 1

const FIELD_ENTER u32 = 2
const FIELD_SECRET u32 = 4

-- The window's handles: the two ends of its Channel to the compositor and
-- the ring of node records, mapped.
type Window = rec out wchan scene.Msg, inbox rchan scene.Msg, remote opt Ring

type Ring = rec ring cap Memory, bytes view byte in ring

const ELEMENTS int = 4096

type ElementKind = enum#u32 EmptyElement#0 | BoxElement#1 | TextElement#2 | IconElement#3 | OutlineElement#4 | CanvasElement#5 | ImageElement#6 | TextureElement#7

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
  em64 int,
  cut bool,
  markx int,
  markw int,
  selectable bool,
  indexed bool,
  ending u32,
  caretx int,
  caretcolor u64,
  selx int,
  selw int,
  shift int,
  dots int,
  drags bool,
  lit bool,
  color u64,
  flipy int,
  resource arr 32 byte,
  srcx int,
  srcy int,
  srcw int,
  srch int,
  texture u32,
  texturegen u32,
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
  floats bool,
  version u64

global els arr 4096 El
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

-- Assets acquired during description go to the scene before its nodes.
-- Hold the Memory until the frame is acknowledged, the name for the window.
global assets buffer 1 Asset

global iconimage image.Image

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
-- description is full, or inside a box that was not added. The block
-- of a canvas describes none: it is not run at every description, so
-- an element of it would come and go with the canvas's version.
fn add kind ElementKind -> int = {
  if drawat >= 0 then panic "ui: FAILED: an element in the block of a canvas\n"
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
  els[count] = El { kind = kind, parent = p, key = k, lineheight = latin.LINE, lit = shimmering }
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

-- Whether what is described now shimmers (shimmer).
global shimmering bool = false

-- The kit's shimmer (std.scene.EFFECT_SHIMMER): a wave of
-- SHIMMER_WAVE units of which a length passes in SHIMMER_PERIOD
-- seconds, a color at SHIMMER_LOW of its alpha between bands and at
-- all of it at a band's middle. A band is half the wave, 240 units,
-- and goes 320 units a second: about a line of text wide, a second and
-- a half from one to the next.
const SHIMMER_PERIOD f32 = 1.5

const SHIMMER_WAVE f32 = 480
const SHIMMER_LOW f32 = 0.4

-- What the block describes, shimmering: each text's glyphs of the
-- bundled face and each box's fill in it is the scene's shimmer of its
-- color, for what waits. The scene keeps the time and draws the frames:
-- the program describes the block once and sleeps, and the display
-- ticks while any of it shows. Every shimmer of a window is one wave,
-- so the rows of a paragraph and boxes side by side show its bands
-- where they are. A shadow, a border, an icon, an outline, an emoji
-- and a canvas are as they are outside the block. A kept block (memo)
-- is described again when it comes into a shimmer's block or out of
-- one.
fn shimmer body (fn) = {
  let was = shimmering
  shimmering = true
  body ()
  shimmering = was
}

-- Node n with the kit's shimmer for its paint.
fn shimmered n scene.Node -> scene.Node = {
  var s = n
  s.paint = scene.EffectPaint
  s.effect = scene.EFFECT_SHIMMER
  s.source[0] = SHIMMER_PERIOD
  s.source[1] = SHIMMER_WAVE
  s.source[2] = SHIMMER_LOW
  s.source[3] = 1
  s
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
  if b.hover != 0 || b.pressed != 0 then looker i
}

-- The elements of this description that name a look for a state, a
-- box its hover or pressed fill, a text or an icon by std.ui.states:
-- what scopes goes through, so that a description that names none
-- pays nothing for them. Each once: an element is named by the call
-- that made it or by std.ui.states calls right after it.
global lookers arr 4096 int

global nlookers int = 0

fn looker i int = {
  if nlookers == ELEMENTS || nlookers > 0 && lookers[nlookers - 1] == i then return
  lookers[nlookers] = i
  nlookers = nlookers + 1
}

-- Each element that names a look has the press it is, or is in, show
-- states (scoped): the scene's group for them is that press's (emit).
-- One in no press names a look nothing would show, and has none. Once
-- a description, before its nodes are made, so that it is the same
-- for what a block described and what a kept block put back.
fn scopes = {
  for q in 0..nlookers {
    let i = lookers[q]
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
-- white for black. The scene shows it (docs/scene.md 3.9), and the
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
fn rule color u64 = if els[current].b.row then rect { w = 1, h = FILL, color = color } else rect { w = FILL, h = 1, color = color }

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
  shift int,
  el int,
  rowh int,
  rows int,
  first int,
  last int,
  wish int,
  pad int

-- The longest a list is, in units: what a scene's numbers go to
-- (std.scene.UNIT_MAX). Whether the log said a list passed it.
const LONGEST int = 16777216

global saidlong bool = false

-- The rows this description's lists did not show for their length.
global cutrows int = 0

const LISTS int = 64

global lists arr 64 Rows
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

-- Offset adjustment for the next list when rows above its view change height.
global rowshift int = 0

-- A field knows its list's inner height before its first scene node exists.
global rowview int = -1

-- The next list described is scrolled, as little as shows it, to have
-- row i in view: a row picked by a key or from elsewhere, which may be
-- far from the rows the list last described.
fn rowto i int = { wantrow = i }

-- A list's box entered and the room of the rows before the first one
-- described: which rows to describe, from where the scene has the list
-- scrolled to and how tall it last was, the window's height before it
-- was ever laid out.
-- Cap that estimate at the current box limit after a resize. Roots,
-- overlays and boxes used directly as list rows get their height from
-- the window or the outer row, which overrides the box's own limit.
fn rows k int, b Box, asked int, rowh int -> int, int = {
  let shift = rowshift
  let height = rowview
  rowview = -1
  rowshift = 0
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
  var view = if height >= 0 then height else winh
  let g = int (find (mix els[current].key 2))
  if g != 0 && sent[g].shown then {
    off = int (-sent[g].n.scrolly)
    if height < 0 then view = int sent[g].n.h
  }
  if height < 0 && bb.maxh > 0 && !bb.overlay then {
    let parent = els[current].parent
    if parent >= 0 && listof parent < 0 then view = bound view bb.minh bb.maxh
  }
  off = max 0 (off + shift)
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
  lists[nlists] = Rows { shift = shift, el = current, rowh = rowh, rows = n, first = first, last = last, wish = wish, pad = pad }
  nlists = nlists + 1
  if first > 0 then rect { w = FILL, h = first * rowh }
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
  if l >= 0 && last < lists[l].rows then rect { w = FILL, h = (lists[l].rows - last) * rowh }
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
  paint u64,
  lit bool

global memos arr 64 Memo
global keptels arr 8192 El
global kepttop int = 0

-- The lists in kept blocks, in two halves as keptels: each as the
-- description had it (lists), its element as how far after the block's
-- first child it is. A block put back is so the lists it was described
-- with, whether or not the scene has a group for each: a list that had
-- no node, for want of a free one or of any height, asks for its rows
-- when it gets one (group). One that was scrolled when its node went is
-- described anew (recall): a new node starts at its top, where the
-- rows kept are not.
global keptlists arr 128 Rows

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

-- ---- A canvas ----

-- How many canvases a description draws anew at most, and the bytes
-- of their lists together: four of the longest list.
const DRAWS int = 64

const DRAWBYTES int = 1048576

-- A list this description drew: its canvas's key, the node it is for,
-- once the canvas has one, where the list is in drawbytes, and the
-- version it was drawn with. A description that is run again (again)
-- keeps what the runs before drew, so that a canvas is drawn once for
-- a version, and one in a block the later run kept has the list the
-- earlier drew. A list of a version its canvas no longer has, the
-- program having another by the later run, is sent only when none of
-- the version it has was drawn and its node has none of it (listfor).
-- After changes, drawns[0..ndrawn] are the lists to send, each after
-- its node's put (frame).
type Drawn = rec
  key u64,
  id u32,
  off int,
  len int,
  version u64

global drawns arr 64 Drawn
global ndrawn int = 0
global drawbytes arr 1048576 byte
global drawend int = 0

-- The list being drawn, or -1; whether a draw of this description was
-- past its list's end, and whether the log said so of the last.
global drawat int = -1

global drawlost bool = false
global saiddrawlost bool = false

-- A canvas has a node and no list of its version to give it, its
-- block not run for want of room or because it is in a block that was
-- kept: the next description is due and keeps no block (unkept), so
-- that the canvas's is run and draws it.
global redraw bool = false

-- While canvases wait, each with a node and no list of its version
-- (listfor), a description draws from a place in its own order on:
-- canvases before element drawfrom are not drawn. The last changes set
-- it to the first canvas after the place it had that waited and that
-- its description had not drawn (drawnext, -1 for none), and to the
-- start when there was none further on. So the canvas there is the
-- first that may be drawn and has room, whatever has a new version by
-- then or draws for no node before it, and the place moves on at every
-- description that is due, through the description and round again: a
-- canvas that waits, and whose version and place are the same in each
-- run of a description, is drawn before the place has been round once.
-- One that is at the place and waits undrawn all the same had, in the
-- run that could have drawn it, a version its node has a list of and
-- another by a later run (again), or was not described there, or was at
-- a later place there: the place does not stay for it. The place is an
-- element's number and no canvas's name: see canvas for what that
-- costs.
global drawfrom int = 0

global drawnext int = -1
global unkept bool = false

-- The numbers of the last list records sent (std.scene.seq), by which
-- a refusal is known to be of a list's, and whether the log said that
-- the scene had no room for one.
global listseqs arr 128 u64

global nlistseqs int = 0
global saidfull bool = false

-- A canvas: a rectangle of w by h that shows what body draws in it
-- (std.ui.draw), cut to the rectangle. The draws are no elements, and
-- the scene keeps them as one display list of the canvas's node
-- (std.scene.Canvas). version is the program's word for
-- everything body reads, as std.ui.memo's is: body is run when the
-- canvas is new or version is not what it was last drawn with, and
-- the list sent whole; else the scene keeps the list it has, whatever
-- moved the canvas. A canvas's key is its own in its box: the list
-- goes by it, and the kit ends a program whose canvas has the key of
-- an element before it.
--
-- A list is std.scene.LIST_MAX bytes: a draw past that is not drawn,
-- and the log says so. A description draws DRAWS canvases anew, with
-- room for the longest list each in DRAWBYTES together: one past either
-- keeps the list it had and is drawn at the next description, which is
-- then due, keeps no block and draws from that canvas on, in the
-- description's order (drawfrom); the one after from where its room
-- ended, and from the start again when none waits further on. So where
-- a description's elements keep their places, however many canvases
-- have a new version at every description and whatever their lists'
-- sizes, each is drawn in its turn, and one whose version stays is
-- drawn once. A canvas whose version is another by a description's
-- second run (again), when the first run spent the room, shows what the
-- first drew, or what it had, and is drawn anew when the place has come
-- round; one for which that is so at every description is a version
-- behind for as long, and one that only a later run describes, or
-- describes at an earlier place than the first, at every description,
-- is not drawn while the first runs spend the room. A canvas that is
-- before the place by the next description, because elements before it
-- went or it moved, waits until the place has come round, and one that
-- is before it every time waits as long as that goes on: a canvas now
-- before and now after a room's worth that are new at every
-- description. A scene keeps 1 MiB of its canvases' lists
-- (std.scene.store.LISTS), those of canvases that are going
-- out by a motion among them until they are gone: the compositor
-- refuses a list past that, the canvas shows the one it had until its
-- next version, and the log says so once. A canvas that has no node, in
-- a box that clips to nothing, is drawn at each description that draws
-- from before it, and its list goes nowhere: what is hidden the layout
-- says, after the block was run. A canvas whose node is made anew by a
-- description sent in two passes (frame), in a box that gains a group
-- of its own in a description that runs out of ids, shows nothing until
-- the next description, which draws it again.
fn canvas k int, w int, h int, version u64, body (fn) = {
  key k
  let i = add CanvasElement
  if i < 0 then return
  els[i].b.w = max 0 w
  els[i].b.h = max 0 h
  els[i].version = version
  for j in 0..ndrawn { if drawns[j].key == els[i].key && drawns[j].version == version then return }
  if haslist (find (mix els[i].key 1)) version then return
  if i < drawfrom then return
  if ndrawn == DRAWS || DRAWBYTES - drawend < scene.LIST_MAX then return
  drawat = ndrawn
  drawns[ndrawn] = Drawn { key = els[i].key, off = drawend, version = version }
  ndrawn = ndrawn + 1
  body ()
  drawend = drawend + drawns[drawat].len
  drawat = -1
}

-- The bytes of the list drawns[i].
fn drawnbytes i int -> str = drawbytes[drawns[i].off..drawns[i].off + drawns[i].len]

-- Whether node id is a canvas the scene has the list of version for.
-- One sent as another kind since has none (update; docs/scene.md 3.6).
fn haslist id u32, version u64 -> bool = {
  let i = int id
  i != 0 && sent[i].shown && sent[i].listed && sent[i].version == version
}

-- Canvas element i has node id: the list this description drew for it
-- goes to that node, the one of the canvas's version when its block ran
-- for two. A node that then has no list of the canvas's version makes
-- the next description due, which keeps no block. Such a canvas that
-- this description drew all the same, at a version it had before the
-- description's last run (again), has that list until its own: what a
-- block drew is not thrown away. One that it did not draw, the first
-- after the place this description drew from, is where the next draws
-- from (drawnext).
fn listfor i int, id u32 = {
  var had = -1
  for j in 0..ndrawn {
    if drawns[j].key == els[i].key then {
      had = j
      if drawns[j].version == els[i].version then {
        drawns[j].id = id
        return
      }
    }
  }
  if haslist id els[i].version then return
  redraw = true
  changed = true
  if had >= 0 then drawns[had].id = id else if drawnext < 0 && i > drawfrom then drawnext = i
}

-- The record just written to the ring is a list's (frame).
fn listwritten = {
  listseqs[nlistseqs % listseqs.len] = scene.seq
  nlistseqs = nlistseqs + 1
}

-- The scene had no room for a canvas's list, which shows the one it
-- had: the log says so, once.
fn listfull = {
  if !saidfull then print "ui: more than 1048576 bytes of canvases' lists in the scene: a canvas shows the list it had\n"
  saidfull = true
}

-- A box with key k whose children are kept: the block describes them,
-- and is not run again while version is what it was at the description
-- before, the children it described then standing in its place, laid
-- out and compared afresh, so their nodes stay. version is the
-- program's word for everything the block reads: a count it raises
-- when that changes, or a hash of it. The block is run all the same
-- when the pointer is on a press in it that watches it (Box's watch),
-- or a press or a click is on one in it, or a field in it has the
-- keys, or was at the description before, or is one of many lines,
-- whose rows are for a room the layout says after it; when keys wait
-- to be read;
-- when a list asked for rows, or a list in it that was scrolled has no
-- node in the scene any more. A block also runs when its text exceeds
-- the room left in the description, when a canvas waits to be drawn
-- (redraw), or when it enters or leaves a shimmer's block. A kept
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
  if m < 0 || memos[m].version != version || memos[m].lit != shimmering || memos[m].hot || keyn > 0 || waiting || relist || grabbing || unkept then return false
  let e = memos[m]
  if count + e.n > ELEMENTS || nlists + e.rowsn > LISTS then return false
  let half = (describing + 1) % 2 * ELEMENTS
  var bytes = 0
  for i in 0..e.n {
    let c = ref keptels[half + e.first + i]
    if c.press && (c.key == hover || c.key == held || c.key == click || c.key == down || c.key == focus) then return false
    if c.key == revealkey && revealkey != 0 then return false
    if c.floats then { for q in 0..nended { if endedkeys[q] == c.key then return false } }
    if c.kind == TextElement then bytes = bytes + latin.keptbytes c.off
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
    if c.b.hover != 0 || c.b.pressed != 0 then looker (count + i)
  }
  for l in 0..e.rowsn {
    var r = keptlists[(describing + 1) % 2 * LISTS + e.rowsat + l]
    r.el = count + r.el
    r.shift = 0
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
    memos[m] = Memo { key = me, version = version, stamp = describing, first = first, n = n, kids = els[current].kids, rowsat = rowsat, rowsn = keptliststop - rowsat, hot = memohot, painted = memopaint, paint = els[current].b.color, lit = shimmering }
  } else if m >= 0 && memos[m].key == me then memos[m] = Memo { }
  memoat = -1
  leave ()
}

-- A line of text in color, as wide as it is long.
fn label s str, color u64, size int, bold bool = {
  let i = latin.line s color NOWRAP (if bold then latin.semibold () else latin.medium ())
  if i >= 0 then {
    els[i].em64 = size * 64
    els[i].lineheight = max size latin.LINE
  }
}

fn text s str, color u64 = { let _ = latin.line s color NOWRAP (latin.medium ()) }

-- A line of text in color in the weight of a title.
fn title s str, color u64 = { let _ = latin.line s color NOWRAP (latin.semibold ()) }

-- A paragraph as wide as its parent lets it be. Unicode gives the
-- opportunities to wrap, with a grapheme split for an over-wide word.
-- A mandatory Unicode separator starts another line.
fn para s str, color u64 = paraheight s color latin.LINE

-- A paragraph with each line lineheight high, at least a line's own.
fn paraheight s str, color u64, lineheight int = pararows s color lineheight false

-- A paragraph the compositor can select without waking the program. Inside a
-- press the paragraph belongs to the button and its press keeps the pointer.
fn selectable s str, color u64 = {
  var pos = 0
  while pos < s.len {
    let cp, size = std.text.codepoint s pos
    if cp == 0xFFFFFFFF then {
      para s color
      return
    }
    pos = pos + size
  }
  var p = current
  while p > 0 {
    if els[p].press then {
      para s color
      return
    }
    p = els[p].parent
  }
  pararows s color latin.LINE true
}

fn pararows s str, color u64, lineheight int, selectable bool = {
  var start = 0
  var many = selectable
  if selectable then {
    enter { w = FILL }
    if sunk == 0 then els[current].selectable = true
  }
  loop {
    let end, next = std.text.line_break.paragraph s start
    if !many && start == 0 && end != s.len then {
      many = true
      enter { w = FILL }
    }
    if end == start && many && !selectable then rect { h = max latin.LINE lineheight } else {
      let i = latin.line s[start..end] color NOWRAP (latin.medium ())
      if i >= 0 then {
        els[i].wrap = true
        els[i].indexed = selectable
        if selectable then {
          var ending = u32 (next - end) << 24
          for b in end..next { ending = ending | u32 s[b] << u32 ((b - end) * 8) }
          els[i].ending = ending
        }
        els[i].lineheight = max latin.LINE lineheight
        els[i].b.w = FILL
      }
    }
    if end == s.len then break
    start = next
  }
  if many then leave ()
}

-- A line of text in color as wide as its parent leaves it, FILL, cut with
-- "..." where it is longer, and placed along that width at Start, Center
-- or End where it is not.
fn cut s str, color u64, along Alignment = cutat s color along (latin.medium ()) latin.SIZE64

-- A cut line (cut) in the weight of a title.
fn cuttitle s str, color u64, along Alignment = cutat s color along (latin.semibold ()) latin.SIZE64

-- A cut line (cut) at the weight coord.
fn cutat s str, color u64, along Alignment, coord int, em64 int = cutspaced s color along coord em64 0

-- Extra space between clusters, from zero to one em in thousandths.
fn cutspaced s str, color u64, along Alignment, coord int, em64 int, spacing int = {
  assert spacing >= 0 && spacing <= 1000
  let i = latin.spacedline s color NOWRAP coord spacing
  if i < 0 then return
  els[i].em64 = em64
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
fn icon i icons.Icon, white bool = sizedicon i white icons.SIZE

fn sizedicon i icons.Icon, white bool, size int = {
  let e = add IconElement
  if e < 0 then return
  if iconimage.w == 0 then {
    let a = icons.asset ()
    iconimage = image.Image { a.desc.hash, int a.desc.w, int a.desc.h }
    push assets a
  }
  let tile = int (u32 i)
  els[e].resource = iconimage.name
  els[e].srcx = icons.srcx tile
  els[e].srcy = icons.srcy tile white
  els[e].flipy = icons.srcy tile (!white)
  els[e].srcw = icons.PX
  els[e].srch = icons.PX
  els[e].b.w = size
  els[e].b.h = size
}

-- A box with no children that shows the picture of the client of cell c,
-- in grey at half its brightness when dim: a CELL node at the box's place and
-- size, its corners the box's radius round (std.scene.Cell),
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
-- would give them (std.scene.MsgKeys): a home's alone, as when
-- it starts an app, whose client may not be the compositor's yet.
fn givekeys w ref Window, c u32 = {
  try send w.out (encode scene.Up { kind = scene.MsgKeys, cell = c })
}

-- Ask Home to return this window to the rail.
fn exitfullscreen w ref Window = {
  try send w.out (encode scene.Up { kind = scene.MsgExitFullscreen })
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
  if hover == me || held == me || click == me || focus == me then memohot = true
  Press { hovered = hover == me, held = held == me, clicked = click == me, written = click == me && clickwritten }
}

-- ---- Menus (docs/scene.md 3.9) ----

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
-- (std.scene.SURFACES): a fifth, in the order of the
-- calls, is not shown, its open as the program left it, and the log
-- says so. When the description's nodes had to be named twice (frame)
-- the one not shown may be a new menu before the others, and stays so
-- until the window is next described. A menu whose anchor scrolls hangs from the anchor's place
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

-- A field with key k: f, whose text is the first f.len bytes of t, the
-- program's own, in color, in a pressable box that clips. The field
-- edits the text in place, to at most t's length (std.ui.edit has the
-- keys): the press and the keys that came since the last description
-- are applied first, up to a submit, and the text drawn is what they
-- left. True at a submit, Enter in a field of one line: the keys after
-- it wait for the field's next description, run again or at the next
-- frame, so that each submit is one true. A field of many lines
-- (FIELD_MULTI) is as high as b says, or as its rows within b's minh
-- and maxh, and scrolls.
fn field k int, f ref Field, t view byte, b Box, color u64 -> bool = hinted k f t b color "" color

-- A field that shows hint in hintcolor while it is empty, true at each
-- submit as field is. A press on it gives it the keys, and so does
-- grab. Its copy, cut and paste chords do nothing, a cut taking
-- nothing out: latin.field takes what the program does about them.
fn hinted k int, f ref Field, t view byte, b Box, color u64, hint str, hintcolor u64 -> bool = latin.field k f t b color hint hintcolor (latin.medium ()) { _ _ _ =>
  false
}

-- The person's text s put in place of field f's selection, f's text
-- being t: what a paste gives, when the clipboard has answered. A
-- field of one line takes it without its line feeds, and any field as
-- much of it as it has room for. False, and nothing changed, when s is
-- not text a field holds (std.ui.edit.holds). In the block of a field's
-- own call it is that field's alone, a clipboard that answers at once;
-- anywhere else the window is described again (again), the field
-- having been described with the text as it was.
fn paste f ref Field, t view byte, s str -> bool = {
  if edit.bound then {
    if edit.ed.key != f.id then panic "ui: FAILED: a paste into another field from a field's own block\n"
    return edit.paste t s 0
  }
  edit.bind f t (latin.medium ())
  let went = edit.paste t s 0
  edit.unbind f
  if went then again ()
  went
}

-- Field f's text, t, is s from now on, the program's doing: the bytes,
-- the length, the caret at the text's end with nothing selected, and
-- another version, by which the kit knows (Field). False, and nothing
-- changed, when s is longer than t or than a field's text may be
-- (std.ui.edit.TEXT). The window is described again (again). Not in
-- the block of a field's own call, where a field is being worked on.
fn set f ref Field, t view byte, s str -> bool = {
  if edit.bound then panic "ui: FAILED: a field set from a field's own block\n"
  if s.len > t.len || s.len > edit.TEXT then return false
  for i in 0..s.len { t[i] = s[i] }
  if f.len > s.len then erasebytes t[s.len..min f.len t.len]
  f.len = s.len
  f.caret = s.len
  f.anchor = s.len
  f.upstream = false
  f.goal = 0
  f.scrollx = 0
  f.version = f.version + 1
  again ()
  true
}

-- ---- Keys ----

const KEYS int = 64

-- The key press or repeat available to a description.
type Key = rec
  code u32,
  logical u32,
  modifiers u32,
  gesture u32,
  time u64,
  textsize u32,
  text arr 32 byte

global keyevents arr KEYS Key
global keyn int = 0

-- A click can wait behind another input until after a modifier is up.
-- Keep the modifiers at button down through the matching release.
global modifiers u32

global pressmods u32

-- A field stopped at an Enter in this description with keys after it:
-- they are kept for its next description, which is then due.
global waiting bool = false

-- The logical keys a field reads, and the arrows up and down,
-- which a program reads.
const KEY_ESC u32 = scene.KEY_NAMED + 1

const KEY_BACKSPACE u32 = scene.KEY_NAMED + 14
const KEY_ENTER u32 = scene.KEY_NAMED + 28
const KEY_HOME u32 = scene.KEY_NAMED + 102
const KEY_UP u32 = scene.KEY_NAMED + 103
const KEY_LEFT u32 = scene.KEY_NAMED + 105
const KEY_RIGHT u32 = scene.KEY_NAMED + 106
const KEY_END u32 = scene.KEY_NAMED + 107
const KEY_DOWN u32 = scene.KEY_NAMED + 108
const KEY_DELETE u32 = scene.KEY_NAMED + 111

-- The number of keys that came since the last description, or waited
-- after a field's Enter or behind a press, at most KEYS a description and
-- the rest waiting for the next, and are the program's, keyevents[0..n]: all of them while no field has the keys and none is
-- about to take them (grab), else none. A field has the keys while it
-- is described: when the one that had them was described no more, the
-- description lets them go and is run again (describe), and the
-- program reads the keys then. A field with the keys takes all there
-- are and passes none on: a program reads a chord of its own, one no
-- field has, from keyevents before its fields' calls, and takes it and
-- the keys before it out (used).
fn keys -> int = if focus == 0 && !grabbing && !tolast then keyn else 0

-- The first n of the keys taken out: the program read them. A field that
-- takes the keys in this description (grab) edits those after them, and
-- a description again does not read them twice.
fn used n int = {
  let k = min n keyn
  for q in k..keyn { keyevents[q - k] = keyevents[q] }
  for q in keyn - k..keyn { keyevents[q] = Key { } }
  keyn = keyn - k
}

-- No field has the keys: they are the program's (keys), those an Enter
-- left in this description too.
fn letgo = {
  focus = 0
  grabbing = false
  waiting = false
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
  if kind == TextElement then els[i].hw = latin.wide i else {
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
  if kind == TextElement then els[i].hh = latin.height i else {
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
  rowpad int,
  fieldx int,
  drags bool,
  listed bool,
  version u64,
  texture u32,
  texturegen u32

global sent buffer 4097 Sent
global senttext arr 1048576 byte
global slots arr 8192 u16

-- The ids no node has, in a ring: one is taken at its head and given
-- back at its tail, so that an id is used again as late as may be. A
-- box that leaves by a motion (Box's exitx, exity) keeps its node in
-- the scene until the motion rests, with what was under it, while its
-- ids are free here: leaving marks the id of such a node and of each
-- node under it, and the description that takes one of them first has
-- whatever the scene still holds under it go (changes).
global free arr 4096 u16

global freehead int = 0
global freecount int = 0
global leaving arr 4097 bool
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
  if m.kind != scene.Canvas then {
    sent[i].listed = false
    sent[i].texture = 0
    sent[i].texturegen = 0
  }
  for k in 0..len { senttext[(i - 1) * 256 + k] = bytes[k] }
  puts = puts + 1
  true
}

-- Whether records a and b say one node: every field the kit sets, and
-- the resource of a node that names one.
fn same a scene.Node, b scene.Node -> bool = {
  if a.kind != b.kind || a.parent != b.parent || a.order != b.order || a.x != b.x || a.y != b.y || a.w != b.w || a.h != b.h then return false
  if a.color != b.color || a.bordercolor != b.bordercolor || a.border != b.border || a.paint != b.paint || a.flags != b.flags || a.blur != b.blur then return false
  if a.scrollx != b.scrollx || a.scrolly != b.scrolly || a.contentw != b.contentw || a.contenth != b.contenth then return false
  if a.em != b.em || a.weight != b.weight || a.textsize != b.textsize || a.saidsize != b.saidsize || a.rowfirst != b.rowfirst || a.cell != b.cell then return false
  if a.effect != b.effect || a.blend != b.blend then return false
  for i in 0..4 { if a.radii[i] != b.radii[i] || a.source[i] != b.source[i] then return false }
  a.kind != scene.Outline && a.kind != scene.GlyphRun && a.paint != scene.ImagePaint || scene.samename a.resource b.resource
}

fn sametext i int, bytes str -> bool = {
  for k in 0..bytes.len { if senttext[(i - 1) * 256 + k] != bytes[k] then return false }
  true
}

-- The nodes of this description, in the order of the calls, before
-- their orders are given and they are compared: the node's id, its record
-- and where its payload is in the description's (payload); where it comes in from and goes out to;
-- and how it looks in its states (want): hovered and pressed the
-- colour, 0 for as it is, or for an icon (flip) its other one, whose
-- row of the atlas is flipy.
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
  flip bool,
  flipy f32

global outs buffer 4096 Out
global nout int = 0

-- The canvases of this description that show a texture
-- (std.ui.image.show) whose node the scene has not been told that
-- texture for: a record each, which the caller of changes writes after
-- the nodes (frame), the node having that texture as sent from changes
-- on.
-- textured counts the description's such canvases, of which a scene
-- shows TEXTURES; losttextures those past that, which are not shown,
-- and saidtextures is the count the log last said.
global textureouts arr 4 scene.CanvasTexture = arr 4 scene.CanvasTexture

global ntextureouts int = 0
global textured int = 0
global losttextures int = 0
global saidtextures int = 0

-- The look last sent for a node in a state, at twice its id for hovered
-- and one more for pressed: the fields of std.scene.State, 0 for none, and
-- the colour or the source.
type Look = rec fields u32, color u64, source arr 4 f32

global looks arr 8194 Look

-- The node of element i queued last shows the element's states, when
-- it names any: a box its hover and pressed fills, a text's nodes its
-- inks, an icon its other one.
fn want i int = {
  let o = ref outs[nout - 1]
  o.hover = els[i].b.hover
  o.pressed = els[i].b.pressed
  if els[i].kind == IconElement && (o.hover != 0 || o.pressed != 0) then {
    o.flip = true
    o.flipy = f32 els[i].flipy
  }
}

-- The look node j of this description is to have in state s, 0 hovered
-- and 1 pressed.
fn lookfor j int, s int -> Look = {
  let color = if s == 0 then outs[j].hover else outs[j].pressed
  if color == 0 then return Look { }
  if !outs[j].flip then return Look { fields = scene.STATE_COLOR, color = color }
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
-- state where it is not the one last sent, hovered and pressed
-- (docs/scene.md 3.9), none taking one back. Two a node at most.
global stateouts arr 8192 scene.State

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
    let named = outs[j].hover != 0 || outs[j].pressed != 0
    if !sent[id].shown || sent[id].n.kind != outs[j].n.kind then {
      looks[2 * id] = Look { }
      looks[2 * id + 1] = Look { }
    }
    if !named && !sent[id].styled then continue
    for st in 0..2 {
      let wanted = lookfor j st
      if !samelook wanted looks[2 * id + st] then {
        looks[2 * id + st] = wanted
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

global lastorder arr 4097 int
global nextsame arr 4096 int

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
-- which its children go under; a text's GLYPH_RUN nodes, the first of a row saying the row, and
-- its caret; an icon's BOX, which its image fills. Each under the nearest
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
  if els[i].hidden then return
  if els[i].depth >= scene.DEPTH_MAX then panic "ui: FAILED: clip, scroll, moving and fading boxes and presses with looks nested 32 deep with something in them: the compositor's scene is at most 32 deep (std.scene.DEPTH_MAX)\n"
  let kind = els[i].kind
  if kind == TextElement then {
    latin.emit i parent x y
    return
  }
  if kind == CanvasElement then {
    let n = scene.Node { kind = scene.Canvas, parent = parent, x = f32 x, y = f32 y, w = f32 els[i].w, h = f32 els[i].h }
    let first = int (find (mix me 1))
    if first != 0 && sent[first].stamp == stamp then panic "ui: FAILED: a canvas with the key of an element before it in its box\n"
    let id = claim (mix me 1) me
    if queue id n 0 0 then listfor i id
    return
  }
  if kind == TextureElement then {
    if textured == scene.TEXTURES then {
      losttextures = losttextures + 1
      return
    }
    textured = textured + 1
    let n = scene.Node { kind = scene.Canvas, parent = parent, x = f32 x, y = f32 y, w = f32 els[i].w, h = f32 els[i].h }
    let id = claim (mix me 7) me
    if queue id n 0 0 then {
      let had = ref sent[int id]
      if !had.shown || had.n.kind != scene.Canvas || had.texture != els[i].texture || had.texturegen != els[i].texturegen then {
        textureouts[ntextureouts] = scene.CanvasTexture { id, els[i].texture, els[i].texturegen, u32 els[i].srcw, u32 els[i].srch }
        ntextureouts = ntextureouts + 1
      }
    }
    return
  }
  if kind == OutlineElement then {
    let n = scene.Node { kind = scene.Outline, parent = parent, x = f32 x, y = f32 y, w = f32 els[i].w, h = f32 els[i].h, color = els[i].color, resource = els[i].resource }
    let _ = queue (claim (mix me 1) me) n 0 0
    return
  }
  if kind == ImageElement || kind == IconElement then {
    var n = scene.Node { kind = scene.Box, paint = scene.ImagePaint, parent = parent, x = f32 x, y = f32 y, w = f32 els[i].w, h = f32 els[i].h, resource = els[i].resource }
    n.source[0] = f32 els[i].srcx
    n.source[1] = f32 els[i].srcy
    n.source[2] = f32 els[i].srcw
    n.source[3] = f32 els[i].srch
    if queue (claim (mix me 1) me) n 0 0 && kind == IconElement then want i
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
    let _ = queue s { kind = scene.Surface, parent = parent, x = f32 x, y = f32 y, w = f32 ww, h = f32 hh } 0 0
    els[i].depth = els[i].depth + 1
    els[i].node = s
    els[i].gx = els[i].x
    els[i].gy = els[i].y
    parent = s
    x = 0
    y = 0
  }
  let radii = corners i
  let bordered = els[i].b.border > 0 && els[i].b.bordercolor != 0
  let grouped = els[i].b.clip || els[i].b.scroll || els[i].selectable
  let empty = grouped && (ww == 0 || hh == 0)
  let moves = !empty && els[i].b.curve != scene.NoCurve && els[i].b.duration > 0
  let shifted = els[i].b.keepgroup || els[i].b.offsetx != 0 || els[i].b.offsety != 0
  let width = f32 ww - els[i].b.trimw
  let height = f32 hh - els[i].b.trimh
  let own = moves || shifted || (els[i].scoped || els[i].b.fade > 0 || els[i].b.blend != scene.Normal) && !empty
  let shadowed = els[i].b.shadowcolor != 0
  let boxed = els[i].b.color != 0 || bordered || els[i].press || els[i].b.hover != 0 || els[i].b.pressed != 0 || els[i].b.backdrop > 0
  var under = parent
  var ox = f32 x
  var oy = f32 y
  if own then {
    if els[i].depth + 1 >= scene.DEPTH_MAX then panic "ui: FAILED: clip, scroll, moving and fading boxes and presses with looks nested 32 deep with something in them: the compositor's scene is at most 32 deep (std.scene.DEPTH_MAX)\n"
    let g = shell i parent x y
    if g == 0 then {
      els[i].hidden = true
      return
    }
    under = g
    ox = 0
    oy = 0
  }
  if shadowed then {
    let b = ref els[i].b
    var n = scene.Node { kind = scene.Box, parent = under, x = ox, y = oy, w = width, h = height, radii = radii, color = b.shadowcolor, blur = b.shadow }
    if b.shadowpixels then {
      n.flags = scene.NODE_PIXEL_SHADOW
      n.source[0] = b.shadowx
      n.source[1] = b.shadowy
      n.source[2] = b.spread
    } else {
      let d = b.spread
      n.x = ox + b.shadowx - d
      n.y = oy + b.shadowy - d
      n.w = width + 2 * d
      n.h = height + 2 * d
      for j in 0..4 { if radii[j] > 0 then n.radii[j] = radii[j] + d }
    }
    if moves then motion i (ref n)
    let _ = queue (claim (mix me 6) me) n 0 0
  }
  if boxed then {
    let flags = if !els[i].press then 0 else if els[i].b.watch || els[i].drags then scene.NODE_INPUT else scene.NODE_INPUT | scene.NODE_QUIET
    var n = scene.Node { kind = scene.Box, parent = under, x = ox, y = oy, w = width, h = height, radii = radii, color = els[i].b.color, flags = flags }
    if els[i].press && els[i].b.touch then n.flags = n.flags | scene.NODE_TOUCH
    if els[i].lit then n = shimmered n
    if els[i].b.backdrop > 0 then {
      n.paint = scene.BackdropPaint
      n.effect = 0
      for c in 0..4 { n.source[c] = 0 }
      n.source[0] = if f32 els[i].b.backdrop < scene.BACKDROP_BLUR_MAX then f32 els[i].b.backdrop else scene.BACKDROP_BLUR_MAX
    }
    if bordered then {
      n.border = els[i].b.border
      n.bordercolor = els[i].b.bordercolor
    }
    if moves then motion i (ref n)
    let id = claim (mix me 1) me
    if queue id n 0 0 then want i
    if id != 0 then {
      sent[int id].drags = els[i].drags
      if els[i].drags && i + 1 < count && els[i + 1].parent == i && els[i + 1].kind == TextElement then {
        let line = ref els[i + 1]
        sent[int id].fieldx = line.x - els[i].x - line.shift
      }
    }
  }
  if els[i].shows then {
    let n = scene.Node { kind = scene.Cell, parent = under, x = ox, y = oy, w = width, h = height, radii = radii, cell = els[i].cell, flags = (if els[i].dim then scene.NODE_DIM else 0) }
    let _ = queue (claim (mix SHOWN (u64 els[i].cell)) me) n 0 0
  }
  if !grouped then return
  if empty then {
    els[i].hidden = true
    return
  }
  let g = if own then group i under 0 0 ww hh else group i parent x y ww hh
  if g == 0 then els[i].hidden = true
}

-- Box i's corners: its radius, less the corners its square names.
fn corners i int -> arr 4 f32 = {
  var radii = scene.round (f32 els[i].b.radius)
  for c in 0..4 { if els[i].b.square & u32 1 << u32 c != 0 then radii[c] = 0 }
  radii
}

-- The binary16 of v between 0 and 1, as a color's alpha has an opacity.
fn half v f32 -> u64 = {
  if !(v > 0) then return 0
  if v >= 1 then return 0x3C00
  var a = v
  var e = 15
  while a < 1 && e > 0 {
    a = a * 2
    e = e - 1
  }
  if e == 0 then return 0
  (u64 e << 10) + u64 (int ((a - 1) * 1024 + 0.5))
}

-- Group n of box i shows what is under it less the box's fade, as one
-- thing (docs/scene.md 3.5): its color's alpha is what is left.
fn fades i int, n ref scene.Node = if els[i].b.fade > 0 then {
  n.flags = n.flags | scene.NODE_OPACITY
  n.color = half (1 - els[i].b.fade) << 48
}

-- The group of a box that moves, fades or shows states, under parent
-- at x, y: the box's own, the one that moves and fades, with where the
-- box comes in from and goes out to, and whose states what is under it
-- shows. The box's shadow, its own BOX, a cell's picture and, when the
-- box clips or scrolls, the group that does (group) go under it, so
-- that what scrolls is the content and not the box, and its clip cuts
-- neither its shadow nor its own BOX or picture, whose round corners
-- a clip of the same corners would thin twice. It is the same node
-- whatever the box looks like and whether it clips: a box that is
-- given a fill, a corner or a clip does not come in anew. Its id, or
-- 0 when none was free.
fn shell i int, parent u32, x i32, y i32 -> u32 = {
  let g = claim (mix els[i].key 4) els[i].key
  if g == 0 then return 0
  var n = scene.Node { kind = scene.Group, parent = parent, x = f32 x + els[i].b.offsetx, y = f32 y + els[i].b.offsety }
  if els[i].scoped then n.flags = scene.NODE_STATES
  n.blend = els[i].b.blend
  fades i (ref n)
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

-- Box i's clip or scroll GROUP under parent at x, y, which its
-- children go under: ww by hh, neither 0, with the box's corners, and
-- a scroll box's content and offset. A clip goes to the size and the
-- corners a later description gives it by the box's curve, as the
-- box's BOX does; a scroll group has no curve, which would move where
-- it is scrolled to as well. The group's id, or 0 when none was free.
fn group i int, parent u32, x i32, y i32, ww int, hh int -> u32 = {
  let g = claim (mix els[i].key 2) els[i].key
  if g == 0 then return 0
  var n = scene.Node { kind = scene.Group, parent = parent, x = f32 x, y = f32 y, w = f32 ww - els[i].b.trimw, h = f32 hh - els[i].b.trimh, radii = corners i }
  if els[i].selectable then n.flags = scene.NODE_SELECTABLE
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
  if l >= 0 && lists[l].shift != 0 then n.scrolly = clampf (sent[int g].n.scrolly - f32 lists[l].shift) (f32 (min 0 (hh - extent i))) 0
  if l >= 0 && lists[l].wish > 0 then n.scrolly = clampf (-f32 (toshow (lists[l].wish - 1) lists[l].rowh lists[l].pad (int (-n.scrolly)) hh)) (f32 (min 0 (hh - extent i))) 0
  if els[i].b.scroll then if let distance = els[i].b.scrollto then {
    if els[i].b.row then n.scrollx = clampf (-distance) (n.w - n.contentw) 0 else n.scrolly = clampf (-distance) (n.h - n.contenth) 0
  }
  let first = !sent[int g].shown
  if !els[i].b.scroll && els[i].b.curve != scene.NoCurve && els[i].b.duration > 0 then motion i (ref n)
  let _ = queue g n 0 0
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
-- (std.scene.NODE_EXIT): the scene moves it out while the
-- program sleeps. A cell's picture under it goes at once, and before
-- the box's put, which the scene may act on before it has the delete:
-- a cell has one picture, and the box may be shown again before it has
-- gone. So does a menu's surface under it: the scene counts a surface
-- until it is deleted, and the kit knows of none it has no node for
-- (heldmenus). What is under such a surface goes with it, a menu's
-- menu and a cell's picture in a menu too, and has no delete of its
-- own, which the scene would refuse. A canvas that shows a texture
-- goes at once as well, one of the scene's four until it is deleted
-- (deleting). No node that stays is under one that
-- goes when a node goes here: the puts moved it, and a sweep that
-- comes before them (lifts) first puts each such node under the root,
-- as it was last sent but for that, or bare if it showed an image
-- (lifted, sweeps). What a pass writes for a node is sweeps' to say,
-- and what the nodes that went leave is swept's: a function that is
-- given a block is compiled where it is called, the block in it, so
-- what is written here is compiled twice for each caller of changes,
-- and those two once.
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
-- under one that goes (lifted); pass 0 the delete of a cell's picture,
-- a surface or a canvas that shows a texture under a node that goes out
-- by a motion; pass 1 the delete of a node that goes, or its put where
-- it goes out to.
-- A lifted node is put as it was last sent, and an image's box
-- (std.ui.image) named the image it showed then, which the
-- program may have let go since: a record that names one let go is
-- refused. So that box is lifted bare, a box of its place and size,
-- and its own put, which follows, has the image it shows now.
fn sweeps pass int, id int -> Swept = {
  if pass < 0 then {
    if !lifted id then return NoRecord
    sent[id].n.parent = 0
    let was = sent[id].n
    if was.paint == scene.ImagePaint && !scene.samename was.resource iconimage.name then sent[id].n = scene.Node { id = was.id, kind = scene.Box, x = was.x, y = was.y, w = was.w, h = was.h, order = was.order }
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
      looks[2 * id] = Look { }
      looks[2 * id + 1] = Look { }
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
-- motion; or it is, under one that does, a cell's picture, a surface,
-- or a canvas that shows a texture, which is one of the scene's four
-- (std.scene.TEXTURES) for as long as the scene has it:
-- the description that no longer has it may show four others.
fn deleting id int -> bool = {
  if !sent[id].live || sent[id].stamp == stamp || !sent[id].shown then return false
  let top = topgone id
  let exits = sent[top].outx != 0 || sent[top].outy != 0
  if top == id then return !exits
  let textured = sent[id].n.kind == scene.Canvas && sent[id].texture != 0
  exits && (sent[id].n.kind == scene.Cell || sent[id].n.kind == scene.Surface || textured) && !insurface id top
}

-- Whether the scene has node id, which this description named, under
-- a node that goes: its parent there is of no element of this
-- description. A sweep that comes before the puts first puts such a
-- node under the root, as it was last sent but for that (an image's
-- box bare, as sweeps says), with what is under it: what goes then
-- takes nothing that stays, by its delete, by its motion's rest, or
-- when its id, free from that sweep on, is put as another node. The
-- node's own put, with the rest, has it where this description has
-- it.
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
-- The keys the description leaves go with it, unless a field stopped at
-- an Enter before them: they wait for the next frame, which is due.
-- A description whose layout gives a field another room than it was
-- described with is run once more, with that room and without the
-- keys the first run left, which the program has read (latin.field).
-- The description laid out, its nodes compared with what the compositor
-- holds and what differs sent, then a present.
-- No id was free for a node while nodes of the last description that
-- are not in this one still held theirs, or its new menus and the
-- surfaces the scene still holds are more than the scene takes. Those
-- go first, and the
-- description's nodes are named once more, the ones named already by
-- their keys, and of its menus first the ones whose surfaces that left
-- in the scene, so that the puts make no surface more than the scene
-- takes: a new menu that had no id before may be the one not shown,
-- whichever comes first, and nothing makes the next description due,
-- which shows the menus by the calls' order again. A node that goes
-- takes what the compositor holds under it,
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
-- Even the first ring flush can present nodes that name this image.
fn frame w ref Window, body (fn) = {
  describe { body () }
  for i in 0..assets.len {
    let _ = sendresource (clone w.out) assets[i].desc (clone assets[i].object)
  }
  if let r = w.remote then {
    changes { remove id n bytes =>
      loop {
        let went = if remove then scene.trydelete r.bytes id else scene.tryput r.bytes n bytes
        if went then break
        flush w
      }
    }
    for i in 0..nstates { while !scene.trystate r.bytes stateouts[i] { flush w } }
    for i in 0..ndrawn {
      while !scene.trylist r.bytes drawns[i].id (drawnbytes i) { flush w }
      listwritten ()
    }
    for i in 0..ntextureouts { while !scene.trytexture r.bytes textureouts[i] { flush w } }
    w.remote = Some r
  } else panic "ui: a remote frame needs a ring"
  present w
}

global toldcaret opt scene.Caret

-- Hold a sender only while the window has a focused field.
global caretout buffer 1 wchan scene.Msg

fn present w ref Window = {
  try send w.out (encode scene.Up { kind = scene.MsgPresent })
  inflight = true
  let caret = composition.caret ()
  var was = false
  if let old = toldcaret then {
    was = true
    if old.node == caret.node && old.generation == caret.generation && old.field == caret.field && old.x == caret.x && old.y == caret.y && old.w == caret.w && old.h == caret.h then return
  }
  if caret.node != 0 || was then {
    try send w.out (encode scene.Up { kind = scene.MsgCaret, caret = caret })
    toldcaret = Some caret
    if caret.node == 0 then trim caretout else if caretout.len == 0 then push caretout (clone w.out)
  }
}

-- A new field gets its width, then the height of its wrapped rows.
fn describe body (fn) = {
  edit.frameid = edit.frameid + 1
  edit.framebudget = edit.SLICE
  var t0 = cpuTicks ()
  var t1 = t0
  unkept = redraw
  redraw = false
  ndrawn = 0
  drawend = 0
  drawlost = false
  keysread = false
  for pass in 0..3 {
    for _ in 0..4 {
      begin ()
      t0 = cpuTicks ()
      body ()
      if current != 0 || sunk != 0 || shimmering then panic "ui: FAILED: a box or a shimmer's block not left at the end of a description: a block of it returned from the function it is in\n"
      if tolast then {
        tolast = false
        focus = fieldbefore
        if fieldbefore != 0 then redo = true
      } else if focus != 0 && !fieldkeyed then {
        focus = 0
        redo = true
      }
      if !redo then break
    }
    changed = waiting || redo || inputn > 0 || edit.morelayout
    relist = false
    t1 = cpuTicks ()
    layout ()
    var rewrap = false
    for q in 0..nwraps {
      let i = wraps[q]
      if edit.roomed wrapids[q] (els[i].w - 2 * padw i) (max 0 (els[i].h - 2 * padh i)) then rewrap = true
    }
    if !rewrap then break
    if pass == 2 then changed = true else if !waiting then used keyn
  }
  if lost > 0 && !saidlost then print "ui: more than 4096 elements in a description: the last " lost " are not shown\n"
  if drawlost && !saiddrawlost then print "ui: more than 262144 bytes of draws on a canvas: the rest are not drawn\n"
  if ndrawn > 0 then saiddrawlost = drawlost
  saidlost = lost > 0
  if latin.textcut && !saidcut then print "ui: more than 65536 bytes of text in a description: the rest is cut\n"
  saidcut = latin.textcut
  if cutrows > 0 && !saidlong then print "ui: a list of more than 16777216 units: its last " cutrows " rows are not shown\n"
  saidlong = cutrows > 0
  if !waiting then used keyn
  buildticks = t1 - t0
  layoutticks = cpuTicks () - t1
}

-- Deliver changed nodes in order to a local tree or to the scene writer.
-- The records a node is sent as, in their order: one whose id an exit's
-- node had is first put and deleted as an empty group, which takes
-- whatever the scene still held under that id; one that comes in from
-- somewhere (Box's enterx, entery) is put there with no motion and then
-- at its place with its own, in one present (docs/scene.md 3.4).
-- One write of the caller's block serves all four, since a block is
-- inlined where it is called. The nodes' looks in their states are not
-- written here: the caller writes stateouts after the nodes, which a
-- state's record needs there (frame). So with the canvases' lists and
-- textures (drawns, textureouts): the caller writes them after the
-- nodes, and each is the node's as sent from here on. A caller that
-- writes no texture's record, as the compositor's own description does
-- not (sys.desktop.localcommand), shows none: such a canvas is empty.
fn changes write (fn bool, u32, scene.Node, str) = {
  let started = cpuTicks ()
  stamp = stamp + 1
  nout = 0
  ntextureouts = 0
  textured = 0
  losttextures = 0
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
  drawnext = -1
  for i in 0..count { emit i }
  if dropped > 0 || heldmenus + newmenus > scene.SURFACES then {
    sweep true { remove id n bytes => write remove id n bytes }
    stamp = stamp + 1
    nout = 0
    ntextureouts = 0
    textured = 0
    losttextures = 0
    dropped = 0
    latin.placed = 0
    nmenus = nmenus - newmenus
    newmenus = 0
    lostmenus = 0
    renaming = true
    for j in 0..ndrawn { drawns[j].id = 0 }
    drawnext = -1
    for i in 0..count { emit i }
    renaming = false
  }
  drawfrom = max 0 drawnext
  var listing = 0
  for j in 0..ndrawn {
    let d = drawns[j]
    if d.id == 0 then continue
    sent[int d.id].listed = true
    sent[int d.id].version = d.version
    drawns[listing] = d
    listing = listing + 1
  }
  ndrawn = listing
  for i in 0..ntextureouts {
    sent[int textureouts[i].id].texture = textureouts[i].texture
    sent[int textureouts[i].id].texturegen = textureouts[i].gen
  }
  if dropped > 0 && dropped != saiddropped then print "ui: " dropped " nodes of the description are not shown: the compositor holds 4096 a client\n"
  saiddropped = dropped
  if lostmenus > 0 && lostmenus != saidmenus then print "ui: more than 4 menus in a description: the last " lostmenus " are not shown\n"
  if losttextures > 0 && losttextures != saidtextures then print "ui: more than 4 canvases that show a texture in a description: the last " losttextures " are not shown\n"
  saidtextures = losttextures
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
    enqueue { kind = ReleaseInput } 1
  }
  records = puts + deletes
  reconcileticks = cpuTicks () - started
}

fn payload o ref Out -> str = latin.placements[o.off..o.off + o.len]

-- A new description: the root, the window's size, open; what it reads
-- of the inputs that wait (readinputs).
fn begin = {
  edit.morelayout = false
  composition.begin ()
  latin.begin ()
  describing = describing + 1
  drawat = -1
  nlists = 0
  wantrow = -1
  cutrows = 0
  kepttop = 0
  keptliststop = 0
  nlookers = 0
  said = -1
  memoat = -1
  redo = false
  waiting = false
  count = 1
  sunk = 0
  lost = 0
  current = 0
  haskey = false
  els[0] = El { kind = BoxElement, parent = -1, key = 1, press = true, b = Box { w = max 1 winw, h = max 1 winh } }
  click = 0
  pressin = Input { }
  dragin = Input { }
  fieldbefore = 0
  fieldkeyed = false
  nwraps = 0
  readinputs ()
}

-- What a description reads of the inputs that wait, in the order they
-- came: when no keys are left and the oldest is the button's, a press
-- (held) and its release, the click when it is one; when it is a menu's
-- end, that and the ends next to it (endedkeys); else the keys up to
-- the button's next, at most KEYS, the rest waiting. A description reads
-- a press or keys, not both: the keys after a press are read once its
-- description has given the keys to the field it is on, so that keys go
-- where the presses before them gave them. And one that read an end
-- reads nothing after it: what a click after the end opens is a menu
-- anew, of the description after the one that let the ended one go.
-- A frame that read keys reads no press after them, however often its
-- description is run: the press waits for the next frame, which is
-- due, and is placed by the scroll the keys left, which a field has of
-- what was sent (latin.field).
fn readinputs = {
  if nended > 0 then return
  var take = 0
  composition.pending = None
  if keyn == 0 && !keysread && inputn > 0 && inputs[0].kind == ComposeInput then {
    composition.pending = inputs[0].composition
    keysread = true
    take = 1
  } else if keyn == 0 && inputn > 0 && inputs[0].kind == EndedInput then {
    while take < inputn && inputs[take].kind == EndedInput && nended < endedkeys.len {
      endedkeys[nended] = inputs[take].owner
      nended = nended + 1
      take = take + 1
    }
  } else if keyn == 0 && inputn > 0 && inputs[0].kind != KeyInput && !keysread then {
    var reading = true
    while reading && take < inputn && (inputs[take].kind == PressInput || inputs[take].kind == ReleaseInput || inputs[take].kind == MoveInput) {
      let i = inputs[take]
      take = take + 1
      if i.kind == PressInput then {
        held = i.owner
        pressin = i
        pressmods = i.modifiers
      } else if i.kind == MoveInput then {
        if pressin.owner == i.owner then reading = false else dragin = i
        if !reading then take = take - 1
      } else {
        held = 0
        click = i.owner
        clickwritten = i.written
        reading = false
      }
    }
  } else {
    while take < inputn && inputs[take].kind == KeyInput && keyn < KEYS {
      keyevents[keyn] = inputs[take].key
      keyn = keyn + 1
      take = take + 1
    }
    if keyn > 0 then keysread = true
  }
  for q in take..inputn { inputs[q - take] = inputs[q] }
  for q in inputn - take..inputn { inputs[q] = Input { } }
  inputn = inputn - take
  if inputn == 0 then saidinputs = false
}

-- The window on the compositor channel, direct or inside init's service grants.
fn window grants ref std.start.Grants -> Window = {
  let out = grants.sceneout
  let inbox = grants.scenein
  windowon (try out) (try inbox)
}

-- The window on a Channel to the compositor that the program was handed,
-- out and inbox its two ends: the ring made and sent, the tile's size
-- asked. Ends the cell when there is no
-- compositor at the other end.
fn windowon out wchan scene.Msg, inbox rchan scene.Msg -> Window = {
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some (clone ring))
  try send out (encode scene.Up { kind = scene.MsgInfo })
  let info = try decode scene.Info (try recv inbox)
  if info.kind != scene.MsgInfo then panic "ui: FAILED: opening the scene: run beside the compositor, as its client\n"
  start info
  Window { out = out, inbox = inbox, remote = Some Ring { ring, bytes } }
}

fn start info scene.Info = {
  winw = int info.w
  winh = int info.h
  mycell = int info.cell
  iconimage = image.Image { }
  trim assets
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
  while inflight { message (try recv w.inbox) }
}

-- ---- Input ----

global hover u64 = 0
global held u64 = 0
global click u64 = 0

-- Whether a program made some of click.
global clickwritten bool = false

global focus u64 = 0
global grabbing bool = false

-- The press this description read, for the field it is on: where in
-- the field's box and which in a row of presses; and where the pointer
-- went with the button held on a field. Each is read once, by its
-- field, its owner 0 from then. A move that waits behind a press on
-- the same field is read by the description after the press's, so
-- that a field has the press before the drag.
global pressin Input = Input { }

global dragin Input = Input { }

-- The fields of this description, for Tab: the one described before
-- the one being described, 0 for none; whether the keys go to the last
-- field described, a Shift-Tab's in the first; whether a field was
-- described with the keys (describe lets them go when none was); and
-- whose rows the layout is to say the room of, a field of many lines:
-- its element and its record's id.
global fieldbefore u64 = 0

global tolast bool = false
global fieldkeyed bool = false
global wraps arr 8 int = arr 8 int
global wrapids arr 8 u64 = arr 8 u64
global nwraps int = 0

-- Whether this frame's description read keys (readinputs).
global keysread bool = false

-- The press the left button holds now, as the compositor said: its
-- release on it is a click, unless the press's node went before it
-- (changes ends the press then). held is what descriptions see, read in
-- order from the inputs (readinputs).
global down u64 = 0

-- Whether a program made that press, or any that came before its release.
global downwritten bool = false

type InputKind = enum#u32 KeyInput#0 | PressInput#1 | ReleaseInput#2 | EndedInput#3 | MoveInput#4 | ComposeInput#5

-- What no description has read yet: a key, and its time by the key's
-- clock; the left button down on a press, owner its key, x and y where
-- in its box, in units, and clicks how many presses in a row this is,
-- for a field; the pointer moved to x, y with the button held on a
-- field, owner its key; the button up, owner the press's key when it
-- is a click, else 0, and written whether a program made some of it; or
-- a menu the compositor ended, owner its key.
type Input = rec
  kind InputKind,
  owner u64,
  modifiers u32,
  key Key,
  composition opt scene.Composition,
  x f32,
  y f32,
  clicks int,
  written bool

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

global inputs arr INPUTS Input
global inputn int = 0
global saidinputs bool = false

-- An input that came, put after those that wait when there are n free
-- slots for it, and the window due; else lost, and the log says so. The
-- buttons and the keys have their 128 slots, less the one a kept down
-- holds for its up, and the ends theirs: neither takes the other's.
fn enqueue i Input, n int = {
  if i.kind == MoveInput && inputn > 0 && inputs[inputn - 1].kind == MoveInput && inputs[inputn - 1].owner == i.owner then {
    inputs[inputn - 1] = i
    return
  }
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

-- Whether the field described last has the keys.
fn keyed -> bool = focus != 0 && focus == fieldbefore

-- A message from the compositor: a frame shown, the tile's new size, the
-- pointer, a key, a scroll group moved, a menu ended, or a refusal: of
-- a canvas's list the scene had no room for, which the log says
-- (listfull); any other is a bug of the kit's and ends the cell.
fn handle m scene.Msg = {
  let presented = inflight
  message m
  if presented && !inflight then trim assets
}

-- A flush handles input and waits for a partial frame inside changes.
-- Only the final acknowledgement retires the description's assets.
fn message m scene.Msg = {
  if let kind = scene.kind m then {
    match kind {
      scene.MsgFrame => {
        scene.tail = int (try decode scene.Frame m).tail
        inflight = false
      }
      scene.MsgInfo => {
        let info = try decode scene.Info m
        if int info.w != winw || int info.h != winh then {
          winw = int info.w
          winh = int info.h
          changed = true
        }
      }
      scene.MsgPointer => pointer (try decode scene.Pointer m)
      scene.MsgComposition => enqueue { kind = ComposeInput, composition = Some (try decode scene.Composition m) } 1
      scene.MsgKey => {
        let k = try decode scene.Key m
        if k.textsize > u32 k.text.len then panic "ui: key text exceeds the record\n"
        if k.value == scene.KeyModifiers && modifiers != k.modifiers then changed = true
        modifiers = k.modifiers
        if k.value == scene.KeyDown || k.value == scene.KeyRepeat then enqueue { key = Key { k.code, k.logical, k.modifiers, k.gesture, k.time, k.textsize, k.text } } 1
      }
      scene.MsgScrolled => {
        let s = try decode scene.Scrolled m
        if s.node >= 1 && int s.node < sent.len && sent[int s.node].live then {
          let old = ref sent[int s.node].n
          composition.scrolled s.node (s.scrollx - old.scrollx) (s.scrolly - old.scrolly)
          sent[int s.node].n.scrollx = s.scrollx
          sent[int s.node].n.scrolly = s.scrolly
          if sent[int s.node].rowh > 0 && !inview (int s.node) s.scrolly sent[int s.node].n.h then {
            changed = true
            relist = true
          }
        }
      }
      scene.MsgEnded => {
        let id = int (try decode scene.Ended m).node
        if id >= 1 && id < sent.len && sent[id].live && sent[id].n.kind == scene.Surface then enqueue { kind = EndedInput, owner = sent[id].owner } 1
      }
      scene.MsgRefused => {
        let r = try decode scene.Refused m
        var list = false
        for j in 0..min nlistseqs listseqs.len { if listseqs[j] == r.seq then list = true }
        if list && r.what == scene.RefusedRecord && r.reason == scene.BadFull then listfull () else {
          print "ui: FAILED: the compositor refused " (u32 r.what) " seq " r.seq " for reason " (u32 r.reason) "\n"
          panic "ui: FAILED: a refusal\n"
        }
      }
      _ => { }
    }
  }
}

-- The last press: on what, when by the pointer's clock, where, and how
-- many presses in a row it was. A press within half a second of the one
-- before, on the same element and no further than five units
-- from it, is one more of the row. Keep the full count so a control
-- can act on each pair. Fields select a paragraph from the third on.
global lastdown u64 = 0

global lasttime u64 = 0
global lastx f32 = 0
global lasty f32 = 0
global clicks int = 0

-- A pointer message, on the BOX of a pressable: which one it is over,
-- and the button down and up on it, in order with the keys (Input), a
-- click being a press and a release on it. A field hears where the
-- pointer goes while the button is held on it, and nothing of the
-- pointer over it otherwise.
-- Of a node that went since: the button is up all the same.
fn pointer p scene.Pointer = {
  let id = int p.node
  let left = p.button == scene.BUTTON_LEFT
  if id < 1 || id >= sent.len || !sent[id].live then {
    if p.what == scene.PointerUp && left && down != 0 then {
      down = 0
      enqueue { kind = ReleaseInput } 1
    }
    return
  }
  let owner = sent[id].owner
  if p.what == scene.PointerMove then {
    if sent[id].drags && down == owner then enqueue { kind = MoveInput, owner = owner, x = p.x, y = p.y } 1
  } else if p.what == scene.PointerEnter then {
    if sent[id].drags then return
    hover = owner
    changed = true
  } else if p.what == scene.PointerLeave then {
    if sent[id].drags then return
    if hover == owner then hover = 0
    changed = true
  } else if p.what == scene.PointerDown && left then {
    let dx = p.x - lastx
    let dy = p.y - lasty
    let near = dx >= -scene.CLICKNEAR && dx <= scene.CLICKNEAR && dy >= -scene.CLICKNEAR && dy <= scene.CLICKNEAR
    clicks = if lastdown == owner && p.time >= lasttime && p.time - lasttime <= scene.CLICKTIME && near then clicks + 1 else 1
    lastdown = owner
    lasttime = p.time
    lastx = p.x
    lasty = p.y
    downwritten = p.flags != 0 || down != 0 && downwritten
    let before = inputn
    enqueue { kind = PressInput, owner = owner, modifiers = modifiers, x = p.x, y = p.y, clicks = clicks } 2
    if inputn > before then down = owner
  } else if p.what == scene.PointerUp && left && down != 0 then {
    let inside = p.x >= 0 && p.y >= 0 && p.x < sent[id].n.w && p.y < sent[id].n.h
    let clicked = down == owner && inside
    down = 0
    enqueue { kind = ReleaseInput, owner = (if clicked then owner else 0), written = downwritten || p.flags != 0 } 1
  }
}

type Asset = rec desc scene.Resource, object cap Memory

fn sendasset ch wchan scene.Msg, a Asset -> arr 32 byte = sendresource ch a.desc (clone a.object)

fn sendresource ch wchan scene.Msg, r scene.Resource, object cap Memory -> arr 32 byte = {
  try sendraw ch (encode scene.Up { kind = scene.MsgResource, resource = r, tag = 1 }) (Some object)
  r.hash
}

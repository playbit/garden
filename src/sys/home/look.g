-- sys.home.look: the pieces every region of Home is made of: its
-- colors and measures, a row, a section's title, a key and its value, a
-- link, a button, a chat bubble, and the texts they show built from the
-- tables' numbers and names.

-- ---- Colors ----

-- The colors a person can choose, each 0xRRGGBB in Display P3. The rest
-- of Home's colors derive from them.
type Palette = rec
  window u32,
  text u32,
  accent u32,
  desktop u32,
  title u32,
  sky u32,
  highlight u32

-- Every color Home draws its own parts in: linear Display P3 with
-- straight alpha, as a scene node takes it.
-- In order: the grounds, with titlebar a dialog's top. Words, from the
-- plainest to the faintest, and a comment's prose. Fills of what can be
-- pressed or is selected, path being on the way to what is. The veil of
-- a button pressed on the rail, and the grip between windows. Lines, and the veil over an icon that is off. The accent of a
-- primary action or a selection, its stronger form, which also stands
-- out from the window, and the ink that reads on both. The rail and its
-- captions. Skyview, the words, the empty places, a carried row and the
-- veil of a pressed button on it, and its clock. The grounds of code taken out and put in.
type Colors = rec
  window u64,
  chrome u64,
  well u64,
  browser u64,
  titlebar u64,
  text u64,
  soft u64,
  quiet u64,
  faint u64,
  prose u64,
  button u64,
  selected u64,
  path u64,
  hover u64,
  pressed u64,
  grip u64,
  rule u64,
  chromerule u64,
  outline u64,
  veil u64,
  accent u64,
  strong u64,
  accenttext u64,
  desktop u64,
  title u64,
  dimtitle u64,
  sky u64,
  skytext u64,
  skyfill u64,
  skyrow u64,
  skypressed u64,
  clock u64,
  highlight u64,
  removed u64,
  added u64

global colors Colors = derive (builtin ())

fn builtin -> Palette = Palette { window = 0xFFFFFF, text = 0x000000, accent = 0x3C3C3C, desktop = 0xDADFE2, title = 0x3E4549, sky = 0x8A9CA9, highlight = 0x00C8FF }

-- Shadows, and what dims Home behind a dialog, are black under any
-- palette.
const SHADOW u64 = 0x34CD000000000000

const SHADE u64 = 0x2E66000000000000

-- A weight given to tone is the color it makes in the built-in palette.
-- Words on the sky are the lighter of window and text, unless that one is
-- lost on it. They are white on the built-in sky, where black would have
-- more contrast. The clock lets the sky through where its words can still
-- be read.
fn derive p Palette -> Colors = {
  var c = Colors { }
  c.window = opaque p.window
  c.chrome = tone p 0xECECEC
  c.well = tone p 0xF2F2F2
  c.browser = tone p 0xF6F7F9
  c.titlebar = tone p 0xCBCBCB
  c.text = opaque p.text
  c.soft = tone p 0x414141
  c.quiet = tone p 0x676767
  c.faint = tone p 0x868686
  c.prose = clear c.text 0.8
  c.button = tone p 0xD9D9D9
  c.selected = tone p 0xC9C9C9
  c.path = tone p 0xDDDDDD
  c.hover = clear c.text 0.1
  c.rule = tone p 0xDDDDDD
  c.chromerule = tone p 0xC9C9C9
  c.outline = clear c.text 0.3
  c.veil = clear c.chrome 0.65625
  c.accent = opaque p.accent
  let onwindow = contrast c.window c.accent > contrast c.text c.accent
  c.strong = if onwindow then c.text else if contrast c.accent c.window < 1.6 then c.selected else c.accent
  c.accenttext = if onwindow then c.window else c.text
  c.desktop = opaque p.desktop
  c.title = opaque p.title
  c.pressed = clear (against c.desktop) 0.3
  c.grip = clear (against c.desktop) 0.2
  c.dimtitle = opaque (mix p.desktop p.title 0x9B9FA1)
  c.sky = opaque p.sky
  let lightwindow = light c.window
  let lighter = if luminance c.window > luminance c.text then c.window else c.text
  let darker = if lighter == c.window then c.text else c.window
  c.skytext = if contrast lighter c.sky >= 2 || contrast lighter c.sky > contrast darker c.sky then lighter else darker
  c.skyfill = clear c.skytext 0.2
  c.skyrow = clear c.skytext 0.15625
  c.skypressed = clear (against c.sky) 0.3
  let glass = mix p.window p.text 0xDFF3FF
  c.clock = if contrast c.text (opaque (mix glass p.sky 0x5E5E5E)) >= 3 then clear (opaque glass) 0.3687 else opaque glass
  c.highlight = opaque p.highlight
  c.removed = if lightwindow then tint c.window 0x3AA03AA03C00 else opaque (mix p.window 0xFF4040 0xC0C0C0)
  c.added = if lightwindow then tint c.window 0x3AD03BA039F0 else opaque (mix p.window 0x40FF60 0xC0C0C0)
  c
}

-- What shows over a color, black or white.
fn against color u64 -> u64 = if light color then 0x3C00000000000000 else 0x3C003C003C003C00

fn tone p Palette, weight u32 -> u64 = opaque (mix p.window p.text weight)

-- a over b, channel by channel: all of a where the weight's channel is
-- 255 and none where it is 0. The compositor blends encoded values too
-- (docs/scene.md), so this is also how a clear color looks over another.
fn mix a u32, b u32, weight u32 -> u32 = {
  var c = u32 0
  for i in 0..3 {
    let shift = u32 (8 * i)
    let w = weight >> shift & 255
    c = c | ((a >> shift & 255) * w + (b >> shift & 255) * (255 - w) + 127) / 255 << shift
  }
  c
}

-- An opaque color with each channel multiplied by the linear one of by.
fn tint color u64, by u64 -> u64 = {
  var c = u64 0x3C00 << 48
  for i in 0..3 {
    let shift = u64 (16 * i)
    c = c | std.ui.half (f32 (channel color i * channel by i)) << shift
  }
  c
}

fn clear color u64, alpha f32 -> u64 = color & 0xFFFFFFFFFFFF | std.ui.half alpha << 48
fn opaque rgb u32 -> u64 = u64 0x3C00 << 48 | linear (rgb & 255) << 32 | linear (rgb >> 8 & 255) << 16 | linear (rgb >> 16)

-- An 8-bit channel as linear light: the sRGB curve, whose power of 2.4
-- is a square times that square's fifth root. The square is at least
-- 0.008, so eight Newton steps from 1 are exact in binary16.
fn linear v u32 -> u64 = {
  let x = float v / 255
  if x <= 0.04045 then return std.ui.half (f32 (x / 12.92))
  let y = (x + 0.055) / 1.055
  let square = y * y
  var root = float 1
  for _ in 0..8 { root = (4 * root + square / (root * root * root * root)) / 5 }
  std.ui.half (f32 (square * root))
}

fn channel color u64, i int -> float = std.scene.store.unhalf (color >> u64 (16 * i) & 0xFFFF)
fn luminance color u64 -> float = 0.2290 * channel color 0 + 0.6917 * channel color 1 + 0.0793 * channel color 2

fn contrast a u64, b u64 -> float = {
  let x = luminance a + 0.05
  let y = luminance b + 0.05
  if x > y then x / y else y / x
}

-- At 0.18 a color has the same contrast with white as with black.
fn light color u64 -> bool = luminance color > 0.18

-- The kit draws an icon in white or black. Beside words in ink it is white
-- when they are lighter than the ground they are on. Words at a contrast
-- of 3 then have icons of at least that, a middle grey's too.
fn icon i std.ui.icons.Icon, ink u64 = sizedicon i ink (ground ink) std.ui.icons.SIZE

fn sizedicon i std.ui.icons.Icon, ink u64, under u64, size int = std.ui.sizedicon i (white ink under) size
fn white ink u64, under u64 -> bool = luminance ink > luminance under

-- Words are in the window's color only on an accent nearer the text's.
fn ground ink u64 -> u64 = if ink == colors.window then colors.text else colors.window

-- ---- Measures ----

const TOPBAR int = 34
const ROUND int = 4
const CARDROUND int = 0
const BUBBLEROUND int = 6
const CHIPROUND int = 4

-- Rows, icons, a level of indent and what parts an icon from its text.
const ROW int = 24

const ICON int = 16
const INDENT int = 24
const GAP int = 8

-- ---- Rows ----

-- A pressable row keyed k, 24 high, its content indent in from its left
-- and then what the block describes, which is given what happened to the
-- row. Strong when focused, and marked when on the path.
fn row k int, indent int, focused bool, onpath bool, body (fn std.ui.Press) -> std.ui.Press = {
  use std.ui
  ui.press k { row = true, w = ui.FILL, h = ROW, padx = 8, pady = 4, gap = GAP, across = ui.Center, radius = ROUND } { p =>
    if indent > 0 then ui.rect { w = indent }
    if focused then ui.paint colors.strong else if onpath then ui.paint colors.path
    body p
  }
}

-- Say after a field whether it has the keys. Its edge is described before
-- it, by what the last description kept, so a change describes it again.
fn keepkeyed kept ref bool = {
  if copy kept != std.ui.keyed () then {
    kept = std.ui.keyed ()
    std.ui.again ()
  }
}

-- Ink on a row or a button: on a focused one, what reads on the accent.
fn ink focused bool -> u64 = if focused then colors.accenttext else colors.text

-- The small dot that says a node or a thread has changes.
fn dot focused bool = icon std.ui.icons.Breadcrumb (ink focused)

-- An icon's place left empty: a chevron's, on a row without one.
fn blank = std.ui.rect { w = ICON, h = ICON }

-- The icon of an entry's kind.
fn kindicon kind data.EntryKind -> std.ui.icons.Icon = match kind {
  data.Namespace => std.ui.icons.Folder
  data.Program => std.ui.icons.Circle
  data.Function => std.ui.icons.Fn
  data.Persistent => std.ui.icons.Pill
  _ => std.ui.icons.Table1d
}

-- ---- Sections ----

-- A section's title and, when n >= 0, its count beside it in grey.
fn title s str, n int = {
  use std.ui
  ui.box { row = true, h = ROW, gap = GAP, across = ui.Center } {
    ui.title s colors.text
    if n >= 0 then ui.text (num "" n) colors.quiet
  }
}

-- A key and its value on a line, the value at keyw from the line's start.
fn kv key str, value str, keyw int, keycolor u64 = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = ROW, across = ui.Center } {
    ui.box { w = keyw } { ui.text key keycolor }
    ui.cut value colors.text ui.Start
  }
}

-- A region's content, which the block describes, padded from its edges,
-- its parts gap apart.
fn pane gap int, body (fn) = std.ui.box { w = std.ui.FILL, padx = 16, pady = 12, gap = gap } {
  body ()
}

-- ---- Controls ----

-- A link keyed k: text over a rule a unit high, its colour's. True when
-- clicked.
fn link k int, s str, color u64 -> bool = {
  let p = std.ui.press k { } {
    std.ui.text s color
    std.ui.rule color
  }
  p.clicked
}

fn button k int, s str, filled bool -> bool = (pushed k s filled).clicked

-- Primary and secondary actions share the same hit rectangle.
fn pushed k int, s str, filled bool -> std.ui.Press = std.ui.press k { row = true, h = ROW, padx = 8, across = std.ui.Center, color = (if filled then colors.accent else colors.button), radius = 6, hover = (if filled then colors.strong else colors.selected), pressed = (if filled then colors.strong else colors.titlebar) } {
  std.ui.label s (ink filled) 11 false
}

-- A bubble of the conversation, at most widest wide: a person's (mine)
-- at the right, in a button's color; an agent's at the left, in the
-- window's.
fn bubble s str, mine bool, widest int = {
  use std.ui
  ui.box { row = true, w = ui.FILL, along = (if mine then ui.End else ui.Start) } {
    ui.box { padx = 12, pady = 8, color = (if mine then colors.button else colors.window), radius = BUBBLEROUND } {
      ui.latin.paragraph s colors.text (max 1 (widest - 24)) (ui.latin.medium ())
    }
  }
}

-- A grey line centred across the box it is in.
fn note s str = {
  use std.ui
  ui.box { row = true, w = ui.FILL, along = ui.Center } { ui.text s colors.quiet }
}

-- How wide text s is in units (std.ui.wide), or in the weight of a
-- title (std.ui.widetitle), kept for the last four texts asked of at
-- most 256 bytes: the top bar asks the same names at every description,
-- and shaping them each time would cost.
type Wide = rec text buffer 256 byte, w int, title bool

global wides arr 4 Wide
global nextwide int

fn wide s str -> int = widein s false
fn widetitle s str -> int = widein s true

fn widein s str, title bool -> int = {
  for i in 0..4 {
    if wides[i].w > 0 && wides[i].title == title && data.same wides[i].text s then return wides[i].w
  }
  let w = if title then std.ui.widetitle s else std.ui.wide s
  if s.len > 256 then return w
  let k = nextwide
  nextwide = (nextwide + 1) % 4
  wides[k].text = buffer 256 byte
  data.addsummary (ref wides[k].text) s
  wides[k].w = w
  wides[k].title = title
  w
}

fn min a int, b int -> int = if a < b then a else b
fn max a int, b int -> int = if a > b then a else b

-- ---- Texts ----

-- s, then v in decimal.
fn num s str, v int -> buffer 64 byte = {
  var t = buffer 64 byte
  data.add (ref t) s
  var d = arr 20 byte
  var m = 20
  var x = if v < 0 then -v else v
  loop {
    m = m - 1
    d[m] = digit (x % 10)
    x = x / 10
    if x == 0 then break
  }
  if v < 0 then data.add (ref t) "-"
  data.add (ref t) d[m..20]
  t
}

-- A hash or an id as it is shown: its first six characters and "...".
fn short h str -> buffer 64 byte = {
  var t = buffer 64 byte
  data.add (ref t) h[0..min 6 h.len]
  if h.len > 6 then data.add (ref t) "..."
  t
}

-- A full name as it is shown, its parts parted by " / ".
fn path full str -> buffer 64 byte = {
  var t = buffer 64 byte
  for c in full { if c == 46 then data.add (ref t) " / " else if t.len < 64 then push t c }
  t
}

-- v in decimal, then s.
fn num2 v int, s str -> buffer 64 byte = {
  var t = num "" v
  data.add (ref t) s
  t
}

-- How much of a text fits without ending inside a character.
fn fit s str, most int -> int = {
  var end = min s.len most
  while end > 0 && end < s.len && s[end] & 192 == 128 { end = end - 1 }
  end
}

fn words s str -> buffer 64 byte = {
  var t = buffer 64 byte
  data.add (ref t) s
  t
}

-- ---- Hashes ----

-- The source service's hex hash in Home's base58 spelling.
fn sourcehash hex str -> buffer 64 byte = std.base58.encode (unhex hex)

-- A pasted base58 hash as the 64 hex digits the source service accepts.
-- Each leading zero byte must have its own leading '1'.
fn parsehash text str -> opt buffer 64 byte = {
  let bytes = if let value = std.base58.decode32 text then value else return None
  let digits = "0123456789abcdef"
  var hex = buffer 64 byte
  for b in bytes {
    push hex digits[int b / 16]
    push hex digits[int b % 16]
  }
  Some hex
}

-- Whether s is 64 hexadecimal digits in lower case, a hash as lang prints
-- one.
fn ishex s str -> bool = {
  if s.len != 64 then return false
  for c in s { if hexdigit c < 0 then return false }
  true
}

-- 64 hexadecimal digits as the 32 bytes they write.
fn unhex s str -> arr 32 byte = {
  var b = arr 32 byte
  for i in 0..32 { b[i] = byte (hexdigit s[2 * i] * 16 + hexdigit s[2 * i + 1]) }
  b
}

fn hexdigit c byte -> int = if c >= 48 && c <= 57 then int c - 48 else if c >= 97 && c <= 102 then int c - 87 else -1

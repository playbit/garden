-- sys.home.look: the pieces every region of Home is made of: its
-- colours and measures, a row, a section's title, a key and its value, a
-- link, a button, a chat bubble, and the texts they show built from the
-- tables' numbers and names.

const WHITE u64 = 0x3C003C003C003C00
const BLACK u64 = 0x3C00000000000000

-- Black at 40% opacity: grey text on any ground.
const GREY u64 = 0x3666000000000000

-- A row on the path to what is selected, and the rules.
const PATH u64 = 0x3C0039C939C939C9

const RULE u64 = 0x3C0039C939C939C9

-- The dark chrome (docs/home.md 2): the window's ground, which the top
-- bar, the sidebar and the thread panel are on, in white; the main area's
-- pages are white cards on it.
const CHROME u64 = 0x3C00000000000000

const ONCHROME u64 = 0x3C003C003C003C00

-- White at 40% opacity: grey text on the chrome.
const DIMCHROME u64 = 0x36663C003C003C00

-- A selected row on the chrome, and the thread menu's ground.
const SELCHROME u64 = 0x3C002DD02DD02DD0

-- White at 80% opacity: a thread of the menu that is not the current
-- one.
const FAINTCHROME u64 = 0x3A663C003C003C00

-- The line between the thread menu's threads and what is under them.
const MENURULE u64 = 0x3C001DBD1DBD1DBD

-- A person's bubble and the composer's box; an agent's bubble, its card
-- and the composer's chip.
const LIGHTGREY u64 = 0x3C00362F362F362F

const DARKGREY u64 = 0x3C00283D283D283D

-- The top bar's height.
const TOPBAR int = 40

-- The design's corners: a row's and a button's, a card's and a cell's
-- picture's, a bubble's and the composer's, and the composer's chip's.
const ROUND int = 3

const CARDROUND int = 6
const BUBBLEROUND int = 16
const CHIPROUND int = 12

-- Rows, icons, a level of indent and what parts an icon from its text.
const ROW int = 24

const ICON int = 16
const INDENT int = 24
const GAP int = 8

-- ---- Rows ----

-- A pressable row keyed k, 24 high, its content indent in from its left
-- and then what the block describes, which is given what happened to the
-- row. Black when focused, grey when on the path.
fn row k int, indent int, focused bool, onpath bool, body (fn std.ui.Press) -> std.ui.Press = {
  use std.ui
  ui.press k ui.Box { row = true, w = ui.FILL, h = ROW, padx = 8, pady = 4, gap = GAP, across = ui.Center, radius = ROUND } { p =>
    if indent > 0 then ui.rect ui.Box { w = indent }
    if focused then ui.paint BLACK else if onpath then ui.paint PATH
    body p
  }
}

-- Ink on a row: white on a focused one.
fn ink focused bool -> u64 = if focused then WHITE else BLACK

-- The small dot that says a node or a thread has changes.
fn dot focused bool = std.ui.icon std.ui.icons.Breadcrumb focused

-- An icon's place left empty: a chevron's, on a row without one.
fn blank = std.ui.rect std.ui.Box { w = ICON, h = ICON }

-- The icon of an entry's kind.
fn kindicon kind data.EntryKind -> std.ui.icons.Icon = if kind == data.Namespace then std.ui.icons.Folder else if kind == data.Program then std.ui.icons.Circle else if kind == data.Function then std.ui.icons.Fn else if kind == data.Persistent then std.ui.icons.Pill else std.ui.icons.Table1d

-- ---- Sections ----

-- A section's title and, when n >= 0, its count beside it in grey.
fn title s str, n int = {
  use std.ui
  ui.box ui.Box { row = true, h = ROW, gap = GAP, across = ui.Center } {
    ui.title s BLACK
    if n >= 0 then ui.text (num "" n) GREY
  }
}

-- A key and its value on a line, the value at keyw from the line's start.
fn kv key str, value str, keyw int, keycolor u64 = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, h = ROW, across = ui.Center } {
    ui.box ui.Box { w = keyw } { ui.text key keycolor }
    ui.cut value BLACK ui.Start
  }
}

-- A region's content, which the block describes, padded from its edges,
-- its parts gap apart.
fn pane gap int, body (fn) = std.ui.box std.ui.Box { w = std.ui.FILL, padx = 16, pady = 12, gap = gap } {
  body ()
}

-- ---- Controls ----

-- A link keyed k: text over a rule a unit high, its colour's. True when
-- clicked.
fn link k int, s str, color u64 -> bool = {
  use std.ui
  let p = ui.press k ui.Box { } {
    ui.text s color
    ui.rule color
  }
  p.clicked
}

-- A button keyed k: black with white text when filled, else white with a
-- black border a unit wide. True when clicked.
fn button k int, s str, filled bool -> bool = {
  use std.ui
  let p = ui.press k ui.Box { row = true, h = ROW, padx = 8, across = ui.Center, color = (if filled then BLACK else WHITE), radius = ROUND, border = 1, bordercolor = BLACK } {
    ui.text s (if filled then WHITE else BLACK)
  }
  p.clicked
}

-- A button on the chrome keyed k, 24 high: white with black text when
-- filled, else a white border a unit wide around white text. True when
-- clicked.
fn darkbutton k int, s str, filled bool -> bool = {
  use std.ui
  let p = ui.press k ui.Box { row = true, h = ROW, padx = 8, across = ui.Center, color = (if filled then WHITE else DARKGREY), radius = ROUND, border = 1, bordercolor = WHITE } {
    ui.text s (if filled then BLACK else WHITE)
  }
  p.clicked
}

-- A bubble of the conversation, at most widest wide: a person's (mine)
-- at the right, light grey with black text; an agent's at the left, dark
-- grey with white text.
fn bubble s str, mine bool, widest int = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, along = (if mine then ui.End else ui.Start) } {
    ui.box ui.Box { padx = 12, pady = 8, color = (if mine then LIGHTGREY else DARKGREY), radius = BUBBLEROUND } {
      ui.latin.paragraph s (if mine then BLACK else WHITE) (max 1 (widest - 24)) panel.coord
    }
  }
}

-- A grey line centred across the box it is in.
fn note s str = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, along = ui.Center } { ui.text s GREY }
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
  if text.len < 32 || text.len > 44 then return None
  var zeros = 0
  while zeros < text.len && text[zeros] == std.base58.ALPHABET[0] { zeros = zeros + 1 }
  if zeros > 32 then return None
  var bytes = arr 32 byte
  for c in text[zeros..text.len] {
    var carry = 0
    while carry < std.base58.ALPHABET.len && std.base58.ALPHABET[carry] != c { carry = carry + 1 }
    if carry == std.base58.ALPHABET.len then return None
    for i in 0..32 - zeros {
      let k = 31 - i
      let v = int bytes[k] * 58 + carry
      bytes[k] = byte (v % 256)
      carry = v / 256
    }
    if carry != 0 then return None
  }
  if zeros < 32 && bytes[zeros] == 0 then return None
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

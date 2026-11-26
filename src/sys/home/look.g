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

-- A person's bubble and the composer's box; an agent's bubble, its card
-- and the composer's chip.
const LIGHTGREY u64 = 0x3C00362F362F362F

const DARKGREY u64 = 0x3C00283D283D283D

-- The top bar's height.
const TOPBAR int = 40

-- Rows, icons, a level of indent and what parts an icon from its text.
const ROW int = 24

const ICON int = 16
const INDENT int = 24
const GAP int = 8

-- ---- Rows ----

-- A pressable row keyed k, 24 high, its content indent in from its left:
-- open, the caller closes it. Black when focused, grey when on the path.
fn row k int, indent int, focused bool, onpath bool -> std.ui.Press = {
  let p = std.ui.press k std.ui.Box { row = true, w = std.ui.FILL, h = ROW, padx = 8, pady = 4, gap = GAP, across = std.ui.Center }
  if indent > 0 then std.ui.box std.ui.Box { w = indent }
  if focused then std.ui.paint BLACK else if onpath then std.ui.paint PATH
  p
}

-- Ink on a row: white on a focused one.
fn ink focused bool -> u64 = if focused then WHITE else BLACK

-- The small dot that says a node or a thread has changes.
fn dot focused bool = std.ui.icon std.ui.icons.Breadcrumb focused

-- An icon's place left empty: a chevron's, on a row without one.
fn blank = std.ui.box std.ui.Box { w = ICON, h = ICON }

-- The icon of an entry's kind.
fn kindicon kind data.EntryKind -> std.ui.icons.Icon = if kind == data.Namespace then std.ui.icons.Folder else if kind == data.Program then std.ui.icons.Circle else if kind == data.Function then std.ui.icons.Fn else if kind == data.Persistent then std.ui.icons.Pill else std.ui.icons.Table1d

-- ---- Sections ----

-- A section's title and, when n >= 0, its count beside it in grey.
fn title s str, n int = {
  std.ui.open std.ui.Box { row = true, h = ROW, gap = GAP, across = std.ui.Center }
  std.ui.text s BLACK
  if n >= 0 then std.ui.text (num "" n) GREY
  std.ui.close ()
}

-- A key and its value on a line, the value at keyw from the line's start.
fn kv key str, value str, keyw int, keycolor u64 = {
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = ROW, across = std.ui.Center }
  std.ui.open std.ui.Box { w = keyw }
  std.ui.text key keycolor
  std.ui.close ()
  std.ui.cut value BLACK std.ui.Start
  std.ui.close ()
}

-- A region's content, open, padded from its edges, its parts gap apart.
fn pane gap int = std.ui.open std.ui.Box { w = std.ui.FILL, padx = 16, pady = 12, gap = gap }

-- ---- Controls ----

-- A link keyed k: text over a rule a unit high, its colour's. True when
-- clicked.
fn link k int, s str, color u64 -> bool = {
  let p = std.ui.press k std.ui.Box { }
  std.ui.text s color
  std.ui.rule color
  std.ui.close ()
  p.clicked
}

-- A button keyed k: black with white text when filled, else white with a
-- black border a unit wide. True when clicked.
fn button k int, s str, filled bool -> bool = {
  let p = std.ui.press k std.ui.Box { h = ROW, pad = 1, color = BLACK }
  std.ui.open std.ui.Box { row = true, h = std.ui.FILL, padx = 7, across = std.ui.Center, color = (if filled then BLACK else WHITE) }
  std.ui.text s (if filled then WHITE else BLACK)
  std.ui.close ()
  std.ui.close ()
  p.clicked
}

-- A button on the chrome keyed k, 24 high: white with black text when
-- filled, else a white border a unit wide around white text. True when
-- clicked.
fn darkbutton k int, s str, filled bool -> bool = {
  let p = std.ui.press k std.ui.Box { h = ROW, pad = 1, color = WHITE }
  std.ui.open std.ui.Box { row = true, h = std.ui.FILL, padx = 7, across = std.ui.Center, color = (if filled then WHITE else DARKGREY) }
  std.ui.text s (if filled then BLACK else WHITE)
  std.ui.close ()
  std.ui.close ()
  p.clicked
}

-- A bubble of the conversation, at most widest wide: a person's (mine)
-- at the right, light grey with black text; an agent's at the left, dark
-- grey with white text.
fn bubble s str, mine bool, widest int = {
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, along = (if mine then std.ui.End else std.ui.Start) }
  var longest = 0
  var line = 0
  for c in s {
    if c == 10 then line = 0 else if c < 128 || c >= 192 then line = line + 1
    longest = max longest line
  }
  std.ui.open std.ui.Box { w = min widest (longest * std.text.departure.CELLW + 24), padx = 12, pady = 8, color = (if mine then LIGHTGREY else DARKGREY) }
  std.ui.para s (if mine then BLACK else WHITE)
  std.ui.close ()
  std.ui.close ()
}

-- A grey line centred across the open box.
fn note s str = {
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, along = std.ui.Center }
  std.ui.text s GREY
  std.ui.close ()
}

-- The cells s takes when drawn: the kit draws a character of several
-- bytes in one cell, so the bytes that go on in a character, 128 to 191,
-- are not counted (bubble counts a line the same way).
fn cells s str -> int = {
  var n = 0
  for c in s { if c < 128 || c >= 192 then n = n + 1 }
  n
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

-- Bytes in base58 (docs/home.md 2), how Home shows every hash and id: a
-- leading zero byte is a "1", and the rest the number the bytes make, the
-- first the most significant, in digits of 58 from ALPHABET, by long
-- division over the bytes, since the language has no big integers. At
-- most 46 bytes, which a hash's 32 are. 32 zero bytes are 32 "1"s; the
-- bytes 0x00 0x01 are "12"; "hello world"'s 11 bytes are "StV1DL6CwTryKyV".
fn base58 b str -> buffer 64 byte = {
  var digits = arr 64 byte
  var n = 0
  var zeros = 0
  while zeros < b.len && b[zeros] == 0 { zeros = zeros + 1 }
  for i in zeros..b.len {
    var carry = int b[i]
    for j in 0..n {
      carry = carry + int digits[j] * 256
      digits[j] = byte (carry % 58)
      carry = carry / 58
    }
    while carry > 0 && n < 64 {
      digits[n] = byte (carry % 58)
      n = n + 1
      carry = carry / 58
    }
  }
  var t = buffer 64 byte
  for i in 0..zeros { if t.len < 64 then push t 49 }
  var k = n - 1
  while k >= 0 {
    if t.len < 64 then push t ALPHABET[int digits[k]]
    k = k - 1
  }
  t
}

const ALPHABET str = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

-- The source service's hex hash in Home's base58 spelling.
fn sourcehash hex str -> buffer 64 byte = base58 (unhex hex)

-- A pasted base58 hash as the 64 hex digits the source service accepts.
-- Each leading zero byte must have its own leading '1'.
fn parsehash text str -> opt buffer 64 byte = {
  if text.len < 32 || text.len > 44 then return None
  var zeros = 0
  while zeros < text.len && text[zeros] == ALPHABET[0] { zeros = zeros + 1 }
  if zeros > 32 then return None
  var bytes = arr 32 byte
  for c in text[zeros..text.len] {
    var carry = 0
    while carry < ALPHABET.len && ALPHABET[carry] != c { carry = carry + 1 }
    if carry == ALPHABET.len then return None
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

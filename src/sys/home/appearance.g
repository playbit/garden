-- Home's colors as a person's document: a text file with any of the
-- seven colors of a palette, each in Display P3. One not given is the
-- built-in one.
--
--     # Evening
--     window = #1E1E1E
--     text = #F0F0F0
--
-- A desktop has a file of its own, which it draws itself with. Themes are
-- other files, in a folder, that no desktop follows. Using one copies its
-- colors into the desktop's file (docs/home.md, "The Appearance
-- document").
const COLORS int = 7

const EVERY u32 = 127
const FOLDER str = "Appearances"
const OWN str = "Settings/Appearance"

fn key i int -> str = match i {
  0 => "window"
  1 => "text"
  2 => "accent"
  3 => "desktop"
  4 => "title"
  5 => "sky"
  _ => "highlight"
}

fn color p look.Palette, i int -> u32 = match i {
  0 => p.window
  1 => p.text
  2 => p.accent
  3 => p.desktop
  4 => p.title
  5 => p.sky
  _ => p.highlight
}

fn setcolor p ref look.Palette, i int, rgb u32 = match i {
  0 => p.window = rgb
  1 => p.text = rgb
  2 => p.accent = rgb
  3 => p.desktop = rgb
  4 => p.title = rgb
  5 => p.sky = rgb
  _ => p.highlight = rgb
}

fn same a look.Palette, b look.Palette -> bool = {
  for i in 0..COLORS { if color a i != color b i then return false }
  true
}

-- ---- The text ----

type Problem = enum#u32 Fine#0 | Unknown#1 | Number#2 | Repeated#3 | Text#4 | Both#5

-- Each value's place in the text, 0 for a color not given. No value can
-- be at 0, where its name is.
type Parsed = rec
  problem Problem,
  line int,
  palette look.Palette,
  places arr COLORS int

fn parse text str -> Parsed = {
  var found = Parsed { palette = look.builtin () }
  var line = 0
  var next = 0
  while next < text.len {
    line = line + 1
    var a = next
    var b = next
    while b < text.len && text[b] != 10 { b = b + 1 }
    next = b + 1
    while a < b && clock.space text[a] { a = a + 1 }
    while b > a && clock.space text[b - 1] { b = b - 1 }
    if a == b || text[a] == 35 then continue
    found.line = line
    var end = a
    while end < b && !clock.space text[end] && text[end] != 61 { end = end + 1 }
    var which = 0
    while which < COLORS && !data.same text[a..end] (key which) { which = which + 1 }
    a = end
    while a < b && clock.space text[a] { a = a + 1 }
    if which == COLORS || a == b || text[a] != 61 then {
      found.problem = Unknown
      return found
    }
    a = a + 1
    while a < b && clock.space text[a] { a = a + 1 }
    let value = if a < b && text[a] == 35 then number text[a..b] else -1
    if value < 0 || found.places[which] != 0 then {
      found.problem = if value < 0 then Number else Repeated
      return found
    }
    setcolor (ref found.palette) which (u32 value)
    found.places[which] = a
  }
  found
}

-- Six hexadecimal digits, after a # or not, and -1 for anything else.
fn number s str -> int = {
  let from_digit = if s.len > 0 && s[0] == 35 then 1 else 0
  if s.len != from_digit + 6 then return -1
  var n = 0
  for c in s[from_digit..s.len] {
    let v = look.hexdigit (if c >= 65 && c <= 70 then c + 32 else c)
    if v < 0 then return -1
    n = n * 16 + v
  }
  n
}

fn hex rgb u32 -> buffer 8 byte = {
  let digits = "0123456789ABCDEF"
  var s = buffer 8 byte
  push s 35
  for i in 0..6 { push s digits[int (rgb >> u32 (20 - 4 * i) & 15)] }
  s
}

-- Write the marked colors into a text, over the old values or at its end,
-- and keep every other byte. A text that cannot be read gives way to a
-- whole new one. Nothing comes back when there is no room.
fn compose old str, p look.Palette, marked u32 -> buffer document.LIMIT byte = {
  var out = buffer document.LIMIT byte
  let was = parse old
  if was.problem == Fine then { for c in old { push out c } }
  for i in 0..COLORS {
    if marked >> u32 i & 1 == 0 then continue
    let value = hex (color p i)
    if was.problem == Fine && was.places[i] != 0 then {
      for k in 0..value.len { out[was.places[i] + k] = value[k] }
      continue
    }
    if out.len + (key i).len + 12 > document.LIMIT then return buffer document.LIMIT byte
    if out.len > 0 && out[out.len - 1] != 10 then push out 10
    for c in key i { push out c }
    for c in " = " { push out c }
    for c in value { push out c }
    push out 10
  }
  out
}

-- ---- What the page works on ----

-- The desktop's own document, or the theme that is open. The palette is
-- what the file says, or what the desktop wears while its own file says
-- nothing usable. A draft is only the colors that were changed, so the
-- others follow the file. A whole palette is one to save in full, as a
-- theme or a pasted one is, however many of its colors differ.
type Sheet = rec
  link document.Link,
  palette look.Palette,
  problem Problem,
  line int,
  draft look.Palette,
  changed u32,
  whole bool

const OURS int = 0
const THEME int = 1

global sheets arr 2 Sheet

-- What the page shows. The built-in palette is no file.
type Subject = enum#u32 Desktop#0 | Theme#1 | Builtin#2

global subject Subject

-- What the open theme is called, and whether a new one's colors were an
-- unsaved draft of the desktop's.
global name buffer 48 byte

global moved bool

-- The theme's program runs while its page is on screen or has unsaved
-- colors, since it takes a filesystem session to follow the file.
global running opt task bool

global shown bool

-- The last colors this desktop could use, which Home is drawn with.
global worn look.Palette

-- Until a document has been read there are only the built-in colors.
fn reset = {
  worn = look.builtin ()
  for i in 0..2 { sheets[i].palette = worn }
}

fn begin root std.fs.Root = {
  let l = ref sheets[OURS].link
  l.child = spawn prog document.main "appearance" (document.begin l root "")
}

fn follow start document.Start -> bool = {
  if let worker = spawn prog document.main "theme" start then {
    let _ = await worker
    return true
  }
  false
}

-- After each description of Home.
fn tend = {
  let s = ref sheets[THEME]
  let wanted = shown || s.changed != 0 || s.link.saving
  if wanted then {
    if running then return
    if let root = document.lend (ref document.volume) then running = Some (spawn coro follow (document.begin (ref s.link) root FOLDER))
    return
  }
  if running then { } else return
  running = None
  s.link = document.Link { }
}

fn sheet -> ref Sheet = ref sheets[if subject == Theme then THEME else OURS]
fn viewed -> look.Palette = if subject == Builtin then look.builtin () else tried (sheet ())

fn tried s ref Sheet -> look.Palette = {
  var p = s.palette
  for i in 0..COLORS { if s.changed >> u32 i & 1 != 0 then setcolor (ref p) i (color s.draft i) }
  p
}

-- Text and window titles have to be told from what they are on before a
-- desktop takes the colors, or the page to change them back is lost.
fn legible p look.Palette -> bool = look.contrast (look.opaque p.text) (look.opaque p.window) >= 3 && look.contrast (look.opaque p.title) (look.opaque p.desktop) >= 2

-- A color put back is no longer a change. In a whole palette it still is,
-- since a document can leave out a color that is the built-in one today.
-- News of a conflict stays: it can come in the middle of this press.
fn change i int, rgb u32 = {
  if subject == Builtin then return
  let s = sheet ()
  if s.link.busy || !document.available (ref s.link) then return
  if s.changed == 0 then {
    s.link.base = s.link.now.edition
    s.whole = false
  }
  setcolor (ref s.draft) i rgb
  let bit = u32 1 << u32 i
  s.changed = if color s.palette i == rgb && !s.whole then s.changed & (0xFFFFFFFF ^ bit) else s.changed | bit
  if s.changed == 0 || s.link.failure != std.fs.Conflict then s.link.failure = std.fs.Ok
  std.ui.again ()
}

fn discard = {
  let s = sheet ()
  s.changed = 0
  s.link.failure = std.fs.Ok
  if subject == Theme then {
    moved = false
    if s.link.now.file.file == 0 then subject = Desktop
  }
  std.ui.again ()
}

-- Whether a desktop wears colors no document holds, since a new one could
-- not be made. Saving names them all.
fn loose s ref Sheet -> bool = s.link.now.status == std.fs.Ok && s.link.now.file.file == 0 && !same s.palette (look.builtin ())

-- A conflict keeps the draft. Saving again after it puts just the changed
-- colors into the text shown now. The text of a document that could not be
-- made is kept for its notes and can name colors that were changed back, so
-- saving over that names every color.
fn save = {
  let s = sheet ()
  if s.link.busy then return
  if s.link.failure == std.fs.Conflict || s.link.now.file.file == 0 then s.link.base = s.link.now.edition
  if loose s || s.link.now.file.file == 0 && s.link.now.text.len > 0 then return renew document.Save
  if s.problem == Fine then write s document.Save s.changed else {
    s.link.failure = std.fs.Conflict
    std.ui.again ()
  }
}

-- Write a whole new document over whatever this one says now, or beside
-- it when it is out of reach.
fn renew what document.Kind = {
  let s = sheet ()
  if s.link.busy then return
  s.draft = tried s
  s.changed = EVERY
  s.whole = true
  s.link.base = s.link.now.edition
  write s what EVERY
}

fn write s ref Sheet, what document.Kind, marked u32 = {
  let whole = marked == EVERY && (what == document.Create || s.problem != Fine)
  let text = compose (if whole then "" else s.link.now.text) s.draft marked
  put s what text
}

fn put s ref Sheet, what document.Kind, text str = {
  std.ui.again ()
  if text.len == 0 then {
    s.link.failure = std.fs.Full
    return
  }
  var path = buffer 64 byte
  if subject == Theme then {
    for c in FOLDER { push path c }
    push path 47
    for c in name { push path c }
  } else for c in OWN {
    push path c
  }
  document.save (ref s.link) what path text
}

-- Copy the colors shown into the desktop's own document. Its page takes
-- over when that document needs a decision first.
fn use_shown = {
  let p = viewed ()
  let s = ref sheets[OURS]
  if s.link.busy || s.changed != 0 || !legible p then return
  let from_page = subject
  subject = Desktop
  s.draft = p
  s.changed = EVERY
  s.whole = true
  s.link.base = s.link.now.edition
  s.link.failure = std.fs.Ok
  std.ui.again ()
  if s.link.now.status != std.fs.Ok || s.problem != Fine then return
  write s document.Save EVERY
  if s.link.busy then subject = from_page
}

-- One theme is open at a time, and its unsaved colors are never dropped.
fn copies -> bool = {
  let t = ref sheets[THEME]
  !t.link.busy && document.available (ref t.link) && (t.changed == 0 || subject == Theme)
}

-- Make a new theme of the colors shown, notes and all. The desktop's own
-- unsaved changes go with it.
fn duplicate = {
  let t = ref sheets[THEME]
  if !copies () then return
  let text = whole ()
  moved = subject == Desktop
  t.draft = viewed ()
  t.changed = EVERY
  t.whole = true
  subject = Theme
  put t document.Create text
}

-- The colors shown as a document of their own, with the notes of the one
-- they are from while there is room for them. Every color is named, so they
-- stay when Home's change.
fn whole -> buffer document.LIMIT byte = {
  let s = sheet ()
  let noted = compose (if subject == Builtin || s.problem != Fine then "" else s.link.now.text) (viewed ()) EVERY
  if noted.len > 0 then noted else compose "" (viewed ()) EVERY
}

-- Try the colors of a document someone sent, unless it names none or
-- there is something wrong with it. All of them are saved, as with a theme.
fn take text str -> Problem, int = {
  let p = parse text
  var named = 0
  for at_byte in p.places { named = named + at_byte }
  if p.problem != Fine || named == 0 then return (if named == 0 && p.problem == Fine then Unknown else p.problem), look.max 1 p.line
  for i in 0..COLORS { change i (color p.palette i) }
  let s = sheet ()
  if subject != Builtin && s.changed != 0 then {
    s.changed = EVERY
    s.whole = true
  }
  Fine, 0
}

-- A theme with unsaved colors stays open and is shown instead. Another
-- one has no colors to show until it has been read.
fn open file int, called str = {
  let t = ref sheets[THEME]
  if t.link.busy then return
  subject = Theme
  std.ui.again ()
  if t.changed != 0 then return
  trim name
  for c in called { push name c }
  if t.link.now.file.file == file then return
  t.problem = Fine
  t.palette = look.builtin ()
  document.open (ref t.link) file
}

fn answered i int, message opt document.State = {
  let s = ref sheets[i]
  let saved = document.answered (ref s.link) message
  if saved && s.link.failure == std.fs.Ok then {
    s.changed = 0
    if i == THEME && moved then {
      let ours = ref sheets[OURS]
      for c in 0..COLORS {
        if color ours.draft c == color s.draft c then ours.changed = ours.changed & (0xFFFFFFFF ^ u32 1 << u32 c)
      }
      ours.whole = false
      if ours.changed == 0 then ours.link.failure = std.fs.Ok
      moved = false
    }
  }
  if saved && s.link.failure != std.fs.Ok then subject = if i == OURS then Desktop else Theme
  adopt i
}

-- A desktop keeps the colors it has when its document cannot be used, and
-- when a new one could not be made. Colors too close to read are shown on
-- the page to be mended, and not worn. A theme that was never made has none,
-- so its draft is told from the built-in colors. While a read is asked
-- for, what comes before its answer can be about the file shown before.
fn adopt i int = {
  let s = ref sheets[i]
  if s.link.busy && !s.link.saving then return
  let now = ref s.link.now
  s.problem = Fine
  if i == OURS then s.palette = worn
  if now.status != std.fs.Ok then return
  if now.file.file == 0 then {
    if i == THEME then s.palette = look.builtin ()
    return
  }
  if now.readable != std.fs.Ok then {
    s.problem = if now.readable == std.fs.Conflict then Both else Text
    return
  }
  let p = parse now.text
  s.problem = p.problem
  s.line = p.line
  if s.problem != Fine then return
  s.palette = p.palette
  if i == OURS && legible s.palette then wear s.palette
}

-- What the kit puts behind selected text, on a light window or a dark
-- one. Words that are too close to that blue get the color of a chosen
-- row, which is made from the window's.
const LIGHTBLUE u64 = 0x3C003B0039003500

const DARKBLUE u64 = 0x3C00380034002C00

fn wear p look.Palette = {
  worn = p
  look.colors = look.derive p
  let blue = if look.light look.colors.window then LIGHTBLUE else DARKBLUE
  std.ui.latin.selected = if look.contrast look.colors.text blue >= 3 then blue else look.colors.selected
  std.ui.again ()
}

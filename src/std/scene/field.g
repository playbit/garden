-- std.scene.field: the text fields of a display's scenes (cell/scene.h,
-- "Fields"). A field's bytes, its selection, its rows and its undo steps
-- are here, in the cell of whoever owns the display, so that a key is
-- applied and drawn without a turn of the program whose field it is.
--
-- A field is an entry of fields, FIELDS a scene from k * FIELDS. Its
-- text is UTF-8 in text from e * TEXT, at most TEXT bytes, and at most
-- the limit its node says. A multi-line field's text has line feeds
-- and wraps at the field's width; a single-line field's has none.
--
--     make k id                 scene k's node id is a field: its entry
--     style e ...               the node's numbers, laid out anew if the width is another
--     key e code mods time      a key, applied: what the host has to do about it
--     press e x y clicks shift  a press at a place of the field, then drag e x y
--     tab e back                the scene's next field that shows, for the keys
--     paste e s time            the person's text in place of the selection
--     set e lo hi s             a program's edit: bytes lo..hi become s; amend, the same against an earlier revision
--     shows, rowrun, selected   what a draw needs of it: the rows that show, a row's glyphs, the selection's part of a row
--
-- A position is a byte offset on a grapheme's edge. The selection is an
-- anchor and a head, the caret where they are equal. A row is what one
-- line of the field shows: rows partition the text but for the line
-- feed or the space a row ended at.
--
-- The keys, the selection's shape and the timings are those of
-- Archipelago's text editor, worked out there.

-- A scene's fields at most, a field's bytes, and its rows.
const FIELDS int = 8

const TEXT int = 65536
const ROWS int = 4096

-- A field's flags (cell/scene.h): MULTI wraps and takes line feeds,
-- ENTER makes Enter a submit in a MULTI field where it is a line feed
-- else, SECRET shows a dot a grapheme, TAKE empties the field at a
-- submit.
const MULTI u32 = 1

const ENTER u32 = 2
const SECRET u32 = 4
const TAKE u32 = 8

-- What a key or an edit came to, for the host: nothing of the field's
-- (the key is its program's), handled with nothing changed that is
-- drawn, the text or the selection changed, or one of the things a
-- program does: a submit, a copy of the selection, a cut (the copy,
-- then the host deletes), a paste.
const PASS int = 0

const QUIET int = 1
const CHANGED int = 2
const SUBMIT int = 3
const COPY int = 4
const CUT int = 5
const PASTE int = 6

-- A row: the bytes start..end of the text. The next row starts at end,
-- or one after it when this row ended at a line feed or at the space it
-- was wrapped at.
type Row = rec start u32, end u32

-- A field. len bytes of text; the selection from anchor to head;
-- upstream when the head is at the end of a row that was wrapped inside
-- a word and belongs to that row and not the next; goal, the x of the
-- moves up and down in font units, -1 for none. limit is the most bytes
-- it takes. coord is the weight's coordinate, em64 the em in 64ths of a
-- unit, line a row's height in units, room the width rows wrap at in
-- 64ths of a unit and high the height it shows, padx and pady how far
-- in from the node's box that room is, in units. rows of them at
-- e * ROWS. scrollx in 64ths and scrolly in units are how far its text
-- is moved left and up to show the head. revision counts its edits.
-- saidkeys, saidfull and saidrows are what its program was last told
-- of it by whoever tells: whether it had the keys, whether it had text,
-- and its rows; asked, that a submit of it waits for the text its
-- program is being told to end. shown is the last frame that had some
-- of it in view, by the count of frames (frame), and order where it
-- was among that frame's rows: what Tab goes by. born is which field
-- it is of all that were ever made (births), since an entry is another
-- field's once this one is gone: what a held key goes by.
type Field = rec
  used bool,
  node u32,
  flags u32,
  len int,
  anchor int,
  head int,
  upstream bool,
  goal int,
  limit int,
  coord int,
  em64 int,
  line int,
  room int,
  high int,
  padx int,
  pady int,
  rows int,
  scrollx int,
  scrolly int,
  revision u32,
  saidkeys bool,
  saidfull bool,
  saidrows int,
  asked bool,
  color bool,
  shown u64,
  order int,
  born u32

global fields arr 56 Field = arr 56 Field

-- How many fields were made, the last one's born. Never 0 for a field.
global births u32 = 0

global text arr 3670016 byte = arr 3670016 byte
global rows arr 229376 Row = arr 229376 Row

-- What an edit's paragraphs become before the edit is made, and their
-- rows, from the paragraphs' start. Both are erased once the rows are
-- made: a field's text is nowhere but in the field and in the steps
-- that undo it.
global scratch arr 65536 byte = arr 65536 byte

global fresh arr 4096 Row = arr 4096 Row

fn least a int, b int -> int = if a < b then a else b
fn most a int, b int -> int = if a > b then a else b

-- Whether a field may be another than its program was told: its text,
-- its rows, or who has the keys changed. Who tells the programs reads
-- it, and says what was told in each field's said numbers.
global owed bool = false

-- Scene k's field of node id, -1 for none.
fn of k int, id u32 -> int = {
  for j in 0..FIELDS {
    if fields[k * FIELDS + j].used && fields[k * FIELDS + j].node == id then return k * FIELDS + j
  }
  -1
}

-- Scene k's node id is a field: its entry, the one it has or a new one
-- with no text, -1 when the scene has FIELDS already.
fn make k int, id u32 -> int = {
  let had = of k id
  if had >= 0 then return had
  for j in 0..FIELDS {
    let e = k * FIELDS + j
    if !fields[e].used then {
      births = births + 1
      fields[e] = Field { used = true, node = id, goal = -1, limit = TEXT, rows = 1, saidrows = 1, born = births }
      rows[e * ROWS] = Row { 0, 0 }
      return e
    }
  }
  -1
}

-- Field e is no more, and its text is erased: it may have been a
-- secret.
fn drop e int = {
  if undoof == e then {
    forget ()
    undoof = -1
  }
  if dragof == e then dragging = 0
  erasebytes text[e * TEXT..e * TEXT + fields[e].len]
  if chosen[e / FIELDS] == e + 1 then {
    chosen[e / FIELDS] = 0
    owed = true
  }
  fields[e] = Field { }
}

-- Scene k's fields are no more: its program went.
fn clear k int = {
  for j in 0..FIELDS { if fields[k * FIELDS + j].used then drop (k * FIELDS + j) }
}

-- ---- Positions ----

-- Where the paragraph that holds position i of field e starts and ends:
-- after the line feed before i, and at the one at or after it.
fn parastart e int, i int -> int = {
  var p = i
  while p > 0 && text[e * TEXT + p - 1] != 10 { p = p - 1 }
  p
}

fn paraend e int, i int -> int = {
  var p = i
  while p < fields[e].len && text[e * TEXT + p] != 10 { p = p + 1 }
  p
}

-- The position a grapheme after i, and the one a grapheme before it.
-- A grapheme ends at a line feed (std.text.nextstop), so the one after
-- is found without the paragraph's end; the one before is found from
-- the nearest edge before i that is one whatever is before it
-- (std.text.prevstop): a code point or two back in text of letters,
-- and as far as a grapheme or a run of regional indicators is long.
-- The bytes either steps over are work over the text (work): a
-- grapheme is as long as its marks are many.
fn nextat e int, i int -> int = {
  if i >= fields[e].len then return fields[e].len
  let n = if text[e * TEXT + i] == 10 then 1 else std.text.nextstop text[e * TEXT + i..e * TEXT + fields[e].len] 0
  work = work + n
  i + n
}

fn prevat e int, i int -> int = {
  if i <= 0 then return 0
  if text[e * TEXT + i - 1] == 10 then return i - 1
  let p, began = std.text.prevstop text[e * TEXT..e * TEXT + i] i
  work = work + (i - began)
  p
}

-- Whether the code point at byte b of field e, n bytes of it, is part
-- of a word: a letter, a digit or the low line of ASCII, and any code
-- point from U+00C0 on that is not a space, a punctuation mark of the
-- general or the CJK block, or a pictograph. An approximation of UAX
-- #29's words with an alphanumeric, which std.text has no table for.
fn wordy cp u32 -> bool = {
  if cp < 128 then return cp >= 48 && cp <= 57 || cp >= 65 && cp <= 90 || cp >= 97 && cp <= 122 || cp == 95
  if cp < 0xC0 || cp == 0xD7 || cp == 0xF7 then return false
  if cp >= 0x2000 && cp <= 0x206F || cp >= 0x3000 && cp <= 0x303F || cp == 0xFEFF then return false
  std.text.unicode.properties cp & std.text.unicode.PICTOGRAPH == 0
}

-- Whether the grapheme at position i of field e is of a word: wordy, or
-- an apostrophe or a full stop with a wordy code point on both sides.
-- before is where the grapheme before it starts, -1 for none and -2
-- for not known, which is then found: a walk says it, so that a row of
-- full stops is not a walk of the row for each.
fn inword e int, i int, before int -> bool = {
  let f = ref fields[e]
  if i < 0 || i >= f.len then return false
  let cp, n = std.text.codepoint text[e * TEXT..e * TEXT + f.len] i
  if wordy cp then return true
  if cp != 39 && cp != 46 && cp != 0x2019 then return false
  if i == 0 || i + n >= f.len || before == -1 then return false
  let after, _ = std.text.codepoint text[e * TEXT..e * TEXT + f.len] (i + n)
  let b = if before >= 0 then before else prevat e i
  let last, _ = std.text.codepoint text[e * TEXT..e * TEXT + f.len] b
  wordy after && wordy last
}

-- The end of the word that ends first after i, the text's end for none:
-- what is between is passed over. A secret field's text is one word,
-- so that no move says where its words are.
fn wordend e int, i int -> int = {
  if fields[e].flags & SECRET != 0 then return fields[e].len
  var p = i
  var before = -2
  while p < fields[e].len && !inword e p before {
    before = p
    p = nextat e p
  }
  while p < fields[e].len && inword e p before {
    before = p
    p = nextat e p
  }
  p
}

-- The start of the last word that starts at p0 or after it and before
-- stop in field e, p0 being a paragraph's start, -1 for none; and,
-- when on is asked, where that word ends, the paragraph's end at most.
-- One walk of the paragraph forward: the grapheme before a position is
-- found from the paragraph's start, so a walk back would be a walk of
-- the paragraph for each of its steps.
fn lastword e int, p0 int, stop int, on bool -> int, int = {
  let f = ref fields[e]
  var q = p0
  var before = -1
  var was = false
  var start = -1
  while q < f.len && text[e * TEXT + q] != 10 && (q < stop || on && was) {
    let w = inword e q before
    if w && !was && q < stop then start = q
    was = w
    if q >= stop && !w then return start, q
    before = q
    q = nextat e q
  }
  start, q
}

-- The start of the word that starts last before i, 0 for none.
fn wordstart e int, i int -> int = {
  if fields[e].flags & SECRET != 0 then return 0
  var stop = i
  while stop > 0 {
    let p0 = parastart e stop
    let a, _ = lastword e p0 stop false
    if a >= 0 then return a
    if p0 == 0 then return 0
    stop = p0 - 1
  }
  0
}

-- The word position i of field e is in, or after: its start and its
-- end; where i is in none, the one grapheme at i.
fn wordat e int, i int -> int, int = {
  if fields[e].flags & SECRET != 0 then return 0, fields[e].len
  if !inword e i (-2) then {
    let n = nextat e i
    return i, n
  }
  let a, b = lastword e (parastart e i) (nextat e i) true
  a, b
}

-- ---- Rows ----

-- The shaping tables of the colour font (std.text.noto, the one face
-- it shapes), from the bytes of the first program that sent that font,
-- which hashed to its name (store.admit): so the scene reads no table
-- a program made up. One copy, made once and kept: a face a global
-- holds is copied to it at each assignment and never given back
-- (docs/lang.md 3), and every program's bytes of that name are the
-- same. sent says each scene whose program has sent the font, whose
-- fields alone are shaped with it.
global face std.text.noto.Face = std.text.noto.Face { }

global faced bool = false
global sent arr 7 bool = arr 7 bool

-- The bytes of text shaped for the fields, and stepped over a grapheme
-- at a time (nextat, prevat), which is how a secret's dots are counted
-- and how a position is brought to a grapheme's edge (snap), since
-- whoever counts last set it to 0: what an edit costs is the text it
-- has shaped, a single line's whole text and a multi-line field's
-- paragraph, with the paragraphs its selection's ends are in where
-- those are walked, and what a put that changes a field's room costs
-- is all of its text. A client's puts and records are taken by that
-- count (std.scene.host.applied).
global work int = 0

-- A run of the text s at field e's weight, with the colour font's
-- glyphs for what it has when the field's node names it.
fn shaped e int, s str -> std.text.Run = {
  work = work + s.len
  if fields[e].color && sent[e / FIELDS] then std.text.mixed s fields[e].coord (ref face) else std.text.shape s fields[e].coord
}

-- Where the row that starts at glyph first of run r ends when the room
-- is field e's, and where the next starts: as std.ui.latin.wrap, a row
-- breaks at its last space, which it does not show, else where a
-- shaping cluster and a grapheme both end.
fn wrap e int, r ref std.text.Run, first int -> int, int = {
  var space = -1
  var i = first
  if i >= r.glyphs.len then return i, i
  var stop = r.glyphs[first].cluster
  while i < r.glyphs.len {
    let g = r.glyphs[i]
    var j = i + 1
    while j < r.glyphs.len {
      let offset = r.glyphs[j].cluster
      while stop < offset { stop = std.text.nextstop r.source stop }
      if offset != g.cluster && stop == offset then break
      j = j + 1
    }
    let right = if j == r.glyphs.len then r.advance else r.glyphs[j].pen
    if j == i + 1 && r.source[g.cluster] == 32 && i > first then space = i
    if (right - r.glyphs[first].pen) * fields[e].em64 > fields[e].room * std.text.face.units then {
      if space >= 0 then return space, space + 1
      if i == first then return j, j
      return i, i
    }
    i = j
  }
  i, i
}

-- The rows of the n bytes of scratch, paragraphs of field e's text, into
-- fresh, their places from scratch's start: how many, -1 when they are
-- more than fresh holds.
fn wrapped e int, n int -> int = {
  var count = 0
  var a = 0
  while true {
    var b = a
    while b < n && scratch[b] != 10 { b = b + 1 }
    if fields[e].flags & MULTI == 0 || fields[e].room <= 0 || b == a then {
      if count == fresh.len then return -1
      fresh[count] = Row { u32 a, u32 b }
      count = count + 1
    } else {
      var r = shaped e scratch[a..b]
      var first = 0
      while first < r.glyphs.len {
        let end, next = wrap e r first
        if count == fresh.len then return -1
        let begin = a + r.glyphs[first].cluster
        let to = if end >= r.glyphs.len then b else a + r.glyphs[end].cluster
        fresh[count] = Row { u32 begin, u32 to }
        count = count + 1
        first = next
      }
    }
    if b >= n then break
    a = b + 1
  }
  count
}

-- The row of field e that position i is on: the last that starts at or
-- before it, and the one before that when i is where a row was wrapped
-- inside a word and before is asked for.
fn rowof e int, i int, before bool -> int = {
  var lo = 0
  var hi = fields[e].rows - 1
  while lo < hi {
    let mid = (lo + hi + 1) / 2
    if int rows[e * ROWS + mid].start <= i then lo = mid else hi = mid - 1
  }
  if before && lo > 0 && int rows[e * ROWS + lo].start == i && int rows[e * ROWS + lo - 1].end == i then return lo - 1
  lo
}

-- Field e's rows made anew, all of them: its width or its text's shape
-- is another. More rows than a field has are not made: the last row
-- then runs to the text's end, line feeds and all, and shows what one
-- row shows of it.
fn layout e int = {
  let f = ref fields[e]
  for i in 0..f.len { scratch[i] = text[e * TEXT + i] }
  var n = wrapped e f.len
  if n < 0 then {
    n = fresh.len
    fresh[n - 1].end = u32 f.len
  }
  erasebytes scratch[0..f.len]
  for i in 0..n { rows[e * ROWS + i] = fresh[i] }
  f.rows = n
  owed = true
}

-- ---- Edits ----

-- Whether s is text a field holds: UTF-8, no control of either block
-- but the line feed of a multi-line field and the tab, and neither of
-- the two separators that end a line where a line feed is not meant
-- (U+2028, U+2029).
fn holds e int, s str -> bool = {
  var b = 0
  while b < s.len {
    let cp, n = std.text.codepoint s b
    if cp == 0xFFFFFFFF || cp >= 127 && cp < 160 || cp == 0x2028 || cp == 0x2029 then return false
    if cp < 32 && cp != 9 && (cp != 10 || fields[e].flags & MULTI == 0) then return false
    b = b + n
  }
  true
}

-- The last LOG edits of a field, each where it was made, how many bytes
-- it took out and how many it put in, by the revision it made, at
-- e * LOG + revision % LOG: what an edit made against an earlier
-- revision is moved past (amend).
const LOG int = 32

type Made = rec
  revision u32,
  pos u32,
  out u32,
  put u32

global made arr 1792 Made = arr 1792 Made

-- Whether field e takes s for its bytes lo..hi: s is text the field
-- holds, the text stays within the field's limit, and the field has
-- not had every edit a revision counts. An edit that puts nothing in
-- is taken whatever the limit: a text longer than its limit is what a
-- put with a lower limit leaves, and it can be cut down.
fn takes e int, lo int, hi int, s str -> bool = {
  let f = ref fields[e]
  let length = f.len - (hi - lo) + s.len
  (length <= f.limit || s.len == 0) && length <= TEXT && f.revision != 0xFFFFFFFF && holds e s
}

-- Bytes lo..hi of field e become s, and its rows follow: false, and
-- nothing changed, when the field does not take it (takes). lo and hi
-- are positions. The selection is left to the caller, which knows what
-- the edit was; a drag of the field ends, its press's positions being
-- of the text as it was. The paragraphs the edit is in are laid out
-- anew, and all of the text when its rows are as many as a field has,
-- or would be: the last row then holds the rest (layout). What a
-- shorter text leaves after its end is erased, and the paragraphs
-- where they were laid out.
fn splice e int, lo int, hi int, s str -> bool = {
  let f = ref fields[e]
  assert lo >= 0 && lo <= hi && hi <= f.len
  let length = f.len - (hi - lo) + s.len
  if !takes e lo hi s then return false
  if dragof == e then dragging = 0
  let p0 = parastart e lo
  let oldend = paraend e hi
  let delta = s.len - (hi - lo)
  let n = oldend + delta - p0
  for i in p0..lo { scratch[i - p0] = text[e * TEXT + i] }
  for i in 0..s.len { scratch[lo - p0 + i] = s[i] }
  for i in hi..oldend { scratch[lo - p0 + s.len + i - hi] = text[e * TEXT + i] }
  let count = wrapped e n
  let r0 = rowof e p0 false
  let r1 = rowof e oldend true
  let kept = f.rows - (r1 + 1)
  let whole = f.rows == ROWS || count < 0 || r0 + count + kept >= ROWS
  if delta > 0 then {
    var j = f.len
    while j > hi {
      j = j - 1
      text[e * TEXT + j + delta] = text[e * TEXT + j]
    }
  } else if delta < 0 then {
    for j in hi..f.len { text[e * TEXT + j + delta] = text[e * TEXT + j] }
  }
  for j in 0..s.len { text[e * TEXT + lo + j] = s[j] }
  if delta < 0 then erasebytes text[e * TEXT + length..e * TEXT + f.len]
  erasebytes scratch[0..n]
  f.len = length
  f.revision = f.revision + 1
  made[e * LOG + int f.revision % LOG] = Made { f.revision, u32 lo, u32 (hi - lo), u32 s.len }
  if whole then {
    layout e
    return true
  }
  let shift = r0 + count - (r1 + 1)
  if shift > 0 then {
    var j = f.rows
    while j > r1 + 1 {
      j = j - 1
      rows[e * ROWS + j + shift] = Row { u32 (int rows[e * ROWS + j].start + delta), u32 (int rows[e * ROWS + j].end + delta) }
    }
  } else {
    for j in r1 + 1..f.rows {
      rows[e * ROWS + j + shift] = Row { u32 (int rows[e * ROWS + j].start + delta), u32 (int rows[e * ROWS + j].end + delta) }
    }
  }
  for j in 0..count {
    rows[e * ROWS + r0 + j] = Row { u32 (int fresh[j].start + p0), u32 (int fresh[j].end + p0) }
  }
  f.rows = r0 + count + kept
  owed = true
  true
}

-- Position p of field e, a code point's edge, or the first edge of a
-- grapheme after it where an edit left it inside one: what was put in
-- before a mark joins it. Two ASCII bytes have an edge between them, a
-- field having no carriage return.
fn snap e int, p int -> int = {
  let f = ref fields[e]
  if p <= 0 || p >= f.len then return p
  if text[e * TEXT + p] < 128 && text[e * TEXT + p - 1] < 128 then return p
  nextat e (prevat e p)
}

-- ---- Undo ----

-- One field of a host has the keys, and the undo steps are that
-- field's: undoof, -1 for none. A step is an edit, not a copy of the
-- text: where it was made, the bytes it took out and the bytes it put
-- in, in undone from off, and the selection before and after. steps of
-- them are there and done of those are in the text: the ones after
-- were undone and are what a redo does again. A step the bytes have no
-- room for takes the oldest steps' room; one larger than all of it is
-- not kept, and no step is then. reach is how far undone has been
-- written since it was last erased: forgetting the steps erases them.
type Step = rec
  pos int,
  out int,
  put int,
  off int,
  anchor0 int,
  head0 int,
  anchor1 int,
  head1 int,
  typed bool

const STEPS int = 64
const UNDO int = 131072

global undoof int = -1
global undo arr 64 Step = arr 64 Step
global undone arr 131072 byte = arr 131072 byte
global steps int = 0
global done int = 0
global reach int = 0

-- When the last typed character came, by the key's clock, and whether
-- it was a space: typing is one step while it goes on within GROUP
-- nanoseconds a character, a word and the spaces after it.
const GROUP u64 = 350000000

global typedat u64 = 0
global typedspace bool = false
global typing bool = false

-- No step is kept, and the bytes of those that were are erased.
fn forget = {
  erasebytes undone[0..reach]
  reach = 0
  steps = 0
  done = 0
  typing = false
}

-- The undo steps are field e's from now on.
fn own e int = {
  if undoof != e then {
    forget ()
    undoof = e
  }
}

-- The step being typed is whole: the next typed character starts one.
fn settle = { typing = false }

-- Field e's selection, which is the person's, replaced by s, as a step
-- that undoes: false, and nothing changed, the steps neither, when the
-- field does not take it (takes). typed is a character of a key, which
-- joins the step being typed. A SECRET field keeps no step: its text is
-- nowhere but in the field. The removed bytes are read before the text
-- moves. Room: the oldest steps go while the bytes or the steps are
-- short, all but the one a typed character joins. The caret is after
-- what was put in, at a grapheme's edge (snap).
fn edit e int, lo int, hi int, s str, typed bool, time u64 -> bool = {
  let f = ref fields[e]
  if !takes e lo hi s then return false
  let anchor0 = f.anchor
  let head0 = f.head
  let out = hi - lo
  own e
  var join = false
  if typed && typing && done == steps && steps > 0 && out == 0 then {
    let last = ref undo[steps - 1]
    let late = time - typedat >= GROUP
    let word = typedspace && s.len > 0 && s[0] != 32 && s[0] != 10
    join = last.typed && last.pos + last.put == lo && !late && !word
  }
  let need = if join then s.len else out + s.len
  let stay = if join then 1 else 0
  steps = done
  var top = if steps == 0 then 0 else undo[steps - 1].off + undo[steps - 1].out + undo[steps - 1].put
  var keep = f.flags & SECRET == 0
  if keep then {
    var gone = 0
    while gone < steps - stay && (top - (if gone == 0 then 0 else undo[gone].off) + need > UNDO || !join && steps - gone == STEPS) {
      gone = gone + 1
    }
    if gone > 0 then {
      let base = if gone == steps then top else undo[gone].off
      for b in base..top { undone[b - base] = undone[b] }
      for j in gone..steps {
        undo[j - gone] = undo[j]
        undo[j - gone].off = undo[j - gone].off - base
      }
      steps = steps - gone
      done = steps
      top = top - base
    }
    keep = top + need <= UNDO
  }
  if keep && !join then { for b in 0..out { undone[top + b] = text[e * TEXT + lo + b] } }
  let went = splice e lo hi s
  assert went
  f.anchor = snap e (lo + s.len)
  f.head = f.anchor
  f.upstream = false
  f.goal = -1
  if !keep then {
    forget ()
    return true
  }
  if join then {
    let last = ref undo[steps - 1]
    for b in 0..s.len { undone[top + b] = s[b] }
    last.put = last.put + s.len
    last.anchor1 = f.anchor
    last.head1 = f.head
  } else {
    for b in 0..s.len { undone[top + out + b] = s[b] }
    undo[steps] = Step { lo, out, s.len, top, anchor0, head0, f.anchor, f.head, typed }
    steps = steps + 1
    done = steps
  }
  reach = most reach (top + need)
  typing = typed
  if typed then {
    typedat = time
    typedspace = s.len > 0 && (s[s.len - 1] == 32 || s[s.len - 1] == 10)
  }
  true
}

-- The last step that is in field e's text taken out of it, or the first
-- that was undone done again: false when there is none.
fn undoes e int, again bool -> bool = {
  if undoof != e then return false
  typing = false
  let f = ref fields[e]
  if again then {
    if done == steps then return false
    let s = ref undo[done]
    if !splice e s.pos (s.pos + s.out) undone[s.off + s.out..s.off + s.out + s.put] then return false
    f.anchor = s.anchor1
    f.head = s.head1
    done = done + 1
  } else {
    if done == 0 then return false
    let s = ref undo[done - 1]
    if !splice e s.pos (s.pos + s.put) undone[s.off..s.off + s.out] then return false
    f.anchor = s.anchor0
    f.head = s.head0
    done = done - 1
  }
  f.upstream = false
  f.goal = -1
  true
}

-- An edit that is not the person's: the program's, of bytes lo..hi of
-- field e. The selection's ends move with the text they are in, to a
-- grapheme's edge (snap), and the undo steps are forgotten: they say
-- where the person's edits were. The text is kept in view (view).
fn set e int, lo int, hi int, s str -> bool = {
  if !change e lo hi s then return false
  view e
  true
}

-- set without the view: for an edit made of several, which is shown
-- once they are all made.
fn change e int, lo int, hi int, s str -> bool = {
  let f = ref fields[e]
  if !splice e lo hi s then return false
  if undoof == e then forget ()
  let delta = s.len - (hi - lo)
  if f.anchor >= hi then f.anchor = f.anchor + delta else if f.anchor > lo then f.anchor = lo + s.len
  if f.head >= hi then f.head = f.head + delta else if f.head > lo then f.head = lo + s.len
  f.anchor = snap e f.anchor
  f.head = snap e f.head
  f.upstream = false
  f.goal = -1
  true
}

-- Field e's text kept in view after a program's edit: a single line's
-- caret, and a multi-line field's rows no further up than its last.
fn view e int = {
  let f = ref fields[e]
  if f.flags & MULTI == 0 then reveal e else f.scrolly = most 0 (least f.scrolly (f.rows * f.line - f.high))
}

-- What was put into a stale range since it was read, at most: an edit
-- with more is not made (amend).
const ISLANDS int = 8

global islands arr 8 Row = arr 8 Row

-- The program's edit of field e, made against its text as it was at
-- revision: bytes lo..hi of that text become s. The range is moved past
-- every edit made since: an end at or before an edit stays, one after
-- what the edit took out moves by what the edit put in over that, and
-- one inside what it took out goes to the edit's place, the range's
-- start after what was put in and its end before. What an edit since
-- put inside the range stays, so that what a person typed meanwhile is
-- not undone: the range's bytes around it go, and s goes in where the
-- range starts. Such a run of bytes (an island) is moved past the
-- later edits as the range is, its start as the range's start and its
-- end as the range's end, so that it stays inside the range and is
-- only what is left of what was put. The edits since are every one,
-- the program's own earlier ones too: two edits against one revision
-- are each moved past the other's. False, and nothing changed, when
-- the revision is not one the field had or is more than LOG edits old,
-- when more than ISLANDS runs of bytes were put inside the range since,
-- when the range is not on code points of the text, and when the field
-- does not take it (takes). A range at the text's start is there
-- whatever came since, however old.
fn amend e int, revision u32, lo int, hi int, s str -> bool = {
  let f = ref fields[e]
  if revision > f.revision || lo < 0 || hi < lo then return false
  if hi == 0 then return set e 0 0 s
  if int (f.revision - revision) > LOG then return false
  var a = lo
  var b = hi
  var n = 0
  for i in 0..int (f.revision - revision) {
    let m = made[e * LOG + (int revision + 1 + i) % LOG]
    if int m.revision != int revision + 1 + i then return false
    let p = int m.pos
    let o = int m.out
    let put = int m.put
    a = if a <= p then a else if a >= p + o then a + put - o else p + put
    b = if b <= p then b else if b >= p + o then b + put - o else p
    if b < a then b = a
    var kept = 0
    var x0 = p
    var x1 = p + put
    for j in 0..n {
      var x = int islands[j].start
      var y = int islands[j].end
      x = if x <= p then x else if x >= p + o then x + put - o else p + put
      y = if y <= p then y else if y >= p + o then y + put - o else p
      if put > 0 && a <= p && p + put <= b && x <= x1 && y >= x0 then {
        x0 = least x0 x
        x1 = most x1 y
      } else if y > x then {
        islands[kept] = Row { u32 x, u32 y }
        kept = kept + 1
      }
    }
    n = kept
    if put > 0 && a <= p && p + put <= b then {
      if n == ISLANDS then return false
      islands[n] = Row { u32 x0, u32 x1 }
      n = n + 1
    }
  }
  if b > f.len then return false
  if a < f.len && text[e * TEXT + a] & 0xC0 == 0x80 || b < f.len && text[e * TEXT + b] & 0xC0 == 0x80 then return false
  var inside = 0
  for j in 0..n { inside = inside + int islands[j].end - int islands[j].start }
  let length = f.len - (b - a - inside) + s.len
  if length > f.limit && s.len > 0 || length > TEXT || !holds e s || f.revision >= 0xFFFFFFFF - u32 (ISLANDS + 2) then return false
  var end = b
  while n > 0 {
    var last = 0
    for j in 0..n { if islands[j].start > islands[last].start then last = j }
    assert int islands[last].start >= a && int islands[last].end <= end
    if end > int islands[last].end then { let _ = change e (int islands[last].end) end "" }
    end = int islands[last].start
    islands[last] = islands[n - 1]
    n = n - 1
  }
  if end > a then { let _ = change e a end "" }
  if s.len > 0 then { let _ = change e a a s }
  view e
  true
}

-- ---- Where things are ----

-- How far a secret field's dots are apart, in font units, and what a
-- row's end is drawn wider by when a selection goes on past its line
-- feed, in 64ths of a unit.
const DOT int = 1152

const STUB int = 256

-- How many graphemes bytes a..b of field e are. A secret's dots are
-- placed by this count where another field's text is shaped, and it is
-- work over the text as that is (nextat).
fn graphemes e int, a int, b int -> int = {
  var n = 0
  var p = a
  while p < b {
    p = nextat e p
    n = n + 1
  }
  n
}

-- The x of position i on row r of field e, in font units from where the
-- row's text starts.
fn xat e int, r int, i int -> int = {
  let row = rows[e * ROWS + r]
  if fields[e].flags & SECRET != 0 then return DOT * graphemes e (int row.start) i
  var run = shaped e text[e * TEXT + int row.start..e * TEXT + int row.end]
  std.text.caretx run (i - int row.start)
}

-- The position on row r of field e whose edge is nearest x, and the
-- position of the grapheme x is on, -1 for past the row's text.
fn hit e int, r int, x int -> int, int = {
  let row = rows[e * ROWS + r]
  let a = int row.start
  let b = int row.end
  if fields[e].flags & SECRET != 0 then {
    let n = graphemes e a b
    let k = least n (most 0 ((x + DOT / 2) / DOT))
    var p = a
    for _ in 0..k { p = nextat e p }
    let under = if x < 0 || x >= n * DOT then -1 else if k * DOT > x then prevat e p else p
    return p, under
  }
  var run = shaped e text[e * TEXT + a..e * TEXT + b]
  let p = a + std.text.hitbyte run x
  if x < 0 || x >= run.advance then return p, -1
  let under = if std.text.caretx run (p - a) > x then prevat e p else p
  p, under
}

-- x in 64ths of a unit as font units of field e, and back.
fn tofont e int, x int -> int = if fields[e].em64 > 0 then x * std.text.face.units / fields[e].em64 else 0

fn to64 e int, x int -> int = (x * fields[e].em64 + (if x < 0 then -std.text.face.units / 2 else std.text.face.units / 2)) / std.text.face.units

-- The row the head of field e is on.
fn headrow e int -> int = rowof e fields[e].head fields[e].upstream

-- Field e scrolled the least that shows its head: a single line left
-- and right, the rows of a multi-line field up and down.
fn reveal e int = {
  let f = ref fields[e]
  let r = headrow e
  if f.flags & MULTI == 0 then {
    let x = to64 e (xat e r f.head)
    let wide = to64 e (xat e r (int rows[e * ROWS + r].end)) + 64
    if x < f.scrollx then f.scrollx = x
    if x + 64 > f.scrollx + f.room then f.scrollx = x + 64 - f.room
    f.scrollx = most 0 (least f.scrollx (wide - f.room))
    f.scrolly = 0
  } else {
    if r * f.line < f.scrolly then f.scrolly = r * f.line
    if (r + 1) * f.line > f.scrolly + f.high then f.scrolly = (r + 1) * f.line - f.high
    f.scrolly = most 0 (least f.scrolly (f.rows * f.line - f.high))
    f.scrollx = 0
  }
}

-- How high field e's text is, in units: its rows.
fn height e int -> int = fields[e].rows * fields[e].line

-- The node's numbers for field e: its flags, the most bytes it takes,
-- its weight's coordinate, its em in 64ths, a row's height, the width
-- its rows wrap at in 64ths and the height they show in, in units, and
-- how far that room is in from the node's box on each side, across and
-- down, in units, and color, whether it names the colour font. Its rows
-- are made anew when what they depend on is another, and its head shown
-- when its rows or its room are. A field that becomes a secret keeps no
-- step of what it was.
fn style e int, flags u32, limit int, coord int, em64 int, line int, room int, high int, padx int, pady int, color bool = {
  let f = ref fields[e]
  let again = f.flags != flags || f.coord != coord || f.em64 != em64 || f.room != room || f.color != color
  if flags & SECRET != 0 && f.flags & SECRET == 0 && undoof == e then forget ()
  f.color = color
  let moved = again || f.high != high || f.line != most 1 line
  f.flags = flags
  f.limit = if limit <= 0 || limit > TEXT then TEXT else limit
  f.coord = coord
  f.em64 = em64
  f.line = most 1 line
  f.room = room
  f.high = high
  f.padx = padx
  f.pady = pady
  if again then layout e
  if moved then reveal e
}

-- Whether the wheel moved down, or up, over field e would move its
-- rows: a multi-line field's that is not at that end of them.
fn wheels e int, down bool -> bool = {
  let f = ref fields[e]
  if f.flags & MULTI == 0 then return false
  if down then f.scrolly < f.rows * f.line - f.high else f.scrolly > 0
}

-- The wheel over field e, by dy units down: a multi-line field's rows
-- move, no further than to its first and its last. True when they
-- moved.
fn wheel e int, dy int -> bool = {
  let f = ref fields[e]
  if f.flags & MULTI == 0 then return false
  let to = most 0 (least (f.scrolly + dy) (f.rows * f.line - f.high))
  if to == f.scrolly then return false
  f.scrolly = to
  true
}

-- ---- The selection ----

-- The head of field e to position p; the anchor too, unless the
-- selection is being extended. What was typed is a step of its own
-- from here.
fn move e int, p int, extend bool = {
  let f = ref fields[e]
  f.head = p
  if !extend then f.anchor = p
  f.upstream = false
  f.goal = -1
  settle ()
  reveal e
}

-- The head a row up or down, at the x it had when the moves up and down
-- began: from the first row to the text's start and from the last to
-- its end.
fn vertical e int, down bool, extend bool = {
  let f = ref fields[e]
  let r = headrow e
  if f.goal < 0 then f.goal = xat e r f.head
  let goal = f.goal
  var p = 0
  var up = false
  if down && r == f.rows - 1 then p = f.len else if !down && r == 0 then p = 0 else {
    let to = if down then r + 1 else r - 1
    let q, _ = hit e to goal
    p = q
    up = to + 1 < f.rows && int rows[e * ROWS + to].end == p && int rows[e * ROWS + to + 1].start == p
  }
  f.head = p
  if !extend then f.anchor = p
  f.upstream = up
  f.goal = goal
  settle ()
  reveal e
}

-- The head to its row's start or its end. At the end of a row wrapped
-- inside a word it stays on that row.
fn rowedge e int, end bool, extend bool = {
  let f = ref fields[e]
  let r = headrow e
  let p = if end then int rows[e * ROWS + r].end else int rows[e * ROWS + r].start
  move e p extend
  f.upstream = end && r + 1 < f.rows && int rows[e * ROWS + r + 1].start == p
  reveal e
}

-- ---- Keys ----

-- The kernel's key codes a field reads.
const KEY_ESC u32 = 1

const KEY_BACKSPACE u32 = 14
const KEY_TAB u32 = 15
const KEY_ENTER u32 = 28
const KEY_KPENTER u32 = 96
const KEY_HOME u32 = 102
const KEY_UP u32 = 103
const KEY_LEFT u32 = 105
const KEY_RIGHT u32 = 106
const KEY_END u32 = 107
const KEY_DOWN u32 = 108
const KEY_DELETE u32 = 111
const KEY_A u32 = 30
const KEY_B u32 = 48
const KEY_C u32 = 46
const KEY_D u32 = 32
const KEY_E u32 = 18
const KEY_F u32 = 33
const KEY_H u32 = 35
const KEY_K u32 = 37
const KEY_N u32 = 49
const KEY_P u32 = 25
const KEY_V u32 = 47
const KEY_X u32 = 45
const KEY_Z u32 = 44

-- The modifiers of a key message (cell/scene.h).
const SHIFT u32 = 1

const CTRL u32 = 2
const ALT u32 = 4
const META u32 = 8

-- The character of a key on a US keyboard, shifted when SHIFT is held:
-- the letters, the digits, the main block's punctuation and the space;
-- 0 for any other key, and for any key with another modifier held, so
-- that a shortcut is never typed. By code from KEY_1, 2, to KEY_SLASH,
-- 53.
const PLAIN str = "1234567890-=\0\0qwertyuiop[]\0\0asdfghjkl;'`\0\\zxcvbnm,./"

const SHIFTED str = "!@#$%^&*()_+\0\0QWERTYUIOP{}\0\0ASDFGHJKL:\"~\0|ZXCVBNM<>?"

fn character code u32, mods u32 -> byte = {
  if mods & (0xFFFFFFFF ^ SHIFT) != 0 then return 0
  if code == 57 then return 32
  if code < 2 || code > 53 then return 0
  if mods & SHIFT != 0 then SHIFTED[int code - 2] else PLAIN[int code - 2]
}

-- One byte as text.
global one arr 1 byte = arr 1 byte

-- Field e's selection deleted, or with none what a deletion's key
-- reaches from the head to position p: a step of its own.
fn delete e int, p int, time u64 -> int = {
  let f = ref fields[e]
  let lo = if f.anchor != f.head then least f.anchor f.head else least p f.head
  let hi = if f.anchor != f.head then most f.anchor f.head else most p f.head
  settle ()
  if lo == hi then return QUIET
  if !edit e lo hi "" false time then return QUIET
  settle ()
  reveal e
  CHANGED
}

-- A key pressed, or repeated, while field e has the keys, at time by
-- the key's clock: what it came to. PASS is a key that is not the
-- field's, which goes to its program: Tab, Escape, and any chord the
-- table below does not have. A chord is its modifiers exactly.
--
--     Left, Right             a grapheme; with a selection, to its end on that side
--     Alt-Left, Alt-Right     to the last word's start, the next word's end
--     Cmd-Left, Cmd-Right     the row's start and end (Home, End; Ctrl-A, Ctrl-E)
--     Up, Down                a row, at the x the moves began at
--     Cmd-Up, Cmd-Down        the text's start and end
--     Shift with any of these extends the selection
--     Backspace, Delete       the selection, else a grapheme (Ctrl-H, Ctrl-D)
--     Alt-Backspace, -Delete  the selection, else to the word's edge
--     Cmd-Backspace, Ctrl-K   to the row's start, to its end
--     Cmd-A                   all of it
--     Cmd-C, Cmd-X, Cmd-V     copy, cut, paste: the host's to do with the program
--     Cmd-Z, Cmd-Shift-Z      undo, redo
--     Enter                   a submit; in a multi-line field a line feed unless it says ENTER
--     Shift-Enter             a line feed in a multi-line field
--     Cmd-Enter               a submit
--     Ctrl-B, F, P, N         Left, Right, Up, Down
fn key e int, code u32, mods u32, time u64 -> int = {
  let f = ref fields[e]
  var c = code
  var m = mods
  if m == CTRL then {
    if c == KEY_B then {
      c = KEY_LEFT
      m = 0
    } else if c == KEY_F then {
      c = KEY_RIGHT
      m = 0
    } else if c == KEY_P then {
      c = KEY_UP
      m = 0
    } else if c == KEY_N then {
      c = KEY_DOWN
      m = 0
    } else if c == KEY_A then {
      c = KEY_LEFT
      m = META
    } else if c == KEY_E then {
      c = KEY_RIGHT
      m = META
    } else if c == KEY_H then {
      c = KEY_BACKSPACE
      m = 0
    } else if c == KEY_D then {
      c = KEY_DELETE
      m = 0
    } else if c == KEY_K then {
      let r = headrow e
      if f.anchor != f.head then return QUIET
      return delete e (int rows[e * ROWS + r].end) time
    } else return PASS
  }
  if c == KEY_HOME && m & (0xFFFFFFFF ^ SHIFT) == 0 then {
    c = KEY_LEFT
    m = m | META
  }
  if c == KEY_END && m & (0xFFFFFFFF ^ SHIFT) == 0 then {
    c = KEY_RIGHT
    m = m | META
  }
  let extend = m & SHIFT != 0
  let chord = m & (0xFFFFFFFF ^ SHIFT)
  let selected = f.anchor != f.head
  if c == KEY_LEFT || c == KEY_RIGHT then {
    let right = c == KEY_RIGHT
    if chord == META then {
      rowedge e right extend
      return CHANGED
    }
    if chord != 0 && chord != ALT then return PASS
    var p = f.head
    if selected && !extend then p = if right then most f.anchor f.head else least f.anchor f.head else if chord == ALT then p = if right then wordend e p else wordstart e p else p = if right then nextat e p else prevat e p
    move e p extend
    return CHANGED
  }
  if c == KEY_UP || c == KEY_DOWN then {
    if chord == META then {
      move e (if c == KEY_DOWN then f.len else 0) extend
      return CHANGED
    }
    if chord != 0 then return PASS
    vertical e (c == KEY_DOWN) extend
    return CHANGED
  }
  if c == KEY_BACKSPACE || c == KEY_DELETE then {
    let back = c == KEY_BACKSPACE
    if chord == 0 then return delete e (if back then prevat e f.head else nextat e f.head) time
    if chord == ALT && !extend then return delete e (if back then wordstart e f.head else wordend e f.head) time
    if chord == META && back && !extend then {
      if selected then return QUIET
      return delete e (int rows[e * ROWS + headrow e].start) time
    }
    return PASS
  }
  if c == KEY_ENTER || c == KEY_KPENTER then {
    if chord == META && !extend then return SUBMIT
    if chord != 0 then return PASS
    let multi = f.flags & MULTI != 0
    if !multi then return if extend then PASS else SUBMIT
    if f.flags & ENTER != 0 && !extend then return SUBMIT
    settle ()
    let lo = least f.anchor f.head
    let hi = most f.anchor f.head
    if !edit e lo hi "\n" false time then return QUIET
    settle ()
    reveal e
    return CHANGED
  }
  if m == META then {
    if c == KEY_A then {
      selectall e
      return CHANGED
    }
    if c == KEY_C then return if selected && f.flags & SECRET == 0 then COPY else QUIET
    if c == KEY_X then return if selected && f.flags & SECRET == 0 then CUT else QUIET
    if c == KEY_V then return PASTE
    if c == KEY_Z then {
      if !undoes e false then return QUIET
      reveal e
      return CHANGED
    }
    return PASS
  }
  if m == META | SHIFT && c == KEY_Z then {
    if !undoes e true then return QUIET
    reveal e
    return CHANGED
  }
  let ch = character c m
  if ch == 0 then return PASS
  one[0] = ch
  let lo = least f.anchor f.head
  let hi = most f.anchor f.head
  let went = edit e lo hi one[0..1] true time
  one[0] = 0
  if !went then return QUIET
  reveal e
  CHANGED
}

-- The person's text s in place of field e's selection: a paste. A
-- single-line field drops the line feeds and carriage returns of s, a
-- multi-line field the carriage returns. A text longer than the field
-- has room for goes in as far as it fits, to a code point, and nothing
-- changes when none of it does: what a person types at a field's limit
-- does nothing either, and the characters typed in one turn come as
-- one text. It is a step of its own where the steps are the field's,
-- or the field has the keys; in any other field it is no step, and the
-- steps stay whose they are: a program's INSERT into a field of its
-- own does not forget what a person typed into another's. False, and
-- nothing changed, when s is not text the field holds, whatever of it
-- the field has room for. The bytes are erased from where they were
-- gathered.
fn paste e int, s str, time u64 -> bool = {
  let f = ref fields[e]
  if s.len > TEXT then return false
  var n = 0
  for i in 0..s.len {
    if s[i] == 13 || s[i] == 10 && f.flags & MULTI == 0 then continue
    pasted[n] = s[i]
    n = n + 1
  }
  if !holds e pasted[0..n] then {
    erasebytes pasted[0..n]
    return false
  }
  let lo = least f.anchor f.head
  let hi = most f.anchor f.head
  var fits = least n (most 0 (f.limit - (f.len - (hi - lo))))
  while fits > 0 && fits < n && pasted[fits] & 0xC0 == 0x80 { fits = fits - 1 }
  if fits == 0 && (lo == hi || n > 0) then {
    erasebytes pasted[0..n]
    return true
  }
  var went = false
  if undoof == e || keyed () == e then {
    settle ()
    went = edit e lo hi pasted[0..fits] false time
    settle ()
  } else if splice e lo hi pasted[0..fits] then {
    went = true
    f.anchor = snap e (lo + fits)
    f.head = f.anchor
    f.upstream = false
    f.goal = -1
  }
  erasebytes pasted[0..n]
  if !went then return false
  reveal e
  true
}

global pasted arr 65536 byte = arr 65536 byte

-- ---- The pointer ----

-- What a drag selects by, which the press that began it says: 1 a
-- grapheme, 2 a word, 3 all; the selection that press made; and the
-- field it was on. 0 when no press is held, and from when the field's
-- text became another (splice): the press's positions were of the text
-- as it was.
global dragging int = 0

global dragof int = -1
global drag0 int = 0
global drag1 int = 0

-- The row and the position of the point x in 64ths of a unit, y in
-- units, of field e's box, padding and all: the row y is on, the first
-- above them and the last below; the position nearest, the text's end
-- below a multi-line field's last row; and the position of the
-- grapheme the point is on, -1 for none.
fn point e int, x int, y int -> int, int, int = {
  let f = ref fields[e]
  let top = y - f.pady + f.scrolly
  let r = if top < 0 then 0 else least (f.rows - 1) (top / f.line)
  if f.flags & MULTI != 0 && top >= f.rows * f.line then return r, f.len, -1
  let p, under = hit e r (tofont e (x - f.padx * 64 + f.scrollx))
  r, p, under
}

-- What a drag by words takes at the point: the word the grapheme there
-- is in, the grapheme where it is in none, and past a row's text the
-- last word of the row.
fn wordunder e int, r int, p int, under int -> int, int = {
  if under >= 0 then {
    let a, b = wordat e under
    return a, b
  }
  let a = wordstart e p
  if a < int rows[e * ROWS + r].start || !inword e a (-2) then return p, p
  let b = wordend e a
  a, least b p
}

-- A press on field e at x, y of its box, the clicks'th in a row, with
-- SHIFT or not: one click is a caret, or with SHIFT the head there; two
-- the word; three all of it.
fn press e int, x int, y int, clicks int, shift bool = {
  let f = ref fields[e]
  let r, p, under = point e x y
  settle ()
  f.goal = -1
  if clicks >= 3 then {
    f.anchor = 0
    f.head = f.len
    f.upstream = false
  } else if clicks == 2 then {
    let a, b = wordunder e r p under
    f.anchor = a
    f.head = b
    f.upstream = false
  } else {
    f.head = p
    if !shift then f.anchor = p
    f.upstream = r + 1 < f.rows && int rows[e * ROWS + r].end == p && int rows[e * ROWS + r + 1].start == p
  }
  dragging = least 3 (most 1 clicks)
  dragof = e
  drag0 = least f.anchor f.head
  drag1 = most f.anchor f.head
  if clicks == 1 && shift then {
    drag0 = f.anchor
    drag1 = f.anchor
  }
  reveal e
}

-- The pointer moved to x, y of field e's box with the press's button
-- held: the selection from the press's to the edge nearest the pointer,
-- so that a hand that moves by less than half a glyph selects nothing;
-- after a second press, to the word under the pointer. After a third
-- all of it stays selected.
fn drag e int, x int, y int = {
  let f = ref fields[e]
  if dragging == 0 || dragging == 3 || dragof != e then return
  let r, p, under = point e x y
  var a = p
  var b = p
  if dragging == 2 then {
    let wa, wb = wordunder e r p under
    a = wa
    b = wb
  }
  if b >= drag1 then {
    f.anchor = drag0
    f.head = b
  } else {
    f.anchor = drag1
    f.head = a
  }
  f.upstream = false
  f.goal = -1
  reveal e
}

-- The press's button is up.
fn release = { dragging = 0 }

-- Field e lost the keys: the selection is a caret at its head, and what
-- was typed is a step.
fn blur e int = {
  let f = ref fields[e]
  f.anchor = f.head
  f.goal = -1
  settle ()
}

-- Field e emptied, as a submit of a field that says TAKE does once its
-- text is read: no step undoes it.
fn empty e int = {
  let f = ref fields[e]
  let _ = set e 0 f.len ""
  f.anchor = 0
  f.head = 0
  reveal e
}

-- ---- What is drawn ----

-- Inter's ascent over its descent, in font units: a row's baseline is
-- half of that under the row's middle, as a line of std.ui.latin's is.
const RISE int = 1490

-- Each scene's field that has the keys while its scene has them, one
-- more than its entry and 0 for none, and the scene that has them, -1
-- for none. A host says both.
global chosen arr 7 int = arr 7 int

global keyscene int = -1

-- The field that has the keys, whose caret is drawn: -1 for none.
fn keyed -> int = if keyscene >= 0 then chosen[keyscene] - 1 else -1

-- The frames composed, which who composes counts: a field that has
-- some of it in view of a frame is marked with the count (shown).
global frame u64 = 0

-- The field of e's scene that Tab moves the keys to from e, back for
-- Shift-Tab: the next of the scene's fields in view of the last frame,
-- in the order the frame has them, which is their nodes' in the tree,
-- around from the last to the first; -1 when no other is in view, as
-- none is before the first frame, and Tab is the program's.
fn tab e int, back bool -> int = {
  let k = e / FIELDS
  if frame == 0 then return -1
  var best = -1
  var edge = -1
  for j in 0..FIELDS {
    let o = k * FIELDS + j
    if o == e || !fields[o].used || fields[o].shown != frame then continue
    let after = fields[o].order > fields[e].order
    if after != back && (best < 0 || fields[o].order < fields[best].order != back) then best = o
    if after == back && (edge < 0 || fields[o].order < fields[edge].order != back) then edge = o
  }
  if best >= 0 then best else edge
}

-- All of field e's text selected, the head at its end.
fn selectall e int = {
  let f = ref fields[e]
  f.anchor = 0
  f.head = f.len
  f.upstream = false
  f.goal = -1
  settle ()
  reveal e
}

-- The rows of field e that show, in its room or in the padding over
-- and under it: the first, and one past the last.
fn shows e int -> int, int = {
  let f = ref fields[e]
  if f.flags & MULTI == 0 then return 0, 1
  let first = least (f.rows - 1) (most 0 ((f.scrolly - f.pady) / f.line))
  let last = least f.rows ((f.scrolly + f.high + f.pady + f.line - 1) / f.line)
  first, most (first + 1) last
}

-- How far under a row's top its baseline is, in 64ths of a unit.
fn baseline e int -> int = fields[e].line * 32 + (RISE * fields[e].em64 + std.text.face.units) / (2 * std.text.face.units)

-- Row r of field e shaped, for its glyphs and for where its positions
-- are. A secret field's row is its graphemes as dots and has no run.
fn rowrun e int, r int -> std.text.Run = {
  let row = rows[e * ROWS + r]
  if fields[e].flags & SECRET != 0 then return shaped e ""
  shaped e text[e * TEXT + int row.start..e * TEXT + int row.end]
}

-- The x of position i on row r of field e, whose run is run, in 64ths
-- of a unit from where the row's text starts.
fn x64 e int, r int, run ref std.text.Run, i int -> int = {
  let row = rows[e * ROWS + r]
  if fields[e].flags & SECRET != 0 then return to64 e (DOT * graphemes e (int row.start) i)
  to64 e (std.text.caretx run (i - int row.start))
}

-- What the selection covers of row r of field e, whose run is run:
-- from x0 to x1 in 64ths of a unit from where the row's text starts,
-- x1 no more than x0 for nothing. A row whose line feed is selected is
-- STUB wider.
fn selected e int, r int, run ref std.text.Run -> int, int = {
  let f = ref fields[e]
  let row = rows[e * ROWS + r]
  let lo = least f.anchor f.head
  let hi = most f.anchor f.head
  if lo == hi || hi <= int row.start || lo > int row.end then return 0, 0
  let x0 = x64 e r run (most lo (int row.start))
  var x1 = x64 e r run (least hi (int row.end))
  if hi > int row.end && int row.end < f.len && text[e * TEXT + int row.end] == 10 then x1 = x1 + STUB
  x0, x1
}

-- Where field e's caret is on row r, whose run is run: its x in 64ths
-- of a unit from where the row's text starts, -1 when the caret is not
-- on that row, or the field has a selection or not the keys and shows
-- no caret.
fn caret e int, r int, run ref std.text.Run -> int = {
  let f = ref fields[e]
  if keyed () != e || f.anchor != f.head || headrow e != r then return -1
  x64 e r run f.head
}

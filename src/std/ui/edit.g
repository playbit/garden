-- std.ui.edit: the editing of the kit's text fields (std.ui.field). The
-- text is the program's, bytes in an array of its own, and so is the
-- field's record, std.ui.Field: the length, the selection, what the
-- field is and which version of its text this is. Kept here are where
-- the rows of a field of many lines break, which can be made again
-- from those, and the steps that undo the edits made here.
--
-- One field is worked on at a time, ed, between bind and unbind, and
-- the functions take its text as a view:
--
--     bind f t coord              field f, its text t, is the one worked on
--     key t code mods time        a key, applied: what the caller has to do about it
--     press t x y clicks, drag    a press at a place of the field, and the pointer moved with it held
--     paste t s time              the person's text in place of the selection
--     rowof, xat, hit             where things are, for what draws the rows
--     unbind f                    the field's record is what ed came to
--
-- A position is a byte offset on a grapheme's edge. The selection is an
-- anchor and a head, the caret where they are equal. A row is what one
-- line of the field shows: rows partition the text but for the line
-- feed or the space a row ended at.
--
-- The keys, the selection's shape and the timings are those of
-- Archipelago's text editor, worked out there.

-- A field's bytes at most. Its text is the program's memory and its rows
-- and undo steps grow with it here, so a short text costs little. 4 MiB is
-- the largest file that a project import takes. A field of one line is
-- shaped whole at each change and holds no more than LINETEXT.
const TEXT int = 4194304

const LINETEXT int = 65536

-- The rows of a field of many lines at most: as many as a list of them
-- can be high (LONGEST). How many such fields have their rows kept: those
-- in view, a composer and an editor beside it. Any more that are in view
-- share one table. A field that has left the description can give its
-- table to another. WANTS is of how many fields the room is known (roomed):
-- those the layout can be asked about in one description.
const ROWS int = 1048576

const KEPT int = 4
const WANTS int = 8

-- What a field is, std.ui.Field's flags: MULTI has many lines, wrapped
-- at its width, where a field has one; ENTER, of a MULTI field, has
-- Enter submit and Shift-Enter break the line, where Enter breaks it
-- and Cmd-Enter submits; SECRET is drawn as dots, nothing of it shaped
-- or said, and keeps no undo step. A secret is one line: bind ends a
-- program whose field is both MULTI and SECRET.
const MULTI u32 = 1

const ENTER u32 = 2
const SECRET u32 = 4

-- What a key came to (key): PASS, not the field's; QUIET, the field's
-- and nothing to show for it; CHANGED, the text or the selection is
-- another; SUBMIT; and COPY, CUT and PASTE, which are the caller's to
-- do with the program's clipboard.
const PASS int = 0

const QUIET int = 1
const CHANGED int = 2
const SUBMIT int = 3
const COPY int = 4
const CUT int = 5
const PASTE int = 6
const SHIFT u32 = scene.MOD_SHIFT
const CTRL u32 = scene.MOD_CTRL
const ALT u32 = scene.MOD_ALT
const META u32 = scene.MOD_META

-- A row: bytes start..end of its field's text.
type Row = rec start u32, end u32, pending bool

-- A measured row starts at pos. An estimated row is within rows past
-- the beginning of its paragraph, since its exact first byte is unknown.
type RowPlace = rec pos int, within int

-- The field worked on: whose it is (std.ui.Field's id), what it is,
-- which version of the program's text it has (std.ui.Field's), its
-- text's length and the most it may be, the selection, the x the moves
-- up and down began at in font units, -1 for none, how far a single
-- line is scrolled, in 64ths of a unit, its weight, its room in 64ths
-- of a unit, 0 for no room known, in which a field of many lines wraps
-- and a single line keeps its head in view, its row count and retained table slot,
-- its padding in units, how far its rows are scrolled up, and whether
-- its head moved since bind, which the caller brings into view.
type Editing = rec
  key u64,
  flags u32,
  version u64,
  len int,
  limit int,
  anchor int,
  head int,
  upstream bool,
  goal int,
  scrollx int,
  coord int,
  room int,
  rows int,
  slot int,
  restore bool,
  top RowPlace,
  padx int,
  pady int,
  scrolly int,
  moved bool

global ed Editing = Editing { }
global bound bool = false

-- All row tables are in one buffer, since a program has few data stacks.
-- Each kept field has a range of it (Laid), made longer by moving it to the
-- end (hold). The ranges fill the first used rows with gaps between them,
-- which bind closes (gather). Paragraphs being laid out have their rows
-- from there on (fresh) until the next layout.
global tables buffer Row

global used int = 1

-- Where the bound field's rows begin. The one row of a single line is the
-- first of the buffer and belongs to whichever line is bound.
global table int

fn rowat r int -> Row = tables[table + r]
fn fresh i int -> Row = tables[used + i]

-- The background layout budget in bytes for one frame. A single larger
-- paragraph can use a frame of its own.
const SLICE int = 4096

global framebudget int
global frameid int
global morelayout bool

-- Whose rows are kept (laid): the field's id, the description that came to it
-- last, and what its rows were laid out for: the text, by its version
-- and its length, the room and the weight. want is the room the layout
-- gave the field in that description, which the next lays its rows out
-- for.
-- A pending paragraph occupies one or more identical placeholder rows.
-- Their number estimates its height. Its bytes are shaped together when
-- it enters the view, or in a later description's slice.
type Laid = rec
  id u64,
  stamp int,
  version u64,
  len int,
  room int,
  coord int,
  rows int,
  pending int,
  measuredbytes int,
  measuredrows int,
  started int,
  shiftframe int,
  shift int,
  off int,
  space int

-- Four kept tables and the one that other fields in view share.
global laid arr 5 Laid = arr 5 Laid

-- The room the layout last gave a field, in units, by the field's id,
-- and the description that told it last: of WANTS fields, the one told
-- longest ago making way for another. Apart from the rows kept, so
-- that a field whose rows made way is still laid out for its room.
type Want = rec
  id u64,
  room int,
  height int,
  stamp int

global wants arr 8 Want = arr 8 Want
global nextid u64 = 0

-- An em and a line's height: the kit's one size (std.ui.latin).
const EM64 int = 880

const LINE int = 16

fn shaped s str -> std.text.Run = latin.shaperun s ed.coord
fn least a int, b int -> int = if a < b then a else b
fn most a int, b int -> int = if a > b then a else b

-- ---- Positions ----

-- A multiline field can contain program-written Unicode separators.
-- A single line retains its LF boundary for word navigation.
fn separator t str, i int -> int = if ed.flags & MULTI != 0 then std.text.line_break.separator t i else if t[i] == 10 then 1 else 0

-- Start of the paragraph containing i. An offset inside a separator
-- still belongs to its preceding paragraph.
fn parastart t view byte, i int -> int = {
  let text = t[0..ed.len]
  if ed.flags & MULTI != 0 then return std.text.paragraphstart text i
  var p = i
  while p > 0 {
    p = p - 1
    let n = separator text p
    if n > 0 && p + n <= i then return p + n
  }
  0
}

-- The position a grapheme after i, and the one a grapheme before it.
-- A grapheme ends at a line feed (std.text.nextstop), so the one after
-- is found without the paragraph's end; the one before is found from
-- the nearest edge before i that is one whatever is before it
-- (std.text.prevstop): a code point or two back in text of letters,
-- and as far as a grapheme or a run of regional indicators is long.
fn nextat t view byte, i int -> int = {
  if i >= ed.len then return ed.len
  let n = if t[i] == 10 then 1 else std.text.nextstop t[i..ed.len] 0
  i + n
}

fn prevat t view byte, i int -> int = {
  if i <= 0 then return 0
  if t[i - 1] == 10 then {
    if ed.flags & MULTI != 0 && i >= 2 && t[i - 2] == 13 then return i - 2
    return i - 1
  }
  let p, _ = std.text.prevstop t[0..i] i
  p
}

-- The end of the word that ends first after i, the text's end for none:
-- what is between is passed over. A secret field's text is one word,
-- so that no move says where its words are.
fn wordend t view byte, i int -> int = {
  if ed.flags & SECRET != 0 then return ed.len
  var p = i
  var before = -2
  while p < ed.len && !std.text.inword t[0..ed.len] p before {
    before = p
    p = nextat t p
  }
  while p < ed.len && std.text.inword t[0..ed.len] p before {
    before = p
    p = nextat t p
  }
  p
}

-- The start of the word that starts last before i, 0 for none.
fn wordstart t view byte, i int -> int = {
  if ed.flags & SECRET != 0 then return 0
  var stop = i
  while stop > 0 {
    let p0 = parastart t stop
    let a, _ = std.text.lastword t[0..ed.len] p0 stop false (ed.flags & MULTI != 0)
    if a >= 0 then return a
    if p0 == 0 then return 0
    stop = prevat t p0
  }
  0
}

-- The word position i of the field is in, or after: its start and its
-- end; where i is in none, the one grapheme at i.
fn wordat t view byte, i int -> int, int = {
  if ed.flags & SECRET != 0 then return 0, ed.len
  let a, b = std.text.wordspan t[0..ed.len] i
  a, b
}

-- ---- Rows ----
-- Paragraphs are shaped PIECE bytes at a time, since a shaped byte takes 64
-- bytes of memory. The rows that end within SEAM glyphs of a piece's end are
-- laid out again with the next, since a line break can depend on what follows.
const PIECE int = 65536

const SEAM int = 64

-- The rows of s, paragraphs of the field's text, into fresh from its row off,
-- their places from the start of s: how many, -1 when a field has room for no
-- more.
fn wrapped s str, off int -> int = {
  var count = 0
  var a = 0
  while true {
    let b, after = std.text.line_break.paragraph s a
    if ed.flags & MULTI == 0 || ed.room <= 0 || b == a then {
      if count == ROWS then return -1
      lay (off + count) Row { u32 a, u32 b, false }
      count = count + 1
    } else {
      var base = a
      while base < b {
        let to = piece s base b
        var r = shaped s[base..to]
        let marks = latin.breakmap r.source
        var first = 0
        var start = base
        while first < r.glyphs.len {
          let end, next = latin.wrap r marks first (ed.room / 64)
          start = base + r.glyphs[first].cluster
          if next + SEAM > r.glyphs.len && to < b && first > 0 then break
          if count == ROWS then return -1
          lay (off + count) Row { u32 start, u32 (if end >= r.glyphs.len then to else base + r.glyphs[end].cluster), false }
          count = count + 1
          start = to
          first = next
        }
        base = start
      }
    }
    if b >= s.len then break
    a = after
  }
  count
}

-- Where the piece of a paragraph that starts at from ends: at the
-- paragraph's end b, or between two graphemes unless one fills the piece.
fn piece s str, base int, b int -> int = {
  if b - base <= PIECE then return b
  let to, _ = std.text.prevstop s[base..b] PIECE
  base + (if to > 0 then to else PIECE)
}

-- ---- The row tables ----

fn lay i int, row Row = {
  let place = used + i
  if place < tables.len then tables[place] = row else push tables row
}

-- Room for n rows in the bound field's table, twice what it had at the
-- least, so that a growing text moves it seldom. The work rows after used
-- stay where they are and the new range is after them. Returns where they are.
fn hold n int, work int -> int = {
  let cache = ref laid[ed.slot]
  let base = used
  if n <= cache.space then return base
  let space = least ROWS (most (most 256 n) (2 * cache.space))
  let place = used + work
  let end = place + space
  while tables.len < end { push tables Row { } }
  for i in 0..ed.rows { tables[place + i] = rowat i }
  cache.off = place
  cache.space = space
  used = end
  table = place
  base
}

-- Close the gaps once they are more than half of the buffer, and with them
-- what a field that became shorter no longer needs. No field is bound and no
-- work is in progress.
fn gather = {
  var kept = 0
  for k in 0..KEPT + 1 { kept = kept + needed k }
  if used - kept <= most 4096 kept then return
  var to = 1
  for _ in 0..KEPT + 1 {
    var next = -1
    for k in 0..KEPT + 1 {
      if laid[k].space > 0 && laid[k].off >= to && (next < 0 || laid[k].off < laid[next].off) then next = k
    }
    if next < 0 then break
    let base = laid[next].off
    if base > to then { for i in 0..laid[next].rows { tables[to + i] = tables[base + i] } }
    laid[next].space = needed next
    laid[next].off = to
    to = to + laid[next].space
  }
  used = to
}

fn needed k int -> int = least laid[k].space (2 * laid[k].rows)

-- The row of the field that position i is on: the last that starts at or
-- before it, and the one before that when i is where a row was wrapped
-- inside a word and before is asked for.
fn rowof i int, before bool -> int = {
  var lo = 0
  var hi = ed.rows - 1
  while lo < hi {
    let mid = (lo + hi + 1) / 2
    if int (rowat mid).start <= i then lo = mid else hi = mid - 1
  }
  if before && lo > 0 && int (rowat lo).start == i && int (rowat (lo - 1)).end == i then return lo - 1
  lo
}

-- The field's rows made anew, all of them: its width or its text's shape
-- is another. More rows than a field has are not made: the last row
-- then runs to the text's end, line feeds and all, and shows what one
-- row shows of it.
fn wraps t view byte = {
  let f = ref ed
  var n = wrapped t[0..f.len] 0
  let whole = n >= 0
  if !whole then n = ROWS
  f.rows = 0
  let base = hold n n
  for i in 0..n { tables[table + i] = tables[base + i] }
  if !whole then tables[table + n - 1].end = u32 f.len
  f.rows = n
}

-- ---- Edits ----

-- How many edits were made here, to any field's text, a key's, a
-- paste's and an undo's alike: a program that waits for an answer
-- about a field, a clipboard's, knows by it that no text is another
-- than it was when it asked (its own writes it knows).
global edits int = 0

-- Whether s is text a field holds: UTF-8, no control of either block
-- but the line feed of a multi-line field and the tab, and neither of
-- the two separators that end a line where a line feed is not meant
-- (U+2028, U+2029).
fn holds s str -> bool = {
  var b = 0
  while b < s.len {
    let cp, n = std.text.codepoint s b
    if cp == 0xFFFFFFFF || cp >= 127 && cp < 160 || cp == 0x2028 || cp == 0x2029 then return false
    if cp < 32 && cp != 9 && (cp != 10 || ed.flags & MULTI == 0) then return false
    b = b + n
  }
  true
}

-- Whether replacing lo..hi with s fits the program's array. New input
-- also passes holds. Undo can restore bytes the program supplied.
fn takes lo int, hi int, s str -> bool = {
  let f = ref ed
  let length = f.len - (hi - lo) + s.len
  (length <= f.limit || s.len == 0) && length <= TEXT
}

-- Start with one estimate per paragraph. For a short field the ordinary
-- layout already fits one slice. Without a width it only finds paragraph boundaries.
fn startrows t view byte = {
  let cache = ref laid[ed.slot]
  cache.pending = 0
  cache.measuredbytes = 0
  cache.measuredrows = 0
  cache.started = frameid
  if ed.slot == KEPT || ed.len <= SLICE || ed.room == 0 then {
    wraps t
    return
  }
  ed.rows = 0
  let n = indexed t[0..ed.len]
  if n < 0 then {
    wraps t
    return
  }
  let base = hold n n
  for i in 0..n {
    tables[table + i] = tables[base + i]
    if (rowat i).pending then cache.pending = cache.pending + 1
  }
  ed.rows = n
}

-- A row for each paragraph of s into fresh, pending unless it is empty, as
-- wrapped lays the rows themselves.
fn indexed s str -> int = {
  var count = 0
  var start = 0
  while true {
    if count == ROWS then return -1
    let end, next = std.text.line_break.paragraph s start
    lay count Row { u32 start, u32 end, end > start }
    count = count + 1
    if end == s.len then break
    start = next
  }
  count
}

fn placeof r int -> RowPlace = {
  let row = rowat r
  var first = r
  if row.pending then {
    while first > 0 && (rowat (first - 1)).start == row.start { first = first - 1 }
  }
  RowPlace { int row.start, r - first }
}

-- Recover a saved row when its paragraph or the whole table is exact.
fn placed t view byte, p RowPlace -> int = {
  let pos = least ed.len p.pos
  let first = rowof pos false
  if p.within == 0 then return first
  let end, _ = std.text.line_break.paragraph t[0..ed.len] pos
  least (rowof end true) (first + p.within)
}

-- Replace the estimates for one paragraph with its exact rows. Return
-- the change in the number of rows above the viewport's anchor.
-- The last legal row takes the entire suffix. Only a layout from
-- the start can place that boundary when the estimates reach it.
fn measure t view byte, r int, anchor int -> int = {
  let row = rowat r
  assert row.pending
  var first = r
  while first > 0 && (rowat (first - 1)).start == row.start { first = first - 1 }
  var last = r + 1
  while last < ed.rows && (rowat last).start == row.start { last = last + 1 }
  let n = int (row.end - row.start)
  let count = wrapped t[int row.start..int row.end] 0
  let change = count - (last - first)
  let cache = ref laid[ed.slot]
  if count < 0 || ed.rows + change >= ROWS then {
    let place = placeof anchor
    cache.pending = 0
    wraps t
    return placed t place - anchor
  }
  let base = hold (ed.rows + change) count
  if change > 0 then {
    var j = ed.rows
    while j > last {
      j = j - 1
      tables[table + j + change] = rowat j
    }
  } else if change < 0 then {
    for j in last..ed.rows { tables[table + j + change] = rowat j }
  }
  for j in 0..count {
    let made = tables[base + j]
    tables[table + first + j] = Row { row.start + made.start, row.start + made.end, false }
  }
  ed.rows = ed.rows + change
  cache.pending = cache.pending - 1
  cache.measuredbytes = cache.measuredbytes + n
  cache.measuredrows = cache.measuredrows + count
  if last <= anchor then return change
  if first <= anchor then return least 0 (first + count - 1 - anchor)
  0
}

-- Wrap the pending paragraphs of rows lo..hi and estimate the others again, in
-- one pass over all rows, since a long text has too many to move for each
-- paragraph. Keep the same row within the paragraph at the top of the view.
fn estimates t view byte, anchor int, lo int, hi int -> int = {
  let cache = ref laid[ed.slot]
  if cache.pending == 0 then return anchor
  var i = 0
  var out = 0
  var top = anchor
  while i < ed.rows {
    let row = rowat i
    let bytes = int (row.end - row.start)
    let near = row.pending && i >= lo && i < hi
    var end = i + 1
    var count = 1
    if row.pending then {
      while end < ed.rows && (rowat end).start == row.start { end = end + 1 }
      if near then count = wrapped t[int row.start..int row.end] out else if cache.measuredbytes == 0 then count = end - i else count = most 1 ((bytes * cache.measuredrows + cache.measuredbytes - 1) / cache.measuredbytes)
    }
    if count < 0 || out + count >= ROWS then {
      let place = placeof anchor
      cache.pending = 0
      wraps t
      return placed t place
    }
    if i <= anchor && anchor < end then top = out + least (count - 1) (anchor - i)
    if near then {
      for j in 0..count {
        let made = tables[used + out + j]
        tables[used + out + j] = Row { row.start + made.start, row.start + made.end, false }
      }
      cache.pending = cache.pending - 1
      cache.measuredbytes = cache.measuredbytes + bytes
      cache.measuredrows = cache.measuredrows + count
    } else for j in 0..count {
      lay (out + j) row
    }
    out = out + count
    i = end
  }
  let base = hold out out
  for j in 0..out { tables[table + j] = tables[base + j] }
  ed.rows = out
  top
}

-- The rows around the view whose pending paragraphs the frame's budget can
-- wrap, the nearest first.
fn slice top int, visible int -> int, int = {
  var left = top - OVERSCAN - 1
  var right = top + visible + OVERSCAN
  loop {
    while left >= 0 && !(rowat left).pending { left = left - 1 }
    while right < ed.rows && !(rowat right).pending { right = right + 1 }
    if framebudget <= 0 || left < 0 && right >= ed.rows then break
    let above = left >= 0 && (right >= ed.rows || top - left <= right - top - visible)
    let row = rowat (if above then left else right)
    let bytes = int (row.end - row.start) + 1
    if bytes > framebudget && framebudget < SLICE then break
    framebudget = framebudget - bytes
    if above then {
      while left >= 0 && (rowat left).start == row.start { left = left - 1 }
    } else while right < ed.rows && (rowat right).start == row.start {
      right = right + 1
    }
  }
  left + 1, right
}

-- Layout the viewport (including the list's overscan), then spend the
-- remaining frame budget on its nearest paragraphs. A whole paragraph
-- is the unit, even when it alone exceeds the budget.
-- Only the measured tail tells whether a saved source row is
-- too near the bottom to start the viewport.
fn viewport t view byte, off int, high int -> int = {
  let cache = ref laid[ed.slot]
  var requested = off
  let restored = ed.restore
  ed.restore = false
  if restored then {
    let r = rowof (least ed.len ed.top.pos) false
    if (rowat r).pending then { let _ = measure t r r }
    requested = placed t ed.top * LINE + off % LINE
  }
  let bottom = most 0 (ed.rows * LINE - high)
  if cache.pending == 0 then return least requested bottom
  let offset = if restored then requested else least requested bottom
  var fraction = offset % LINE
  var top = least (ed.rows - 1) (offset / LINE)
  let visible = (high + LINE - 1) / LINE + 1
  loop {
    var i = most 0 (top - OVERSCAN)
    while i < least ed.rows (top + visible + OVERSCAN) {
      if (rowat i).pending then {
        top = top + measure t i top
        i = most 0 (top - OVERSCAN)
      } else i = i + 1
    }
    let end = most 0 (ed.rows * LINE - high)
    if top * LINE + fraction <= end then break
    top = end / LINE
    fraction = end % LINE
  }
  if cache.started != frameid then {
    let lo, hi = slice top visible
    top = estimates t top lo hi
  } else top = estimates t top 0 0
  if cache.pending > 0 then morelayout = true
  top * LINE + fraction
}

-- Measure the paragraph containing an input target and keep the same
-- source row at the top. Return the actual row corresponding to the
-- requested row within the estimated paragraph.
fn resolve t view byte, r int -> int = {
  if !(rowat r).pending then return r
  let place = placeof r
  let anchor = least (ed.rows - 1) (most 0 (ed.scrolly / LINE))
  let delta = measure t r anchor
  ed.scrolly = most 0 (ed.scrolly + delta * LINE)
  placed t place
}

fn headready t view byte = { let _ = resolve t (headrow ()) }

-- Bytes lo..hi of the field become s, and its rows follow: false, and
-- nothing changed, when the field does not take it (takes). lo and hi
-- are positions. The selection is left to the caller, which knows what
-- the edit was; a drag of the field ends, its press's positions being
-- of the text as it was. The paragraphs the edit is in are laid out
-- anew, and all of the text when its rows are as many as a field has,
-- or would be: the last row then holds the rest (wraps). A field of one
-- line has one row, all of its text, a line feed its program wrote
-- into it too. Of paragraphs of over a PIECE together only the first is
-- wrapped here, since the view can begin in it, and viewport wraps the others
-- as it needs them. What a shorter text leaves after its end is
-- erased.
-- An edit can join an existing CR to an LF brought beside it. Include
-- both sides of that join when replacing the affected paragraph rows.
fn splice t view byte, lo int, hi int, s str -> bool = {
  let f = ref ed
  assert lo >= 0 && lo <= hi && hi <= f.len
  let length = f.len - (hi - lo) + s.len
  if !takes lo hi s then return false
  edits = edits + 1
  if dragof == ed.key then dragging = 0
  let cr = f.flags & MULTI != 0 && lo > 0 && t[lo - 1] == 13
  let lf = hi < f.len && t[hi] == 10
  let p0 = parastart t (if cr then lo - 1 else lo)
  let joins = lf && (if s.len > 0 then s[s.len - 1] == 13 else cr)
  let oldend, _ = std.text.line_break.paragraph t[0..f.len] (if joins then hi + 1 else hi)
  let delta = s.len - (hi - lo)
  let n = oldend + delta - p0
  var r0 = rowof p0 false
  while r0 > 0 && (rowat (r0 - 1)).start == u32 p0 { r0 = r0 - 1 }
  let r1 = rowof oldend true
  let kept = f.rows - (r1 + 1)
  let full = f.rows == ROWS
  if delta > 0 then {
    var j = f.len
    while j > hi {
      j = j - 1
      t[j + delta] = t[j]
    }
  } else if delta < 0 then {
    for j in hi..f.len { t[j + delta] = t[j] }
  }
  for j in 0..s.len { t[lo + j] = s[j] }
  if delta < 0 then erasebytes t[length..f.len]
  f.len = length
  if f.flags & MULTI == 0 then {
    tables[table] = Row { 0, u32 length, false }
    return true
  }
  let cache = ref laid[f.slot]
  let later = f.slot < KEPT && f.room > 0 && n > PIECE
  let count = if full then -1 else if later then indexed t[p0..p0 + n] else wrapped t[p0..p0 + n] 0
  if count < 0 || r0 + count + kept >= ROWS then {
    cache.pending = 0
    wraps t
    return true
  }
  let base = hold (r0 + count + kept) count
  if cache.pending > 0 then {
    for j in r0..r1 + 1 {
      let row = rowat j
      if row.pending && (j == r0 || row.start != (rowat (j - 1)).start) then cache.pending = cache.pending - 1
    }
  }
  let shift = r0 + count - (r1 + 1)
  if shift > 0 then {
    var j = f.rows
    while j > r1 + 1 {
      j = j - 1
      tables[table + j + shift] = Row { u32 (int (rowat j).start + delta), u32 (int (rowat j).end + delta), (rowat j).pending }
    }
  } else {
    for j in r1 + 1..f.rows {
      tables[table + j + shift] = Row { u32 (int (rowat j).start + delta), u32 (int (rowat j).end + delta), (rowat j).pending }
    }
  }
  for j in 0..count {
    let made = tables[base + j]
    tables[table + r0 + j] = Row { u32 (int made.start + p0), u32 (int made.end + p0), made.pending }
    if made.pending then cache.pending = cache.pending + 1
  }
  f.rows = r0 + count + kept
  if later then {
    cache.started = frameid
    if (rowat r0).pending then { let _ = measure t r0 r0 }
  }
  true
}

-- Position p of the field where it is a grapheme's edge, and the first
-- such edge after it where it is inside one: where an edit left it
-- before a mark that joins what was put in, or where a program wrote
-- it, inside a character's bytes too. Two ASCII bytes have an edge
-- between them, a field having no carriage return.
fn snap t view byte, p int -> int = {
  let f = ref ed
  if p <= 0 || p >= f.len then return p
  if t[p] < 128 && t[p - 1] < 128 then {
    if f.flags & MULTI != 0 && t[p - 1] == 13 && t[p] == 10 then return p + 1
    return p
  }
  var q = p
  while q > 0 && p - q < 3 && t[q] & 192 == 128 { q = q - 1 }
  let e = nextat t (prevat t q)
  if e < p then nextat t e else e
}

-- ---- Undo ----

-- The steps that undo the edits made here, of all the window's fields
-- in the order they were made: a field's steps are there while it has
-- no keys, and an undo in a field takes out that field's last. A step
-- is an edit, not a copy of the text: whose it is (key, 0 for a step
-- that is no more), the version of the program's text it was made in,
-- where it was made, the bytes it took out and the bytes it put in, in
-- undone from off, the selection before and after, and whether it was
-- undone, which a redo does again: of a field's steps the undone ones
-- are its last. A step is of the text the kit left: one made in
-- another version than the field has now is of a text the program has
-- set since, undoes nothing and goes at the field's next edit, as its
-- undone steps do. The steps' bytes are undone's first top, one step's
-- after another's. A step the bytes or the steps have no room for
-- takes the oldest steps' room, whichever fields' they are; one larger
-- than all of it is not kept, and none of its field is then. The
-- bytes of a step that goes are erased.
type Step = rec
  key u64,
  version u64,
  pos int,
  out int,
  put int,
  off int,
  anchor0 int,
  head0 int,
  anchor1 int,
  head1 int,
  typed bool,
  undone bool

const STEPS int = 64
const UNDO int = 2 * TEXT

global undo arr 64 Step = arr 64 Step
global undone buffer byte
global steps int = 0
global top int = 0

-- When the last typed character came, by the key's clock, and whether
-- it was a space: typing is one step while it goes on within GROUP
-- nanoseconds a character, a word and the spaces after it.
const GROUP u64 = 350000000

global typedat u64 = 0
global typedspace bool = false
global typing bool = false

-- The steps without those that are no more (key 0), their bytes moved
-- down to be one after another's and what that leaves erased.
fn pack = {
  var n = 0
  var free = 0
  for j in 0..steps {
    if undo[j].key != 0 then {
      let size = undo[j].out + undo[j].put
      let off = undo[j].off
      if off != free then { for b in 0..size { undone[free + b] = undone[off + b] } }
      undo[n] = undo[j]
      undo[n].off = free
      n = n + 1
      free = free + size
    }
  }
  erasebytes undone[free..top]
  steps = n
  top = free
}

-- Room for n bytes in undone.
fn make n int = { while undone.len < n { push undone 0 } }

-- The steps of field key are no more: all of them, or, when only stale
-- is asked, the undone ones and those of another version than version.
fn forget key u64, version u64, stale bool = {
  var any = false
  for j in 0..steps {
    if undo[j].key == key && (!stale || undo[j].undone || undo[j].version != version) then {
      undo[j].key = 0
      any = true
    }
  }
  if any then pack ()
}

-- The step being typed is whole: the next typed character starts one.
fn settle = { typing = false }

-- Whether the step being typed is field key's: what a field that lost
-- the keys settles.
fn typingin key u64 -> bool = typing && steps > 0 && undo[steps - 1].key == key

-- The field's selection, which is the person's, replaced by s, as a step
-- that undoes: false, and nothing changed, the steps neither, when the
-- field does not take it (takes). typed is a character of a key, which
-- joins the step being typed when that is the last step made and this
-- field's. A SECRET field keeps no step: its text is nowhere but in the
-- field. The field's undone steps, and those of a text the program has
-- set since, go first. The removed bytes are read before the text
-- moves. Room: the oldest steps go while the bytes or the steps are
-- short, all but the one a typed character joins. The caret is after
-- what was put in, at a grapheme's edge (snap).
fn edit t view byte, lo int, hi int, s str, typed bool, time u64 -> bool = {
  let f = ref ed
  if !takes lo hi s || !holds s then return false
  let anchor0 = f.anchor
  let head0 = f.head
  let out = hi - lo
  var join = false
  if typed && typing && steps > 0 && out == 0 then {
    let last = ref undo[steps - 1]
    let late = time < typedat || time - typedat >= GROUP
    let word = typedspace && s.len > 0 && s[0] != 32 && s[0] != 10
    let here = last.key == f.key && last.version == f.version && !last.undone
    join = here && last.typed && last.pos + last.put == lo && !late && !word
  }
  if !join then forget f.key f.version true
  let need = if join then s.len else out + s.len
  let stay = if join then 1 else 0
  var keep = f.flags & SECRET == 0
  if keep then {
    var gone = 0
    while gone < steps - stay && (top - (if gone == 0 then 0 else undo[gone].off) + need > UNDO || !join && steps - gone == STEPS) {
      gone = gone + 1
    }
    if gone > 0 then {
      for j in 0..gone { undo[j].key = 0 }
      pack ()
    }
    keep = top + need <= UNDO
  }
  if keep then make (top + need)
  if keep && !join then { for b in 0..out { undone[top + b] = t[lo + b] } }
  let went = splice t lo hi s
  assert went
  f.anchor = snap t (lo + s.len)
  f.head = f.anchor
  f.upstream = false
  f.goal = -1
  if !keep then {
    forget f.key 0 false
    typing = false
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
    undo[steps] = Step { f.key, f.version, lo, out, s.len, top, anchor0, head0, f.anchor, f.head, typed, false }
    steps = steps + 1
  }
  top = top + need
  typing = typed
  if typed then {
    typedat = time
    typedspace = s.len > 0 && (s[s.len - 1] == 32 || s[s.len - 1] == 10)
  }
  true
}

-- The field's last step that is in its text taken out of it, or its
-- first that was undone done again: false when there is none, or when
-- it is of another version of the text than the field has, which the
-- program set since. A step that does not fit the text is of a text
-- the program wrote without saying so (std.ui.Field's version): the
-- field's steps are no more. One that fits such a text is done all
-- the same, and the selection it had is kept within the text, on
-- graphemes' edges.
fn undoes t view byte, again bool -> bool = {
  typing = false
  let f = ref ed
  var k = -1
  for j in 0..steps {
    if undo[j].key == f.key && undo[j].undone == again && (k < 0 || !again) then k = j
  }
  if k < 0 || undo[k].version != f.version then return false
  let s = ref undo[k]
  let there = if again then s.out else s.put
  let bytes = if again then undone[s.off + s.out..s.off + s.out + s.put] else undone[s.off..s.off + s.out]
  if s.pos + there > f.len || !splice t s.pos (s.pos + there) bytes then {
    forget f.key 0 false
    return false
  }
  f.anchor = snap t (least f.len (if again then s.anchor1 else s.anchor0))
  f.head = snap t (least f.len (if again then s.head1 else s.head0))
  s.undone = !again
  f.upstream = false
  f.goal = -1
  true
}

-- ---- Where things are ----

-- How far a secret field's dots are apart, and what a row's end is
-- drawn wider by when a selection goes on past its line feed, in 64ths
-- of a unit.
const DOT int = 512

const STUB int = 256

-- How many graphemes bytes a..b of the field are. A secret's dots are
-- placed by this count where another field's text is shaped.
fn graphemes t view byte, a int, b int -> int = {
  var n = 0
  var p = a
  while p < b {
    p = nextat t p
    n = n + 1
  }
  n
}

-- What is shaped of row r. At the limit of rows the last one holds the rest of
-- the text, of which a piece is more than any view shows.
fn inrow t view byte, r int -> str = {
  let row = rowat r
  let s = t[0..ed.len]
  s[int row.start..piece s (int row.start) (int row.end)]
}

-- The x of position i on row r of the field, in font units from where the
-- row's text starts.
fn xat t view byte, r int, i int -> int = {
  let row = rowat r
  if ed.flags & SECRET != 0 then return tofont (DOT * graphemes t (int row.start) i)
  var run = shaped (inrow t r)
  std.text.caretx run (least (i - int row.start) run.source.len)
}

-- The position on row r of the field whose edge is nearest x, and the
-- position of the grapheme x is on, -1 for past the row's text.
fn hit t view byte, r int, x int -> int, int = {
  let row = rowat r
  let a = int row.start
  let b = int row.end
  if ed.flags & SECRET != 0 then {
    let n = graphemes t a b
    let x64 = to64 x
    let k = least n (most 0 ((x64 + DOT / 2) / DOT))
    var p = a
    for _ in 0..k { p = nextat t p }
    let under = if x64 < 0 || x64 >= n * DOT then -1 else if k * DOT > x64 then prevat t p else p
    return p, under
  }
  var run = shaped (inrow t r)
  let p = a + std.text.hitbyte run x
  if x < 0 || x >= run.advance then return p, -1
  let under = if std.text.caretx run (p - a) > x then prevat t p else p
  p, under
}

-- x in 64ths of a unit as font units of the field, and back.
fn tofont x int -> int = if EM64 > 0 then x * std.text.face.units / EM64 else 0

fn to64 x int -> int = (x * EM64 + (if x < 0 then -std.text.face.units / 2 else std.text.face.units / 2)) / std.text.face.units

-- The row the head of the field is on.
fn headrow -> int = rowof ed.head ed.upstream

-- Where the head's row ends, or the head itself when it is past that,
-- among the spaces that hang off the row's edge.
fn headend -> int = most ed.head (int (rowat (headrow ())).end)

-- The field scrolled the least that shows its head: a single line left
-- and right, the rows of a multi-line field up and down.
fn reveal t view byte = {
  let f = ref ed
  f.moved = true
  if f.flags & MULTI != 0 || f.room <= 0 then return
  let r = headrow ()
  let x = to64 (xat t r f.head)
  let wide = to64 (xat t r (int (rowat r).end)) + 64
  if x < f.scrollx then f.scrollx = x
  if x + 64 > f.scrollx + f.room then f.scrollx = x + 64 - f.room
  f.scrollx = most 0 (least f.scrollx (wide - f.room))
}

-- ---- The selection ----

-- The head of the field to position p; the anchor too, unless the
-- selection is being extended. What was typed is a step of its own
-- from here.
fn move t view byte, p int, extend bool = {
  let f = ref ed
  f.head = p
  if !extend then f.anchor = p
  f.upstream = false
  f.goal = -1
  settle ()
  reveal t
}

-- The head a row up or down, at the x it had when the moves up and down
-- began: from the first row to the text's start and from the last to
-- its end.
fn vertical t view byte, down bool, extend bool = {
  headready t
  let near = headrow () + (if down then 1 else -1)
  if near >= 0 && near < ed.rows then { let _ = resolve t near }
  let f = ref ed
  let r = headrow ()
  if f.goal < 0 then f.goal = xat t r f.head
  let goal = f.goal
  var p = 0
  var up = false
  if down && r == f.rows - 1 then p = f.len else if !down && r == 0 then p = 0 else {
    let to = if down then r + 1 else r - 1
    let q, _ = hit t to goal
    p = q
    up = to + 1 < f.rows && int (rowat to).end == p && int (rowat (to + 1)).start == p
  }
  f.head = p
  if !extend then f.anchor = p
  f.upstream = up
  f.goal = goal
  settle ()
  reveal t
}

-- The head to its row's start or its end. At the end of a row wrapped
-- inside a word it stays on that row.
fn rowedge t view byte, end bool, extend bool = {
  headready t
  let f = ref ed
  let r = headrow ()
  let p = if end then headend () else int (rowat r).start
  move t p extend
  f.upstream = end && r + 1 < f.rows && int (rowat (r + 1)).start == p
  reveal t
}

-- ---- Keys ----

-- The logical keys a field reads.
const KEY_ESC u32 = scene.KEY_NAMED + 1

const KEY_BACKSPACE u32 = scene.KEY_NAMED + 14
const KEY_TAB u32 = scene.KEY_NAMED + 15
const KEY_ENTER u32 = scene.KEY_NAMED + 28
const KEY_KPENTER u32 = scene.KEY_NAMED + 96
const KEY_HOME u32 = scene.KEY_NAMED + 102
const KEY_UP u32 = scene.KEY_NAMED + 103
const KEY_LEFT u32 = scene.KEY_NAMED + 105
const KEY_RIGHT u32 = scene.KEY_NAMED + 106
const KEY_END u32 = scene.KEY_NAMED + 107
const KEY_DOWN u32 = scene.KEY_NAMED + 108
const KEY_DELETE u32 = scene.KEY_NAMED + 111
const KEY_A u32 = 97
const KEY_B u32 = 98
const KEY_C u32 = 99
const KEY_D u32 = 100
const KEY_E u32 = 101
const KEY_F u32 = 102
const KEY_H u32 = 104
const KEY_K u32 = 107
const KEY_N u32 = 110
const KEY_P u32 = 112
const KEY_V u32 = 118
const KEY_X u32 = 120
const KEY_Z u32 = 122

-- The field's selection deleted, or with none what a deletion's key
-- reaches from the head to position p: a step of its own.
fn delete t view byte, p int, time u64 -> int = {
  let f = ref ed
  let lo = if f.anchor != f.head then least f.anchor f.head else least p f.head
  let hi = if f.anchor != f.head then most f.anchor f.head else most p f.head
  settle ()
  if lo == hi then return QUIET
  if !edit t lo hi "" false time then return QUIET
  settle ()
  reveal t
  CHANGED
}

-- A key pressed, or repeated, while the field has the keys, at time by
-- the key's clock: what it came to. PASS is a key that is not the
-- field's and did nothing to it: Tab, Escape, and any chord the table
-- below does not have. What becomes of it is the caller's to say
-- (std.ui.latin.field). A chord is its modifiers exactly.
--
--     Left, Right             a grapheme; with a selection, to its end on that side
--     Alt-Left, Alt-Right     to the last word's start, the next word's end
--     Cmd-Left, Cmd-Right     the row's start and end (Home, End; Ctrl-A, Ctrl-E)
--     Up, Down                a row, at the x the moves began at
--     Cmd-Up, Cmd-Down        the text's start and end
--     Shift with any of these extends the selection
--     Backspace, Delete       the selection, else a grapheme (Ctrl-H, Ctrl-D)
--     Alt-Backspace, -Delete  the selection, else to the word's edge
--     Cmd-Backspace, Ctrl-K   the selection, else to the row's start, to its end
--     Cmd-A                   all of it
--     Cmd-C, Cmd-X, Cmd-V     copy, cut, paste: the caller's to do with the program
--     Cmd-Z, Cmd-Shift-Z      undo, redo
--     Enter                   a submit; in a multi-line field a line feed unless it says ENTER
--     Shift-Enter             a line feed in a multi-line field
--     Cmd-Enter               a submit
--     Ctrl-B, F, P, N         Left, Right, Up, Down
fn key t view byte, logical u32, mods u32, text str, time u64 -> int = {
  let f = ref ed
  var c = logical
  var m = mods
  if m == CTRL then {
    match c {
      KEY_B => {
        c = KEY_LEFT
        m = 0
      }
      KEY_F => {
        c = KEY_RIGHT
        m = 0
      }
      KEY_P => {
        c = KEY_UP
        m = 0
      }
      KEY_N => {
        c = KEY_DOWN
        m = 0
      }
      KEY_A => {
        c = KEY_LEFT
        m = META
      }
      KEY_E => {
        c = KEY_RIGHT
        m = META
      }
      KEY_H => {
        c = KEY_BACKSPACE
        m = 0
      }
      KEY_D => {
        c = KEY_DELETE
        m = 0
      }
      KEY_K => {
        headready t
        return delete t (headend ()) time
      }
      _ => return PASS
    }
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
      rowedge t right extend
      return CHANGED
    }
    if chord != 0 && chord != ALT then return PASS
    var p = f.head
    if selected && !extend then p = if right then most f.anchor f.head else least f.anchor f.head else if chord == ALT then p = if right then wordend t p else wordstart t p else p = if right then nextat t p else prevat t p
    move t p extend
    return CHANGED
  }
  if c == KEY_UP || c == KEY_DOWN then {
    if chord == META then {
      move t (if c == KEY_DOWN then f.len else 0) extend
      return CHANGED
    }
    if chord != 0 then return PASS
    vertical t (c == KEY_DOWN) extend
    return CHANGED
  }
  if c == KEY_BACKSPACE || c == KEY_DELETE then {
    let back = c == KEY_BACKSPACE
    if chord == 0 then return delete t (if back then prevat t f.head else nextat t f.head) time
    if chord == ALT && !extend then return delete t (if back then wordstart t f.head else wordend t f.head) time
    if chord == META && back && !extend then {
      headready t
      return delete t (int (rowat (headrow ())).start) time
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
    if !edit t lo hi "\n" false time then return QUIET
    settle ()
    reveal t
    return CHANGED
  }
  if m == META then {
    if c == KEY_A then {
      selectall t
      return CHANGED
    }
    if c == KEY_C then return if selected && f.flags & SECRET == 0 then COPY else QUIET
    if c == KEY_X then return if selected && f.flags & SECRET == 0 then CUT else QUIET
    if c == KEY_V then return PASTE
    if c == KEY_Z then {
      if !undoes t false then return QUIET
      reveal t
      return CHANGED
    }
    return PASS
  }
  if m == META | SHIFT && c == KEY_Z then {
    if !undoes t true then return QUIET
    reveal t
    return CHANGED
  }
  if text.len == 0 then return PASS
  let lo = least f.anchor f.head
  let hi = most f.anchor f.head
  if !edit t lo hi text true time then return QUIET
  reveal t
  CHANGED
}

-- The person's text s in place of the field's selection: a paste. A
-- single-line field drops the line feeds and carriage returns of s, a
-- multi-line field the carriage returns. A text longer than the field
-- has room for goes in as far as it fits, to a code point, and nothing
-- changes when none of it does: what a person types at a field's limit
-- does nothing either, and the characters typed in one turn come as
-- one text. It is a step of its own. False, and nothing changed, when
-- s is not text the field holds, whatever of it the field has room
-- for. Bytes that were gathered without their line ends are erased there.
fn paste t view byte, s str, time u64 -> bool = pasteat t s time (least ed.anchor ed.head) (most ed.anchor ed.head)

-- A decision can replace graphemes before the caret. Keep the source selection
-- in the undo record even when it differs from the replacement range.
-- The bytes without the line ends are put together in undone, past all
-- that the edit itself can write there.
fn pasteat t view byte, s str, time u64, lo int, hi int -> bool = {
  if s.len > TEXT then return false
  var n = 0
  for b in s { if !dropped b then n = n + 1 }
  if n == s.len then return pasted t s time lo hi
  let place = top + hi - lo + n
  make (place + n)
  var to = place
  for b in s {
    if !dropped b then {
      undone[to] = b
      to = to + 1
    }
  }
  let went = pasted t undone[place..to] time lo hi
  if undone.len >= to then erasebytes undone[place..to]
  went
}

fn dropped b byte -> bool = b == 13 || b == 10 && ed.flags & MULTI == 0

fn pasted t view byte, s str, time u64, lo int, hi int -> bool = {
  let f = ref ed
  if !holds s then return false
  var fits = least s.len (most 0 (f.limit - (f.len - (hi - lo))))
  while fits > 0 && fits < s.len && s[fits] & 0xC0 == 0x80 { fits = fits - 1 }
  if fits == 0 && (lo == hi || s.len > 0) then return true
  settle ()
  let went = edit t lo hi s[0..fits] false time
  settle ()
  if !went then return false
  reveal t
  true
}

-- ---- The pointer ----

-- What a drag selects by, which the press that began it says: 1 a
-- grapheme, 2 a word, 3 a paragraph; the selection that press made; and the
-- field it was on. 0 when no press is held, and from when the field's
-- text became another (splice): the press's positions were of the text
-- as it was.
global dragging int = 0

global dragof u64 = 0
global dragversion u64 = 0
global drag0 int = 0
global drag1 int = 0

-- The row and the position of the point x in 64ths of a unit, y in
-- units, of the field's box, padding and all: the row y is on, the first
-- above them and the last below; the position nearest, the text's end
-- below a multi-line field's last row; and the position of the
-- grapheme the point is on, -1 for none.
fn point t view byte, x int, y int -> int, int, int = {
  let f = ref ed
  let top = y - f.pady + f.scrolly
  let r = if top < 0 then 0 else least (f.rows - 1) (top / LINE)
  if f.flags & MULTI != 0 && top >= f.rows * LINE then return r, f.len, -1
  let actual = resolve t r
  let p, under = hit t actual (tofont (x - f.padx * 64 + f.scrollx))
  actual, p, under
}

-- What a drag by words takes at the point: the word the grapheme there
-- is in, the grapheme where it is in none, and past a row's text the
-- last word of the row. All of a secret, which is one word wherever
-- the point is.
fn wordunder t view byte, r int, p int, under int -> int, int = {
  if ed.flags & SECRET != 0 then return 0, ed.len
  if under >= 0 then {
    let a, b = wordat t under
    return a, b
  }
  let start = int (rowat r).start
  if (rowat r).start == (rowat r).end then return p, p
  if p == start then {
    let a, b = wordat t p
    return a, b
  }
  let a = wordstart t p
  if !std.text.inword t[0..ed.len] a (-2) then return p, p
  let b = wordend t a
  if b <= start then return p, p
  a, b
}

-- A soft row belongs to its source paragraph even at its right edge.
fn paragraphunder t view byte, r int, p int, under int -> int, int = {
  if ed.flags & MULTI == 0 then return 0, ed.len
  let bytepos = if under >= 0 then under else if p == ed.len then p else int (rowat r).start
  let a, b = std.text.paragraphspan t[0..ed.len] bytepos
  a, b
}

-- A press on the field at x, y of its box, the clicks'th in a row: one
-- click is a caret; two the word; three the paragraph.
fn press t view byte, x int, y int, clicks int = {
  let f = ref ed
  let r, p, under = point t x y
  settle ()
  f.goal = -1
  if clicks >= 3 then {
    let a, b = paragraphunder t r p under
    f.anchor = a
    f.head = b
    f.upstream = false
  } else if clicks == 2 then {
    let a, b = wordunder t r p under
    f.anchor = a
    f.head = b
    f.upstream = false
  } else {
    f.head = p
    f.anchor = p
    f.upstream = r + 1 < f.rows && int (rowat r).end == p && int (rowat (r + 1)).start == p
  }
  dragging = least 3 (most 1 clicks)
  dragof = ed.key
  dragversion = ed.version
  drag0 = least f.anchor f.head
  drag1 = most f.anchor f.head
  reveal t
}

-- The pointer moved to x, y of the field's box with the press's button
-- held: the selection from the press's to the edge nearest the pointer,
-- so that a hand that moves by less than half a glyph selects nothing;
-- after a second press, to the word under the pointer. After a third
-- the drag extends by paragraphs. A text its program wrote since the press
-- (another version) ends the drag, the press's positions being of the
-- text as it was.
fn drag t view byte, x int, y int = {
  let f = ref ed
  if dragof == ed.key && ed.version != dragversion then dragging = 0
  if dragging == 0 || dragof != ed.key then return
  let r, p, under = point t x y
  var a = p
  var b = p
  if dragging == 2 then {
    let wa, wb = wordunder t r p under
    a = wa
    b = wb
  } else if dragging == 3 then {
    let pa, pb = paragraphunder t r p under
    a = pa
    b = pb
  }
  if a < drag0 then {
    f.anchor = drag1
    f.head = a
  } else {
    f.anchor = drag0
    f.head = most drag1 b
  }
  f.upstream = false
  f.goal = -1
  reveal t
}

-- The press's button is up.
fn release = { dragging = 0 }

-- All of the field's text selected, the head at its end.
fn selectall t view byte = {
  let f = ref ed
  f.anchor = 0
  f.head = f.len
  f.upstream = false
  f.goal = -1
  settle ()
  reveal t
}

-- What the selection covers of row r: positions a to b of the text,
-- b no more than a for nothing, and whether it goes on past the row's
-- mandatory separator, which is drawn as a STUB after the row's end.
fn rowsel t view byte, r int -> int, int, bool = rowrange t r (least ed.anchor ed.head) (most ed.anchor ed.head)

-- Clip a selected or marked range to this row, including its separator.
fn rowrange t view byte, r int, lo int, hi int -> int, int, bool = {
  let f = ref ed
  let row = rowat r
  if lo == hi || hi <= int row.start || lo > int row.end then return 0, 0, false
  let past = hi > int row.end && int row.end < f.len && separator t[0..f.len] (int row.end) != 0
  most lo (int row.start), least hi (int row.end), past
}

-- ---- A field worked on ----

-- Field f, whose text is the first f.len bytes of t, is the one worked
-- on, at the weight coord, until unbind. A record without an id is a
-- new field. The length and the selection are the program's to have
-- written: they are kept within the text, the selection on graphemes'
-- edges. The rows of a field of many lines are the ones kept for it
-- while the version and the length of its text, the room the last
-- layout gave it and the weight are what they were laid out for, and
-- are laid out anew otherwise. A new field takes a free table or the
-- least recently used table outside this description. When all four
-- are in use it is wrapped whole in the table for the others. Nothing here reads the text to see
-- whether it changed: a program that writes it says so by the version.
fn bind f ref Field, t view byte, coord int = bindat f t coord 0

-- Bind at the current scroll offset. Before replacing row breaks, keep
-- the source byte at the top of the view for the new layout.
fn bindat f ref Field, t view byte, coord int, off int = bindroom f t coord off (wanted f.id).room (least t.len (longest f.flags))

-- The longest text of a field with these flags.
fn longest flags u32 -> int = if flags & MULTI != 0 then TEXT else LINETEXT

-- The marked display may exceed a full source field by the size of one mark.
fn bindroom f ref Field, t view byte, coord int, off int, want int, limit int = {
  if f.id == 0 then {
    nextid = nextid + 1
    f.id = nextid
  }
  let n = most 0 (least f.len limit)
  ed = Editing { key = f.id, flags = f.flags, version = f.version, len = n, limit = limit, anchor = most 0 (least f.anchor n), head = most 0 (least f.caret n), upstream = f.upstream, goal = f.goal - 1, scrollx = f.scrollx, coord = coord }
  ed.room = want * 64
  if tables.len == 0 then push tables Row { }
  if ed.flags & MULTI == 0 then {
    table = 0
    ed.rows = 1
    tables[table] = Row { 0, u32 n, false }
  } else {
    if ed.flags & SECRET != 0 then panic "ui: FAILED: a field of many lines that is a secret: a secret is one line\n"
    ed.scrollx = 0
    var s = -1
    for k in 0..KEPT { if laid[k].id == ed.key then s = k }
    if s < 0 then {
      s = 0
      for k in 1..KEPT { if laid[k].id == 0 || laid[k].stamp < laid[s].stamp then s = k }
      if laid[s].id != 0 && laid[s].stamp == describing then s = KEPT
      laid[s] = Laid { id = ed.key, off = laid[s].off, space = laid[s].space }
    }
    ed.slot = s
    gather ()
    table = laid[s].off
    if laid[s].rows == 0 || laid[s].version != ed.version || laid[s].len != n || laid[s].room != want || laid[s].coord != coord then {
      let offset = off + (if laid[s].shiftframe == frameid then laid[s].shift else 0)
      if offset > 0 && laid[s].rows > 0 && laid[s].room > 0 then {
        ed.restore = true
        ed.top = placeof (least (laid[s].rows - 1) (offset / LINE))
      }
      startrows t
      laid[s].version = ed.version
      laid[s].len = n
      laid[s].room = want
      laid[s].coord = coord
      laid[s].rows = ed.rows
    } else ed.rows = laid[s].rows
    laid[s].stamp = describing
  }
  ed.anchor = snap t ed.anchor
  ed.head = snap t ed.head
  bound = true
}

-- The field's record is what ed came to, and the rows kept of it are
-- of its text as it is now.
fn unbind f ref Field = {
  f.len = ed.len
  f.anchor = ed.anchor
  f.caret = ed.head
  f.upstream = ed.upstream
  f.goal = ed.goal + 1
  f.scrollx = ed.scrollx
  if ed.flags & MULTI != 0 then {
    let s = ed.slot
    laid[s].rows = ed.rows
    laid[s].len = ed.len
  }
  bound = false
}

-- The room the layout gave field id, in units: what its next
-- description has for it, its rows laid out for that and a line kept
-- on its caret within it. Whether that is another than the field was
-- described with.
fn roomed id u64, room int, height int -> bool = {
  var s = -1
  for k in 0..WANTS { if wants[k].id == id then s = k }
  if s < 0 then {
    s = 0
    for k in 1..WANTS { if wants[k].stamp < wants[s].stamp then s = k }
    wants[s] = Want { id = id }
  }
  wants[s].stamp = describing
  let other = wants[s].room != room || wants[s].height != height
  wants[s].room = room
  wants[s].height = height
  other
}

-- The room the layout last gave field id (roomed), 0 for one it was
-- not told of.
fn wanted id u64 -> Want = {
  for k in 0..WANTS { if wants[k].id == id then return wants[k] }
  Want { }
}

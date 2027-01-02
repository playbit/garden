-- The marked replacement belongs to the one focused field. The program's
-- selection and bytes stay in source coordinates until the sender decides.
global owner u64

global sourceversion u64
global lastmark scene.Composition = scene.Composition { kind = scene.MsgComposition }
global lo int
global hi int
global marked int
global preview Field

-- The text with the mark in it, which grows with the text.
global bytes buffer byte

-- The last field reported to the compositor, and the caret found while
-- describing this frame. The generation also changes after local cancellation.
global generation u32

global reported u64
global reportednode u32
global reportedfield u64
global reportedkind scene.InputKind = scene.NoInput
global fieldowner u64
global fieldid u64
global fieldkind scene.InputKind = scene.NoInput
global fieldel int
global rowel int
global scrolls arr scene.DEPTH_MAX u32
global nscrolls int
global x int
global y int
global pending opt scene.Composition = None

fn advance = {
  generation = generation + 1
  if generation == 0 then generation = 1
}

fn clear = {
  if owner != 0 then erasebytes bytes[0..preview.len]
  owner = 0
  lastmark = scene.Composition { kind = scene.MsgComposition }
  marked = 0
  preview.len = 0
}

fn cancel = {
  clear ()
  advance ()
}

-- The source byte under an edge of the marked display. Inside the mark
-- there is no source edge, so a click returns to the start of its replacement.
fn source p int -> int = {
  if p <= lo then return p
  if p < lo + marked then return lo
  p - marked + hi - lo
}

-- A single replacement looks back from the caret. For a longer replacement,
-- advance two positions in one pass so a run of regional indicators only
-- needs its grapheme boundaries determined twice.
fn preceding t view byte, head int, count u32 -> int = {
  if count == 0 then return head
  if count >= u32 head then return 0
  if count == 1 then return edit.prevat t head
  var left = count
  var back = 0
  var p = 0
  while p < head {
    p = edit.nextat t p
    if left > 0 then left = left - 1 else back = edit.nextat t back
  }
  back
}

-- The focused field is bound to its program's array when it reads an event.
fn apply f ref Field, t view byte, m scene.Composition = {
  if f.flags & FIELD_SECRET != 0 || m.generation != generation || reportedfield != f.id || m.node != reportednode || m.node == 0 || m.node != find (mix reported 1) then return
  if m.action == scene.CancelMark then {
    clear ()
    return
  }
  if m.textsize > u32 m.text.len || m.start > m.end || m.end > m.textsize then return
  let s = m.text[0..int m.textsize]
  if m.action == scene.Mark && !edit.holds s || m.start < m.textsize && s[int m.start] & 192 == 128 || m.end < m.textsize && s[int m.end] & 192 == 128 then return
  let before = if owner == f.id && m.before == 0 then lastmark.before else m.before
  if owner != f.id || sourceversion != f.version || m.before != 0 then {
    lo = min edit.ed.anchor edit.ed.head
    hi = max edit.ed.anchor edit.ed.head
    if lo == hi then lo = preceding t hi before
  }
  if m.action == scene.Decide then {
    let _ = edit.pasteat t s 0 lo hi
    clear ()
    return
  }
  lastmark = m
  lastmark.before = before
  owner = f.id
  sourceversion = f.version
  let n = edit.ed.len - (hi - lo) + s.len
  while bytes.len < n { push bytes 0 }
  for i in 0..lo { bytes[i] = t[i] }
  for i in 0..s.len { bytes[lo + i] = s[i] }
  for i in hi..edit.ed.len { bytes[lo + s.len + i - hi] = t[i] }
  if preview.len > n then erasebytes bytes[n..preview.len]
  preview.len = n
  preview.flags = f.flags
  preview.anchor = lo + int m.start
  preview.caret = lo + int m.end
  preview.version = preview.version + 1
  preview.upstream = false
  preview.goal = 0
  marked = s.len
}

-- Work on the displayed byte offsets with the ordinary wrapper, hit tester
-- and caret. Its row table is keyed by the version of the marked replacement.
fn bind f ref Field, coord int, off int, high int = {
  let room = edit.ed.room / 64
  let padx = edit.ed.padx
  let pady = edit.ed.pady
  edit.unbind f
  edit.bindroom (ref preview) bytes coord off room bytes.len
  edit.ed.padx = padx
  edit.ed.pady = pady
  if f.flags & FIELD_MULTI != 0 then edit.ed.scrolly = edit.viewport bytes off high
}

fn begin = {
  fieldowner = 0
  fieldid = 0
  fieldkind = scene.NoInput
  rowel = -1
  x = 0
  y = 0
}

-- Layout places each row on the window. Only scrolls inside the field
-- move its reported head relative to the field's own input node.
fn caret -> scene.Caret = {
  let node = if fieldowner == 0 then u32 0 else find (mix fieldowner 1)
  let field = if node == 0 then scene.NoInput else fieldkind
  if reportednode != node || reported != fieldowner || reportedfield != fieldid || reportedkind != field then {
    if owner != 0 && (owner != fieldid || reportedkind != field) then clear ()
    advance ()
  }
  reportednode = node
  reported = fieldowner
  reportedfield = fieldid
  reportedkind = field
  nscrolls = 0
  var cx = f32 x
  var cy = f32 y
  if node != 0 && rowel >= 0 then {
    cx = f32 (els[rowel].x - els[fieldel].x + x)
    cy = f32 (els[rowel].y - els[fieldel].y)
    var p = els[rowel].parent
    while p >= fieldel {
      if els[p].b.scroll then {
        scrolls[nscrolls] = els[p].node
        nscrolls = nscrolls + 1
        let group = ref sent[int els[p].node].n
        cx = cx + group.scrollx
        cy = cy + group.scrolly
      }
      p = els[p].parent
    }
  }
  scene.Caret { node = node, generation = generation, field = field, x = cx, y = cy, w = (if node == 0 then 0 else 1), h = (if node == 0 then 0 else 16) }
}

-- A retained scroll can move the shown row without asking the program to
-- describe new rows. Move the last report by just that group's delta.
fn scrolled node u32, dx f32, dy f32 = {
  if caretout.len == 0 || dx == 0 && dy == 0 then return
  for i in 0..nscrolls {
    if scrolls[i] == node then {
      if let old = toldcaret then {
        var a = old
        a.x = a.x + dx
        a.y = a.y + dy
        let went = select {
          send caretout[0] (encode scene.Up { kind = scene.MsgCaret, caret = a }) ok => ok
          default => false
        }
        if !went then {
          changed = true
          return
        }
        toldcaret = Some a
      }
      return
    }
  }
}

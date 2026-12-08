-- tests.uifields: the kit's side of text fields (std.ui, "Fields") with
-- no compositor. The scene holds a field's text and edits it
-- (tests.scenefield, tests.fieldclient); the kit puts a FIELD node,
-- reads what the scene says of it into the program's Field at its
-- description, and queues what the program does to it for the scene.
-- Messages come as the compositor sends them, before a description,
-- and what the kit queued is read where a window would send it.
-- ./run.sh incognito=1 _build/tests/uifields.g.bin
-- run: uifields: two fields were two FIELD nodes, the second's limit and flags its program's
-- run: uifields: what the scene said of a field was its Field's at the next description: the keys, text, and rows that made its box higher
-- run: uifields: two submits before one description were read one a description, and a text of two parts once the part asked for came; two fields' texts were read one a description, and a text read while another came in parts left that one whole
-- run: uifields: a paste's key was the field's ticket, Tab the program's, Escape let the keys go; a field given the keys had the characters typed before the scene said so, forty of one description as one record and none joined to a paste, and kept them until the scene said it had them and then that it had not
-- run: uifields: replace, paste, ask and select all were the scene's records, a replace at the revision last read, select all of a field without the keys took them for it, and their bytes were erased once sent
-- run: uifields: a field's box with a keyed fill was a group that says STATES over its fill and its field, with the fill's look for focus, and a box that is no field's had none
-- run: uifields: a parked field kept its node, out of sight, and a field described no more lost it and its entry; each let the keys go, and so did a field whose box had no room for it
-- run: uifields: a field in a box that went before the description's puts was put under the root first, and kept its node and its entry
-- run: uifields: a kept block with a field in it was described again when the scene said something of the field and when a text waited for it, and not else; one that parked a field was described every time, and the field stayed
-- run: ui: more than 8 fields in a window: the rest are not shown
-- run: uifields: a ninth field was not shown, and a text no description read went after four

global one std.ui.Field
global two std.ui.Field = std.ui.Field { limit = 16 }
global more arr 8 std.ui.Field
global onenode u32
global twonode u32
global twox f32
global twoparent u32
global twoh f32
global twolimit u32
global twoflags u32
global twogone bool
global onegone bool
global oneputs int
global oneparent u32
global boxnode u32
global liftedfirst bool
global boxed bool
global clipped bool
global menus int
global firstmenu int
global opens arr 5 bool
global fieldnodes int
global hide bool
global squeezed bool
global kept bool
global keptruns int
global parked bool
global parkedin bool
global many bool
global grab bool
global submits int
global copies int
global last buffer 16 byte = buffer 16 byte
global lastlen int
global ticket u32
global keysleft int
global keyedlook u64
global filled bool
global scopenode u32
global fillnode u32
global fillparent u32

const INK u64 = 0x3C00000000000000

fn main = {
  use std.scene std.ui
  var name = arr 32 byte
  ui.start scene.Info { kind = scene.MsgInfo, w = 400, h = 300 } name
  frame ()
  assert onenode != 0 && twonode != 0 && onenode != twonode && fieldnodes == 2
  assert twolimit == 16 && twoflags == scene.FIELD_MULTI && twoh == 24 && ui.nfieldouts == 0
  assert !one.keyed && !one.full && ui.focus == 0
  print "uifields: two fields were two FIELD nodes, the second's limit and flags its program's\n"
  said onenode 0 16 scene.FIELD_KEYS
  frame ()
  assert one.keyed && !one.full && ui.focus == one.id && !two.keyed
  said onenode 2 16 scene.FIELD_KEYS
  said twonode 40 48 0
  frame ()
  assert one.keyed && one.full && two.full && !two.keyed && twoh == 48
  said twonode 400 160 0
  frame ()
  assert twoh == 72
  print "uifields: what the scene said of a field was its Field's at the next description: the keys, text, and rows that made its box higher\n"
  texts ()
  keys ()
  operations ()
  looking ()
  parking ()
  lifting ()
  keeping ()
  limits ()
}

-- Two submits of field one before one description, and a copy of 5,000
-- bytes of field two in two parts.
fn texts = {
  use std.scene std.ui
  text onenode scene.TEXT_SUBMIT 1 3 "hi" 2 0
  text onenode scene.TEXT_SUBMIT 2 4 "yo" 2 0
  frame ()
  assert submits == 1 && same "hi" && ui.changed
  frame ()
  assert submits == 2 && same "yo" && ui.ntexts == 0
  frame ()
  assert submits == 2 && copies == 0
  var long = buffer byte
  for i in 0..5000 { push long (byte (97 + i % 26)) }
  ui.fieldssent ()
  text twonode scene.TEXT_COPY 9 7 long[0..scene.TEXT_PART] 5000 0
  frame ()
  assert copies == 0 && ui.nfieldouts == 1
  let next = ui.fieldout 0
  assert next.verb == scene.FieldRead && next.id == twonode && next.revision == 9 && int next.start == scene.TEXT_PART
  ui.fieldssent ()
  text twonode scene.TEXT_COPY 9 7 long[scene.TEXT_PART..5000] 5000 scene.TEXT_PART
  frame ()
  assert copies == 1 && lastlen == 5000 && ui.fieldtext[4999] == long[4999] && ui.fieldtext[scene.TEXT_PART] == long[scene.TEXT_PART] && ui.nfieldouts == 0
  ui.forget ()
  assert ui.fieldlen == 0 && ui.fieldtext[0] == 0 && ui.fieldtext[4999] == 0
  text 999 scene.TEXT_SUBMIT 10 1 long[0..scene.TEXT_PART] 5000 0
  frame ()
  let skipped = ui.fieldout 0
  assert ui.nfieldouts == 1 && skipped.verb == scene.FieldRead && skipped.id == 999 && submits == 2
  ui.fieldssent ()
  text 999 scene.TEXT_SUBMIT 10 1 long[scene.TEXT_PART..5000] 5000 scene.TEXT_PART
  frame ()
  assert ui.ntexts == 0 && submits == 2 && copies == 1
  text onenode scene.TEXT_SUBMIT 11 5 "one" 3 0
  text twonode scene.TEXT_COPY 12 7 "two" 3 0
  frame ()
  assert submits == 3 && copies == 1 && same "one" && ui.ntexts == 1
  frame ()
  assert submits == 3 && copies == 2 && same "two" && ui.ntexts == 0
  ui.fieldssent ()
  text onenode scene.TEXT_SUBMIT 13 5 "first" 5 0
  text twonode scene.TEXT_COPY 14 7 long[0..scene.TEXT_PART] 5000 0
  frame ()
  assert submits == 4 && copies == 2 && same "first" && ui.nfieldouts == 1
  ui.fieldssent ()
  text twonode scene.TEXT_COPY 14 7 long[scene.TEXT_PART..5000] 5000 scene.TEXT_PART
  frame ()
  assert copies == 3 && lastlen == 5000 && ui.fieldtext[0] == long[0] && ui.fieldtext[scene.TEXT_PART - 1] == long[scene.TEXT_PART - 1] && ui.fieldtext[scene.TEXT_PART] == long[scene.TEXT_PART] && ui.fieldtext[4999] == long[4999]
  frame ()
  print "uifields: two submits before one description were read one a description, and a text of two parts once the part asked for came; two fields' texts were read one a description, and a text read while another came in parts left that one whole\n"
}

-- A key a field has no use for, which the scene sends on: Tab's code,
-- when the scene has no other field to give the keys.
const KEY_TAB u32 = 15

-- The keys the scene sends on while field one has them, and a field
-- the program gives the keys.
fn keys = {
  use std.ui std.scene
  key ui.KEY_V scene.MOD_META 77
  key KEY_TAB 0 0
  frame ()
  assert ticket == 77 && one.pasted && keysleft == 1 && ui.keycodes[0] == KEY_TAB && one.keyed
  ticket = 0
  frame ()
  assert ticket == 0 && !one.pasted && keysleft == 0
  key ui.KEY_ESC 0 0
  key KEY_X 0 0
  frame ()
  let blur = ui.fieldout 0
  assert !one.keyed && ui.focus == 0 && ui.nfieldouts == 1 && blur.verb == scene.FieldBlur && blur.id == onenode
  assert keysleft == 1 && ui.keycodes[0] == KEY_X
  ui.fieldssent ()
  said onenode 2 16 0
  grab = true
  key KEY_X 0 0
  frame ()
  let focus = ui.fieldout 0
  let typed = ui.fieldout 1
  assert one.keyed && ui.nfieldouts == 2 && focus.verb == scene.FieldFocus && focus.id == onenode
  assert typed.verb == scene.FieldInsert && typed.id == onenode && typed.size == 1 && ui.fieldbytes[ui.fieldoffs[1]] == 120 && keysleft == 0
  ui.fieldssent ()
  for _ in 0..40 { key KEY_X 0 0 }
  frame ()
  let forty = ui.fieldout 0
  assert ui.nfieldouts == 1 && forty.verb == scene.FieldInsert && forty.id == onenode && forty.size == 40 && ui.fieldbytes[0] == 120 && ui.fieldbytes[39] == 120 && keysleft == 0 && ui.onebyte[0] == 0
  ui.paste (ref one) "p"
  key KEY_X 0 0
  frame ()
  let after = ui.fieldout 2
  assert ui.nfieldouts == 3 && (ui.fieldout 1).size == 1 && after.verb == scene.FieldInsert && after.size == 1 && ui.fieldbytes[41] == 120
  ui.fieldssent ()
  said onenode 3 16 0
  frame ()
  assert one.keyed && ui.focus == one.id
  said onenode 3 16 scene.FIELD_KEYS
  key KEY_X 0 0
  frame ()
  assert one.keyed && ui.nfieldouts == 0 && keysleft == 1
  said onenode 3 16 0
  frame ()
  assert !one.keyed && ui.focus == 0 && ui.nfieldouts == 0
  said onenode 3 16 scene.FIELD_KEYS
  frame ()
  assert one.keyed
  print "uifields: a paste's key was the field's ticket, Tab the program's, Escape let the keys go; a field given the keys had the characters typed before the scene said so, forty of one description as one record and none joined to a paste, and kept them until the scene said it had them and then that it had not\n"
}

-- A field's box that names a keyed fill is a group of its own that
-- says STATES, its fill and its FIELD under it, and the fill has a look
-- for focus, which the scene shows while the field has the keys
-- (cell/scene.h, "States"); a box that is no field's names one for
-- nothing; and the look is taken back when the box names it no more.
fn looking = {
  use std.ui std.scene
  keyedlook = 0x52
  filled = true
  frame ()
  let st = ui.stateouts[0]
  assert scopenode != 0 && oneparent == scopenode && fillparent == scopenode
  assert ui.nstates == 1 && st.id == fillnode && st.state == scene.STATE_FOCUS && st.fields == scene.STATE_COLOR && st.color == 0x52
  frame ()
  assert ui.nstates == 0
  keyedlook = 0
  scopenode = 0
  frame ()
  let back = ui.stateouts[0]
  assert ui.nstates == 1 && back.id == fillnode && back.state == scene.STATE_FOCUS && back.fields == 0 && oneparent == 0 && scopenode == 0
  filled = false
  frame ()
  print "uifields: a field's box with a keyed fill was a group that says STATES over its fill and its field, with the fill's look for focus, and a box that is no field's had none\n"
}

-- What the program does to a field, as the scene's records.
fn operations = {
  use std.ui std.scene
  frame ()
  ui.replace (ref one) 0 2 "X"
  ui.paste (ref one) "abc"
  ui.ask (ref one)
  let edit = ui.fieldout 0
  let paste = ui.fieldout 1
  let ask = ui.fieldout 2
  assert ui.nfieldouts == 3 && ui.changed
  assert edit.verb == scene.FieldEdit && edit.id == onenode && edit.revision == 5 && edit.start == 0 && edit.end == 2 && edit.size == 1 && ui.fieldbytes[ui.fieldoffs[0]] == 88
  assert paste.verb == scene.FieldInsert && paste.id == onenode && paste.size == 3 && ui.fieldoffs[1] == 1 && ui.fieldbytes[3] == 99
  assert ask.verb == scene.FieldSubmit && ask.id == onenode && ask.size == 0
  ui.fieldssent ()
  assert ui.nfieldouts == 0 && ui.fieldbytes[0] == 0 && ui.fieldbytes[3] == 0
  var none = ui.Field { }
  ui.paste (ref none) "lost"
  ui.ask (ref none)
  ui.replace (ref none) 0 0 "lost"
  assert ui.nfieldouts == 0
  ui.selectall (ref none)
  assert ui.nfieldouts == 0 && ui.focus == one.id
  ui.selectall (ref one)
  let all = ui.fieldout 0
  assert ui.nfieldouts == 1 && all.verb == scene.FieldFocus && all.id == onenode && all.start == scene.FIELD_ALL && ui.focus == one.id
  ui.fieldssent ()
  ui.confirmed = true
  ui.selectall (ref two)
  let other = ui.fieldout 0
  assert ui.nfieldouts == 1 && other.verb == scene.FieldFocus && other.id == twonode && other.start == scene.FIELD_ALL && ui.focus == two.id && !ui.confirmed
  ui.fieldssent ()
  ui.selectall (ref one)
  assert ui.focus == one.id && !ui.confirmed
  ui.fieldssent ()
  print "uifields: replace, paste, ask and select all were the scene's records, a replace at the revision last read, select all of a field without the keys took them for it, and their bytes were erased once sent\n"
}

-- Field two parked, shown again, and described no more.
fn parking = {
  use std.ui std.scene
  let node = twonode
  let id = two.id
  said twonode 40 48 scene.FIELD_KEYS
  frame ()
  assert two.keyed && !one.keyed && ui.focus == id
  parked = true
  twogone = false
  frame ()
  let blur = ui.fieldout 0
  assert ui.focus == 0 && ui.nfieldouts == 1 && blur.verb == scene.FieldBlur && blur.id == node
  ui.fieldssent ()
  assert !twogone && twonode == node && twoparent == 0 && twox == ui.PARKED && ui.fieldat id >= 0
  frame ()
  assert !twogone && ui.fieldat id >= 0
  parked = false
  frame ()
  assert !twogone && twonode == node && twox != ui.PARKED
  said twonode 40 48 scene.FIELD_KEYS
  frame ()
  assert two.keyed && ui.focus == id
  hide = true
  frame ()
  assert twogone && ui.fieldat id < 0 && ui.focus == 0
  hide = false
  frame ()
  assert ui.fieldat id >= 0 && !two.full
  ui.fieldssent ()
  said onenode 3 16 scene.FIELD_KEYS
  frame ()
  assert one.keyed
  onegone = false
  squeezed = true
  frame ()
  let hidden = ui.fieldout 0
  assert ui.focus == 0 && ui.nfieldouts == 1 && hidden.verb == scene.FieldBlur && hidden.id == onenode && !onegone && ui.fieldat one.id >= 0
  ui.fieldssent ()
  squeezed = false
  frame ()
  assert !one.keyed && !onegone && ui.fieldat one.id >= 0
  print "uifields: a parked field kept its node, out of sight, and a field described no more lost it and its entry; each let the keys go, and so did a field whose box had no room for it\n"
}

-- Field one in a box that clips, which has a node of its own, beside
-- three menus; then the box clips no more and two other menus are
-- open, one more than a window's surfaces with the three that go, so
-- the description sweeps before its puts and the box's node goes in
-- that sweep. The field's node, and with it the text the scene holds,
-- is put under the root before the box is deleted.
fn lifting = {
  use std.ui
  boxed = true
  clipped = true
  menus = 3
  for i in 0..5 { opens[i] = true }
  frame ()
  let node = onenode
  let box = boxnode
  assert box != 0 && oneparent == box && ui.fieldat one.id >= 0
  onegone = false
  liftedfirst = false
  clipped = false
  firstmenu = 3
  menus = 2
  frame ()
  assert liftedfirst && !onegone && onenode == node && ui.sent[int node].live && ui.sent[int node].n.parent == 0 && ui.fieldat one.id >= 0
  frame ()
  assert !onegone && onenode == node && oneputs == 0
  boxed = false
  menus = 0
  frame ()
  frame ()
  assert !onegone && onenode == node && ui.fieldat one.id >= 0
  print "uifields: a field in a box that went before the description's puts was put under the root first, and kept its node and its entry\n"
}

-- Field one in a kept block (std.ui.memo): its block is described
-- again when the scene said something new of the field and when a text
-- waits for it, and in the description after one that read a text; no
-- other description runs it.
fn keeping = {
  kept = true
  frame ()
  frame ()
  let runs = keptruns
  frame ()
  assert keptruns == runs && !one.keyed
  said onenode 0 16 0
  frame ()
  assert keptruns == runs + 1 && !one.full
  frame ()
  assert keptruns == runs + 1
  said onenode 5 16 0
  frame ()
  assert keptruns == runs + 2 && one.full
  frame ()
  assert keptruns == runs + 2
  let before = submits
  text onenode std.scene.TEXT_SUBMIT 20 9 "kept" 4 0
  frame ()
  assert keptruns == runs + 3 && submits == before + 1 && same "kept"
  frame ()
  frame ()
  let cold = keptruns
  frame ()
  assert keptruns == cold && submits == before + 1
  let id = two.id
  parkedin = true
  hide = true
  twogone = false
  frame ()
  frame ()
  let hot = keptruns
  frame ()
  frame ()
  assert keptruns == hot + 2 && !twogone && std.ui.fieldat id >= 0
  parkedin = false
  hide = false
  frame ()
  frame ()
  let again = keptruns
  frame ()
  assert keptruns == again && !twogone && std.ui.fieldat id >= 0
  kept = false
  frame ()
  print "uifields: a kept block with a field in it was described again when the scene said something of the field and when a text waited for it, and not else; one that parked a field was described every time, and the field stayed\n"
}

-- Nine fields where there were two: the one that left keeps its entry
-- through the description it left in, so seven show in that one and
-- eight from the next. And a text that no description's field reads.
fn limits = {
  many = true
  frame ()
  assert fieldnodes == 7
  frame ()
  assert fieldnodes == 8
  many = false
  frame ()
  frame ()
  parked = true
  frame ()
  text twonode std.scene.TEXT_SUBMIT 11 2 "late" 4 0
  frame ()
  assert std.ui.ntexts == 1
  for _ in 0..4 { frame () }
  assert std.ui.ntexts == 0 && submits == 5
  print "uifields: a ninth field was not shown, and a text no description read went after four\n"
}

const KEY_X u32 = 45

-- Whether the text last read is s.
fn same s str -> bool = {
  if lastlen != s.len then return false
  for i in 0..s.len { if last[i] != s[i] then return false }
  true
}

-- What the scene says of a field, as the compositor sends it.
fn said node u32, len u32, height f32, flags u32 = std.ui.handle (encode std.scene.FieldSaid { kind = std.scene.MsgField, node = node, len = len, height = height, flags = flags })

-- A part of a field's text, as the compositor sends it.
fn text node u32, what u32, serial u32, revision u32, part str, total int, offset int = {
  var m = arr 3872 byte
  store m 0 std.scene.TextSaid { kind = std.scene.MsgText, node = node, what = what, serial = serial, revision = revision, total = u32 total, offset = u32 offset, size = u32 part.len }
  for b in 0..part.len { m[std.scene.TEXT_BYTES + b] = part[b] }
  std.ui.handle (copy m[0..std.scene.TEXT_BYTES + part.len])
}

fn key code u32, mods u32, gesture u32 = std.ui.handle (encode std.scene.Key { kind = std.scene.MsgKey, code = code, value = std.scene.KeyDown, modifiers = mods, gesture = gesture })

-- A description of the window, and what it sent worked out: the FIELD
-- nodes, field one's the one 200 wide and field two's the one 150 wide.
fn frame = {
  use std.scene std.ui
  fieldnodes = 0
  oneputs = 0
  ui.describe { view () }
  ui.changes { remove id n _ =>
    if remove && id == twonode then twogone = true
    if remove && id == onenode then onegone = true
    if remove && id == boxnode then liftedfirst = oneputs > 0 && oneparent == 0
    if !remove && n.kind == scene.Group && n.w == 220 then boxnode = id
    if !remove && n.kind == scene.Group && n.flags & scene.NODE_STATES != 0 then scopenode = id
    if !remove && n.kind == scene.Box && n.color == 0x51 then {
      fillnode = id
      fillparent = n.parent
    }
    if !remove && n.kind == scene.Field then {
      if n.w == 200 then {
        onenode = id
        oneputs = oneputs + 1
        oneparent = n.parent
      }
      if n.w == 150 then {
        twonode = id
        twox = n.x
        twoparent = n.parent
        twoh = n.h
        twolimit = n.limit
        twoflags = n.field
      }
    }
  }
  for i in 0..ui.nout { if ui.outs[i].n.kind == scene.Field then fieldnodes = fieldnodes + 1 }
}

-- Field one, a line, in a box that clips beside menus, in a kept
-- block, or with padding that leaves it no room; field two, of many
-- lines and at most 72 high, or parked, or not there; or nine fields.
fn view = {
  use std.ui
  if many then {
    for i in 0..8 { let _ = ui.field (10 + i) (ref more[i]) ui.Box { w = 100, h = 24 } INK }
    let _ = ui.field 1 (ref one) ui.Box { w = 200, h = 24 } INK
    return
  }
  if grab then {
    ui.grab ()
    grab = false
  }
  if boxed then {
    ui.key 7
    ui.box ui.Box { w = 220, h = 40, clip = clipped } {
      if ui.field 1 (ref one) ui.Box { w = 200, h = 24 } INK then keep true
    }
    ui.box ui.Box { w = 100, h = 20 } {
      for m in 0..menus {
        ui.menu (firstmenu + m + 1) (ref opens[firstmenu + m]) ui.Box { w = 50, color = 42 } {
          ui.rect ui.Box { w = ui.FILL, h = 10, color = 43 }
        }
      }
    }
  } else if kept then {
    ui.memo 8 (if parkedin then 1 else 0) ui.Box { w = 220, h = 40 } {
      keptruns = keptruns + 1
      if ui.field 1 (ref one) ui.Box { w = 200, h = 24 } INK then keep true
      if parkedin then ui.park (ref two)
    }
  } else if ui.field 1 (ref one) ui.Box { w = 200, h = 24, pad = (if squeezed then 12 else 0), color = (if filled then u64 0x51 else 0), keyed = keyedlook } INK then keep true
  if keyedlook != 0 then ui.rect ui.Box { w = 30, h = 10, color = 0x53, keyed = 0x54 }
  if one.copied then keep false
  if one.ticket != 0 then ticket = one.ticket
  keysleft = ui.keyn
  if parked then ui.park (ref two) else if !hide then {
    if ui.latin.field 2 (ref two) ui.Box { w = 150, minh = 24, maxh = 72 } INK "Two" INK (ui.latin.medium ()) std.scene.FIELD_MULTI then keep true
    if two.copied then keep false
  }
}

-- The text this description read, kept: its length and its first bytes.
fn keep submitted bool = {
  if submitted then submits = submits + 1 else copies = copies + 1
  lastlen = std.ui.fieldlen
  trim last
  for i in 0..std.ui.fieldlen { if i < 16 then push last std.ui.fieldtext[i] }
}

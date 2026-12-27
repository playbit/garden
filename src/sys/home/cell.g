-- The inspector belongs to Home. A client's picture belongs in its own window.
fn view id int = {
  let p = ref pages[0]
  let c = selectedrow ()
  watch p c
  if c < 0 && data.ended == id && data.endedinc == selinc then {
    data.ended = -1
    if placeat > 0 then {
      placeat = placeat - 1
      visit places[placeat]
    } else choose PageInstances
  }
  std.ui.box { w = std.ui.FILL, h = std.ui.FILL, scroll = true, color = look.colors.window } {
    if c >= 0 && data.cells[c].client && !data.cells[c].home then look.pane 0 {
      if look.button 815 "Show Window" false then frame.open id
    }
    if c < 0 then gone p id else card c
    if data.live then {
      divider ()
      logview p
    }
  }
}

fn picture c int = {
  use std.ui
  let cell = data.cells[c]
  let paused = cell.state == data.Paused
  if data.live then {
    ui.show (u32 cell.id) paused { w = ui.FILL, h = ui.FILL }
  } else {
    ui.box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, color = (if paused then STANDINPAUSED else STANDIN), radius = look.CARDROUND } {
      var t = look.words "The picture of "
      data.add (ref t) cell.label
      ui.text t (if paused then STANDINPAUSEDTEXT else STANDINTEXT)
    }
  }
}

-- The sample's stand-in for a client's picture and its words, and for a
-- paused one's. They stand for another program's colors, so no palette
-- changes them.
const STANDIN u64 = 0x3C0031F02E912AFB

const STANDINTEXT u64 = 0x3C003C003C003C00
const STANDINPAUSED u64 = 0x3C00341134113411
const STANDINPAUSEDTEXT u64 = 0x3C00305730573057

-- A missing row in a partial list says nothing about whether it ended.
-- An exact log result or a replacement at that index still settles it.
fn gone p ref Page, id int = {
  use std.ui
  if p.status != LIVE && p.loaded then {
    ui.box { w = ui.FILL, h = 40, padx = 16, along = ui.Center } {
      if p.status == -2 then ui.title "Faulted" look.colors.text else if p.status == -1 then ui.title "Stopped" look.colors.text else ui.title (look.num "Exited with code " p.status) look.colors.text
    }
    return
  }
  ui.rect { h = 24 }
  let omitted = data.truncated && data.cellindex id < 0
  let t = look.num2 id (if omitted then " is outside the displayed list." else " is not running.")
  var line = look.words "Cell "
  data.add (ref line) t
  look.note line
}

-- Cell c's card: its toolbar and a rule; what refused the last action on
-- it; its id, label and memory; a rule, its capabilities.
fn card c int = {
  use std.ui
  let cell = data.cells[c]
  toolbar c
  divider ()
  if data.noted == cell.id && data.cellnote.len > 0 then {
    ui.box { w = ui.FILL, padx = 16, pady = 8 } { ui.para data.cellnote look.colors.quiet }
    divider ()
  }
  ui.box { w = ui.FILL, padx = 16, pady = 12 } {
    look.kv "CID" (look.num "" cell.id) KEYW look.colors.quiet
    look.kv "Source" cell.label KEYW look.colors.quiet
    memory c
    if editor.eligible c then {
      ui.rect { h = 12 }
      if look.button 753 "Edit runtime..." false then editor.open c "sys.runtime" data.MAIN
    }
  }
  divider ()
  capabilities (ref pages[0]) false
}

-- The memory cell c's program holds and the most it may, in MiB, and a
-- bar under them, its whole the limit and its filled part what is held:
-- every kind a share of memory counts (cell/sys.h, struct
-- sys_inspect_cell), not pages alone. A cell spawned under another is
-- charged to that one's share, which it shows and names: the bar is the
-- program's, not the cell's.
fn memory c int = {
  let cell = data.cells[c]
  var t = mib cell.held
  data.add (ref t) " of "
  data.add (ref t) (mib cell.limit)
  data.add (ref t) " MiB held"
  if cell.share != cell.id then data.add (ref t) (look.num " by CID " cell.share)
  look.kv "Memory" t KEYW look.colors.quiet
  std.ui.rect { h = 4 }
  bar cell.held cell.limit
}

-- v bytes in MiB, to a tenth, without a tenth of 0.
fn mib v int -> buffer 64 byte = {
  let tenths = v * 10 / 1048576
  var t = look.num "" (tenths / 10)
  if tenths % 10 != 0 then {
    data.add (ref t) "."
    push t (digit (tenths % 10))
  }
  t
}

-- A bar as wide as it is given, BARH high: limit its whole and held its
-- filled part, in thousandths, one at the least while anything is held.
fn bar held int, limit int = {
  use std.ui
  var part = if limit > 0 then held * 1000 / limit else 0
  if part > 1000 then part = 1000
  if held > 0 && part == 0 then part = 1
  ui.box { row = true, w = ui.FILL, h = BARH, color = look.colors.rule, radius = BARH / 2 } {
    if part > 0 then ui.rect { w = ui.fill part, h = BARH, color = look.colors.text, radius = BARH / 2 }
    if part < 1000 then ui.rect { w = ui.fill (1000 - part), h = BARH }
  }
}

const BARH int = 6

-- ---- The toolbar ----

-- Cell c's toolbar, 40 high: at its left the cell's state, Running, or
-- Paused on yellow, or Pausing..., Resuming... or Terminating... while
-- that is asked; at its right the buttons, for a running cell Show Source
-- and Pause, for a paused one Terminate, Show Source and Resume, for a
-- role of the root Show Source alone, and Show Source only for a cell
-- whose program is known; between them, dim, the name of the button the
-- pointer is over. The design puts that name in a chip under the button,
-- over the card, which the kit, laying boxes out in flow, does not draw;
-- and Terminate in Pause's place while ALT is held, which the kit cannot
-- tell, since it hands a program no key's release: a running cell is
-- ended by pausing it first. A press while a request on the cell is out
-- does nothing.
fn toolbar c int = {
  use std.ui
  let cell = data.cells[c]
  let paused = cell.state == data.Paused
  let controls = data.management && !cell.role
  let busy = data.acting == cell.id && data.actinginc == cell.incarnation
  var over = 0
  ui.box { row = true, w = ui.FILL, h = 40, padx = 4, across = ui.Center } {
    ui.rect { w = 4 }
    ui.box { row = true, h = 26, padx = 8, across = ui.Center, color = (if paused && !busy then PAUSEDGROUND else 0) } {
      ui.text (state cell.state busy) (if paused && !busy then PAUSEDTEXT else look.colors.text)
    }
    ui.box { w = ui.FILL, padx = 8 } { ui.cut (tipname tip) look.colors.quiet ui.End }
    if paused && controls && tool 3 ui.icons.Stop (ref over) && !busy then data.stop cell.id
    let preview = editor.preview cell.id cell.incarnation
    if preview >= 0 then {
      if look.button 814 "Show Source" false then editor.inspect preview
    } else if cell.program.len > 0 && tool 1 ui.icons.BookOpen (ref over) then showsource c
    if controls && cell.state != data.Stopped then {
      if paused then {
        if tool 4 ui.icons.Play (ref over) && !busy then data.resume cell.id
      } else if tool 2 ui.icons.Pause (ref over) && !busy then data.pause cell.id
    }
  }
  if over != tip then {
    tip = over
    ui.again ()
  }
}

-- The ground of the state Paused and its words: a warning's yellow under
-- any palette, so the words on it stay black.
const PAUSEDGROUND u64 = 0x3C00306E38643B56

const PAUSEDTEXT u64 = 0x3C00000000000000

-- The state's words: what is asked while busy, else the table's.
fn state s data.CellState, busy bool -> str = {
  if busy then return if data.action == data.Pausing then "Pausing..." else if data.action == data.Resuming then "Resuming..." else "Terminating..."
  if s == data.Paused then "Paused" else if s == data.Stopped then "Stopped" else "Running"
}

-- The button the pointer was over at the last description, by its key,
-- 0 for none, and its name.
global tip int = 0

fn tipname k int -> str = match k {
  1 => "Show Source"
  2 => "Pause"
  3 => "Terminate"
  4 => "Resume"
  _ => ""
}

-- An icon button keyed k, 32 by 32, the icon centred, grey while the
-- pointer is over it, which sets over to k: it watches the pointer, for
-- the name the card shows of the button it is on. True when clicked.
fn tool k int, icon std.ui.icons.Icon, over ref int -> bool = {
  use std.ui
  let p = ui.press k { w = 32, h = 32, along = ui.Center, across = ui.Center, watch = true } { q =>
    if q.hovered then {
      ui.paint look.colors.path
      over = k
    }
    look.icon icon look.colors.text
  }
  p.clicked
}

-- Where a value starts on a line of the card.
const KEYW int = 76

fn divider = std.ui.rect { w = std.ui.FILL, h = 1, color = look.colors.rule }

-- The node of cell c's program selected, at the thread its label's where
-- is when it is one: main, stable, a thread by its name, its ref or its
-- session.
fn showsource c int = {
  let cell = data.cells[c]
  let w = cell.follows
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Project then continue
    let named = data.same data.threads[t].name w || data.same (data.refname t) w || data.same (data.sessionname t) w
    if w.len > 0 && named then {
      if t != current then pickthread t
      break
    }
  }
  gonode cell.program
}

-- The capabilities, a row each: the handle, the kind and the rights.
fn capabilities p ref Page, compact bool = {
  use std.ui
  ui.box { w = ui.FILL, padx = 16, pady = 12 } {
    look.title "Capabilities" (-1)
    ui.rect { h = 4 }
    if p.state != data.Filled || p.ncaps == 0 then {
      ui.text (if p.state == data.Filled then "None" else if p.state == data.Refused then "Unavailable" else "Reading capabilities…") look.colors.quiet
    } else {
      if p.total > p.ncaps then {
        var count = look.num "Showing the first " p.ncaps
        data.add (ref count) (look.num " of " p.total)
        ui.text count look.colors.quiet
      }
      if !compact then tablerow "Handle" "Kind" "Rights" look.colors.quiet
      for k in 0..p.ncaps {
        let cap = p.caps[k]
        if compact then ui.box { w = ui.FILL, pady = 4, gap = 2 } {
          ui.box { row = true, w = ui.FILL, gap = 8 } {
            ui.text (look.num "" cap.handle) look.colors.quiet
            ui.cut cap.kind look.colors.text ui.Start
          }
          ui.para cap.rights look.colors.quiet
        } else tablerow (look.num "" cap.handle) cap.kind cap.rights look.colors.text
      }
    }
  }
}

fn tablerow a str, b str, r str, color u64 = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = look.ROW, across = ui.Center } {
    ui.box { w = 97 } { ui.cut a color ui.Start }
    ui.box { w = 120 } { ui.cut b color ui.Start }
    ui.box { w = ui.FILL } { ui.cut r color ui.Start }
  }
}

-- A page and every outstanding inspection belong to an exact start.
fn selectedrow -> int = {
  let p = ref pages[0]
  if p.loaded && p.status != LIVE then return -1
  let i = data.cellindex selcell
  if i >= 0 && data.cells[i].incarnation == selinc then i else -1
}

const LIVE int = 256

type Line = rec stamp u64, start int, end int

const CAPS int = 64

-- Page zero belongs to the original Home inspector. Each browser
-- keeps its own log cursor, clear boundary and pending confirmation.
type Page = rec
  id int,
  inc u64,
  visible bool,
  confirm bool,
  asked bool,
  state data.LoadState,
  checking bool,
  ncaps int,
  total int,
  caps arr CAPS data.Capability,
  status int,
  loaded bool,
  unavailable bool,
  nextread opt MonoTime,
  past u64,
  cleared u64,
  nrows int,
  logbytes buffer 8192 byte,
  lines arr 32 Line

const PAGES int = files.BROWSERS + 1

global pages arr PAGES Page

fn selectpage p ref Page, id int, inc u64 = {
  if id != p.id || inc != p.inc then p = Page { id = id, inc = inc, status = LIVE }
  p.confirm = false
  p.asked = false
  p.state = data.Unasked
  p.checking = false
  p.ncaps = 0
  p.total = 0
  if data.live && (!p.loaded || p.status == LIVE) then p.nextread = Some (monotime ())
}

fn watch p ref Page, c int = {
  data.wantcells ()
  p.visible = true
  if c < 0 || p.state != data.Unasked then return
  if !data.live then {
    sample.cellpage p
    p.state = data.Filled
  } else if real.nasks < 32 && real.queuecell real.AskCaps p.id p.inc then p.state = data.Asked
}

-- CAPS is addressed by slot. Keep the reply private until a subsequent
-- ordered CELLS reply confirms the same start still owns the slot.
fn capabilitiesread id int, inc u64, result int = {
  for i in 0..pages.len {
    let p = ref pages[i]
    if p.id != id || p.inc != inc || p.state != data.Asked then continue
    if result < 0 then {
      p.state = data.Refused
      continue
    }
    p.total = result
    p.ncaps = real.nfreshcaps
    for k in 0..p.ncaps { p.caps[k] = real.freshcaps[k] }
    p.checking = true
    data.cellsagain ()
  }
}

fn verify result int = {
  for i in 0..pages.len {
    let p = ref pages[i]
    if !p.checking then continue
    p.checking = false
    let c = data.cellindex p.id
    p.state = if result >= 0 && c >= 0 && data.cells[c].incarnation == p.inc then data.Filled else data.Refused
  }
}

fn deadline -> opt MonoTime = {
  var next = pages[0].nextread
  if !pages[0].visible then next = None
  for i in 1..pages.len {
    if !pages[i].visible then continue
    if let t = pages[i].nextread then {
      if let old = next then { if old <= t then continue }
      next = Some t
    }
  }
  next
}

fn poll = {
  let now = monotime ()
  for i in 0..pages.len {
    let p = ref pages[i]
    if !p.visible then continue
    if let t = p.nextread then {
      if t > now then continue
      p.nextread = Some (now + 1sec)
      if real.nasks < 32 && real.queuecell real.AskLog p.id p.inc then p.nextread = None
    }
  }
}

fn readlog id int, inc u64, result int, s str -> bool = {
  var changed = false
  for i in 0..pages.len {
    let p = ref pages[i]
    if p.id == id && p.inc == inc && read p result s then changed = true
  }
  changed
}

-- A sys_log_header followed by its stdout chunks in order. Join a line
-- split at the console's 256-byte boundary before shaping its UTF-8.
fn read p ref Page, result int, s str -> bool = {
  if result < 16 || result != s.len || (s.len - 16) % 272 != 0 then {
    p.unavailable = true
    return true
  }
  let end = load u64 s 0
  let code = load int s 8
  let count = (s.len - 16) / 272
  if count > 32 || u64 count > end then return false
  if code == LIVE then p.nextread = Some (monotime () + 1sec)
  if p.loaded && !p.unavailable && end == p.past && code == p.status then return false
  p.nrows = 0
  trim p.logbytes
  var continued = false
  for i in 0..count {
    let off = 16 + i * 272
    let n = int (load u32 s (off + 8))
    let seq = end - u64 count + u64 i + 1
    if n <= 0 || n > 256 || seq <= p.cleared then continue
    let diagnostic = load u32 s (off + 268) != 0
    if !continued || diagnostic then {
      p.lines[p.nrows] = Line { stamp = load u64 s off, start = p.logbytes.len }
      p.nrows = p.nrows + 1
    }
    var length = n
    if s[off + 12 + n - 1] == 10 then length = n - 1
    continued = !diagnostic && length == 256
    if length < n && length > 0 && s[off + 11 + length] == 13 then length = length - 1
    for b in s[off + 12..off + 12 + length] { push p.logbytes b }
    p.lines[p.nrows - 1].end = p.logbytes.len
  }
  p.loaded = true
  p.unavailable = false
  p.past = end
  p.status = code
  true
}

-- UTC hours, minutes and seconds at the console write.
fn stamp ns u64 -> buffer 64 byte = {
  var t = buffer 64 byte
  let sec = int (ns / 1000000000 % 86400)
  for i in 0..3 {
    let div = if i == 0 then 3600 else if i == 1 then 60 else 1
    let v = sec / div % (if div == 3600 then 24 else 60)
    if t.len > 0 then push t 58
    push t (digit (v / 10))
    push t (digit (v % 10))
  }
  push t 46
  let ms = int (ns / 1000000 % 1000)
  push t (digit (ms / 100))
  push t (digit (ms / 10 % 10))
  push t (digit (ms % 10))
  push t 90
  t
}

fn logview p ref Page = {
  use std.ui
  ui.box { w = ui.FILL, padx = 16, pady = 12, gap = 4 } {
    ui.box { row = true, w = ui.FILL, across = ui.Center } {
      look.title "Log" (-1)
      ui.rect { w = ui.FILL }
      if p.nrows > 0 then {
        let clear = ui.press 10 { w = 24, h = 24, along = ui.Center, across = ui.Center, hover = look.colors.path } {
          look.icon ui.icons.Trash look.colors.text
        }
        if clear.clicked then {
          p.cleared = p.past
          p.nrows = 0
          ui.again ()
        }
      }
    }
    if p.unavailable then ui.text "Log no longer available" look.colors.quiet
    if !p.unavailable && p.nrows == 0 then ui.text (if p.loaded then "No output" else "Loading…") look.colors.quiet
    if p.past > p.cleared + 32 then ui.text "Earlier output omitted" look.colors.quiet
    for i in 0..p.nrows {
      ui.box { row = true, w = ui.FILL, gap = 8 } {
        ui.text (stamp p.lines[i].stamp) look.colors.quiet
        ui.box { w = ui.FILL } {
          ui.para p.logbytes[p.lines[i].start..p.lines[i].end] look.colors.text
        }
      }
    }
  }
}

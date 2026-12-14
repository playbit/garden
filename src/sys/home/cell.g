-- sys.home.cell: the main area while a cell is selected (docs/home.md
-- 2): at its left the cell's picture, as wide as the main area leaves,
-- and at its right edge the inspector card: its toolbar, the cell's
-- state and Show Source, Pause, Resume and Terminate; its id, its label
-- and its program's memory; and its capabilities.

-- The card's width, and the ground between it and the picture; the card
-- the whole main area mw where that has no room for both, the picture
-- then left out. The page of a cell a Terminate or a Stop ended goes back
-- to the place before it once its row is gone, or to Instances.
const CARDW int = 362

const SPACE int = 8

fn view id int, mw int = {
  use std.ui
  data.wantcell id
  let c = selectedrow ()
  if c < 0 && data.ended == id then {
    data.ended = -1
    if placeat > 0 then {
      placeat = placeat - 1
      visit places[placeat]
    } else choose PageInstances
  }
  ui.box { row = true, w = ui.FILL, h = ui.FILL } {
    if mw > CARDW + SPACE then {
      picture c
      ui.rect { w = SPACE }
    } else ui.rect { w = ui.FILL }
    ui.box { w = look.min CARDW mw, h = ui.FILL, scroll = true, color = look.WHITE, radius = look.CARDROUND } {
      if c < 0 then gone id else card c
      if data.live then {
        divider ()
        logview ()
      }
    }
  }
}

-- The picture of cell c, at the size the card leaves: a client's, which
-- the compositor draws in the box and gives the pointer over it, in grey
-- at half its opacity while the cell is paused; on the sample, whose
-- cells are none of the system's, a stand-in for it. A cell that is no
-- client, a white card that says so; this Home, whose picture is the
-- window, the same with its words; a cell gone, the white card alone.
fn picture c int = {
  use std.ui
  if c < 0 then {
    ui.rect { w = ui.FILL, h = ui.FILL, color = look.WHITE, radius = look.CARDROUND }
    return
  }
  let cell = data.cells[c]
  let paused = cell.state == data.Paused
  if cell.home then placeholder "Garden Home: its picture is this window." else if !cell.client then placeholder "No display output" else if data.live then {
    ui.show (u32 cell.id) paused { w = ui.FILL, h = ui.FILL, radius = look.CARDROUND }
    if !paused then showing = cell.id
  } else {
    ui.box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, color = (if paused then STANDINPAUSED else STANDIN), radius = look.CARDROUND } {
      var t = look.words "The picture of "
      data.add (ref t) cell.label
      ui.text t (if paused then look.GREY else look.WHITE)
    }
  }
}

-- A white card in the picture's place with s centred in it, dim.
fn placeholder s str = {
  use std.ui
  ui.box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, color = look.WHITE, radius = look.CARDROUND } {
    ui.text s look.GREY
  }
}

-- The sample's stand-in for a client's picture, and for a paused one's.
const STANDIN u64 = 0x3C0031F02E912AFB

const STANDINPAUSED u64 = 0x3C00341134113411

-- The cell whose picture, not dimmed, this description shows, -1 for
-- none: sys.home, keys, reads it.
global showing int = -1

-- The card of a cell that is no row: it ended, or was stopped.
fn gone id int = {
  use std.ui
  if status != LIVE && loaded then {
    ui.box { w = ui.FILL, h = 40, padx = 16, along = ui.Center } {
      if status == -2 then ui.title "Faulted" look.BLACK else if status == -1 then ui.title "Stopped" look.BLACK else ui.title (look.num "Exited with code " status) look.BLACK
    }
    return
  }
  ui.rect { h = 24 }
  let t = look.num2 id " is not running."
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
    ui.box { w = ui.FILL, padx = 16, pady = 8 } { ui.para data.cellnote look.GREY }
    divider ()
  }
  ui.box { w = ui.FILL, padx = 16, pady = 12 } {
    look.kv "CID" (look.num "" cell.id) KEYW look.GREY
    look.kv "Source" cell.label KEYW look.GREY
    memory c
    if editor.eligible c then {
      ui.rect { h = 12 }
      if look.button 753 "Edit runtime..." false then editor.open c "sys.runtime" data.MAIN
    }
  }
  divider ()
  capabilities ()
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
  look.kv "Memory" t KEYW look.GREY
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
  ui.box { row = true, w = ui.FILL, h = BARH, color = look.RULE, radius = BARH / 2 } {
    if part > 0 then ui.rect { w = ui.fill part, h = BARH, color = look.BLACK, radius = BARH / 2 }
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
  let controls = !data.inspectonly && !cell.role
  let busy = data.acting == cell.id
  var over = 0
  ui.box { row = true, w = ui.FILL, h = 40, padx = 4, across = ui.Center } {
    ui.rect { w = 4 }
    ui.box { row = true, h = 26, padx = 8, across = ui.Center, color = (if paused && !busy then PAUSEDGROUND else 0) } {
      ui.text (state cell.state busy) look.BLACK
    }
    ui.box { w = ui.FILL, padx = 8 } { ui.cut (tipname tip) look.GREY ui.End }
    if paused && controls && tool 3 ui.icons.Stop (ref over) && !busy then data.stop cell.id
    if cell.program.len > 0 && tool 1 ui.icons.BookOpen (ref over) then showsource c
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

-- The ground of the state Paused.
const PAUSEDGROUND u64 = 0x3C00306E38643B56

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
      ui.paint look.PATH
      over = k
    }
    ui.icon icon false
  }
  p.clicked
}

-- Where a value starts on a line of the card.
const KEYW int = 76

fn divider = std.ui.rect { w = std.ui.FILL, h = 1, color = look.RULE }

-- The node of cell c's program selected, at the thread its label's where
-- is when it is one: main, stable, a thread by its name, its ref or its
-- session.
fn showsource c int = {
  let cell = data.cells[c]
  let w = cell.follows
  for t in 0..data.threads.len {
    let named = data.same data.threads[t].name w || data.same (data.refname t) w || data.same (data.sessionname t) w
    if w.len > 0 && named then {
      if t != current then pickthread t
      break
    }
  }
  gonode cell.program
}

-- The capabilities, a row each: the handle, the kind and the rights.
fn capabilities = {
  std.ui.box { w = std.ui.FILL, padx = 16, pady = 12 } {
    look.title "Capabilities" (-1)
    std.ui.rect { h = 4 }
    tablerow "Handle" "Kind" "Rights" look.GREY
    for k in 0..data.ncaps {
      let cap = data.caps[k]
      tablerow (look.num "" cap.handle) cap.kind cap.rights look.BLACK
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
  if loaded && status != LIVE then return -1
  let i = data.cellindex selcell
  if i >= 0 && data.cells[i].incarnation == selinc then i else -1
}

const LIVE int = 256

global status int = LIVE
global loaded bool
global unavailable bool
global nextread MonoTime = std.timer.NEVER
global past u64
global cleared u64
global nrows int
global logbytes buffer 8192 byte

type Line = rec stamp u64, start int, end int

global lines arr 32 Line

fn openlog id int, inc u64 = {
  if id != selcell || inc != selinc then {
    loaded = false
    unavailable = false
    status = LIVE
    past = 0
    cleared = 0
    nrows = 0
  }
  if data.live && (!loaded || status == LIVE) then nextread = monotime () else nextread = std.timer.NEVER
}

fn deadline -> MonoTime = if selected == PageCell then nextread else std.timer.NEVER

fn poll = {
  nextread = monotime () + 1sec
  if real.nasks < 32 && real.queuecell real.AskLog selcell selinc then nextread = std.timer.NEVER
}

-- A sys_log_header followed by its stdout chunks in order. Join a line
-- split at the console's 256-byte boundary before shaping its UTF-8.
fn readlog id int, inc u64, result int, s str -> bool = {
  if id != selcell || inc != selinc then return false
  if result < 16 || result != s.len || (s.len - 16) % 272 != 0 then {
    unavailable = true
    return true
  }
  let end = load u64 s 0
  let code = load int s 8
  let count = (s.len - 16) / 272
  if count > 32 || u64 count > end then return false
  if code == LIVE then nextread = monotime () + 1sec
  if loaded && !unavailable && end == past && code == status then return false
  nrows = 0
  trim logbytes
  var continued = false
  for i in 0..count {
    let off = 16 + i * 272
    let n = int (load u32 s (off + 8))
    let seq = end - u64 count + u64 i + 1
    if n <= 0 || n > 256 || seq <= cleared then continue
    let diagnostic = load u32 s (off + 268) != 0
    if !continued || diagnostic then {
      lines[nrows] = Line { stamp = load u64 s off, start = logbytes.len }
      nrows = nrows + 1
    }
    var length = n
    if s[off + 12 + n - 1] == 10 then length = n - 1
    continued = !diagnostic && length == 256
    if length < n && length > 0 && s[off + 11 + length] == 13 then length = length - 1
    for b in s[off + 12..off + 12 + length] { push logbytes b }
    lines[nrows - 1].end = logbytes.len
  }
  loaded = true
  unavailable = false
  past = end
  status = code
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

fn logview = {
  use std.ui
  ui.box { w = ui.FILL, padx = 16, pady = 12, gap = 4 } {
    ui.box { row = true, w = ui.FILL, across = ui.Center } {
      look.title "Log" (-1)
      ui.rect { w = ui.FILL }
      if nrows > 0 then {
        let clear = ui.press 10 { w = 24, h = 24, along = ui.Center, across = ui.Center, hover = look.PATH } {
          ui.icon ui.icons.Trash false
        }
        if clear.clicked then {
          cleared = past
          nrows = 0
          ui.again ()
        }
      }
    }
    if unavailable then ui.text "Log no longer available" look.GREY
    if !unavailable && nrows == 0 then ui.text (if loaded then "No output" else "Loading…") look.GREY
    if past > cleared + 32 then ui.text "Earlier output omitted" look.GREY
    for i in 0..nrows {
      ui.box { row = true, w = ui.FILL, gap = 8 } {
        ui.text (stamp lines[i].stamp) look.GREY
        ui.box { w = ui.FILL } { ui.para logbytes[lines[i].start..lines[i].end] look.BLACK }
      }
    }
  }
}

-- Cell visits keep the exact start, even after its slot has been reused.
-- Outline keys follow the cell across snapshots and never alias a later
-- start. Source nodes occupy the negative IDs above this range.
type Target = rec id int, inc u64, label buffer 64 byte

global manage bool
global next int = -files.TOGGLES

fn item id int -> bool = id <= -files.TOGGLES

-- A truncated list can temporarily omit an inspected cell.
fn key id int, inc u64 -> int = {
  for i in 0..files.BROWSERS {
    let pane = ref files.windows[i]
    for j in 0..pane.last + 1 {
      let place = if j == pane.cursor then pane.place else pane.history[j]
      if item place.id && place.target.id == id && place.target.inc == inc then return place.id
    }
  }
  next = next - 1
  next
}

fn row id int -> int = {
  for i in 0..data.ncells { if data.cells[i].key == id then return i }
  -1
}

-- A source-<hash> label names a revision, never a window. Resolve its
-- entry just for the selected row. Other cells need no Source reads.
fn received a real.Ask, result int, text str = {
  let c = row a.cell
  if result != 0 || c < 0 || !data.same data.cells[c].pin a.where then return
  let end = real.lineend text 0
  if end == 0 || end > 128 || end == text.len then return
  trim data.cells[c].entry
  data.add128 (ref data.cells[c].entry) text[0..end]
}

fn name c int -> buffer 64 byte = {
  let r = ref data.cells[c]
  if r.entry.len == 0 then return r.label
  var label = finder.title r.entry
  data.add (ref label) "  ·  "
  data.add (ref label) (look.sourcehash r.pin)[0..6]
  label
}

fn page pane ref files.Browser -> ref cell.Page = ref cell.pages[1 + frame.FILES - pane.window]

-- Home's own children share its memory budget. Pausing its volume
-- service could block the browser that would have to resume it.
fn controllable c int -> bool = manage && !data.cells[c].role && data.cells[c].share != std.ui.mycell

fn refresh pane ref files.Browser = {
  data.cellsagain ()
  if item pane.place.id then selectcell pane
  std.ui.again ()
}

-- Widening a root or revealing an ended cell keeps its original log.
fn selectcell pane ref files.Browser = {
  let id = pane.place.id
  let c = row id
  if c >= 0 then {
    let r = ref data.cells[c]
    pane.place.target = Target { r.id, r.incarnation, name c }
  } else if pane.place.target.inc == 0 then {
    for i in 0..files.BROWSERS {
      let other = ref files.windows[i].place
      if other.id == id && other.target.inc != 0 then pane.place.target = other.target
    }
  }
  let t = pane.place.target
  cell.selectpage (page pane) t.id t.inc
}

-- A client's caption carries the incarnation recorded on its frame.
-- Never navigate a branch editor away from an in-progress change.
fn inspect id int = {
  let i = frame.index id
  let c = data.cellindex id
  if i < 0 || c < 0 || data.cells[c].incarnation != frame.stack[i].inc then return
  if !files.available () then {
    home.selectcell id
    frame.open frame.HOME
    return
  }
  let key = data.cells[c].key
  for n in 0..files.BROWSERS {
    let w = frame.FILES - n
    if frame.index w >= 0 && (files.bywindow w).place.id == key then return frame.open w
  }
  let primary = files.bywindow frame.FILES
  if !files.locked () && primary.editing == files.Browse && !branch.active primary && !sources.here primary.place.id && (primary.place.root == files.GARDEN || files.depth key primary.place.root >= 0) then {
    files.reveal primary key
    frame.open primary.window
    return
  }
  let slot = files.freewindow ()
  if slot < 0 then {
    trim revision.warning
    data.add128 (ref revision.warning) "Close a browser window to inspect this cell."
    std.ui.again ()
    return
  }
  let w = frame.FILES - slot
  files.windows[slot] = files.Browser { window = w }
  files.showplace (files.bywindow w) { root = files.CELLS, id = key }
  frame.open w
}

fn list pane ref files.Browser = {
  use std.ui
  data.wantcells ()
  ui.box { row = true, w = ui.FILL, h = 44, padx = 16, across = ui.Center, gap = 8 } {
    ui.cuttitle "This instance" look.colors.text ui.Start
    if data.cellsstate == data.Filled then ui.label (look.num "" data.ncells) look.colors.quiet 12 false
  }
  files.rule ()
  if data.cellsstate != data.Filled then return look.note "Reading cells…"
  if data.truncated then look.note "Showing the first available cells and display clients."
  ui.list 31 { w = ui.FILL, h = ui.FILL, padx = 8, pady = 6 } data.ncells 36 { i =>
    let r = ref data.cells[i]
    let p = ui.press (-r.key) { row = true, w = ui.FILL, h = 36, padx = 8, gap = 8, across = ui.Center, hover = look.colors.hover, radius = 4 } {
      look.icon (if r.client || r.home then ui.icons.Display else ui.icons.Window) look.colors.text
      ui.cut (name i) look.colors.text ui.Start
      ui.label (look.num "CID " r.id) look.colors.quiet 11 false
      ui.label (cell.state r.state false) look.colors.quiet 11 false
      look.icon ui.icons.ChevronRight look.colors.text
    }
    if p.clicked then files.reveal pane r.key
  }
}

fn view pane ref files.Browser, w int = {
  use std.ui
  let p = page pane
  let t = pane.place.target
  let c = if p.loaded && p.status != cell.LIVE then -1 else row pane.place.id
  cell.watch p c
  if c >= 0 then {
    let r = ref data.cells[c]
    if r.pin.len > 0 && r.entry.len == 0 && !p.asked then p.asked = real.offer real.AskEntry r.key "" r.pin ""
    pane.place.target.label = name c
  } else p.confirm = false
  ui.key (files.itemkey pane.place.id)
  ui.box { w = ui.FILL, h = ui.FILL } {
    ui.box { row = true, w = ui.FILL, h = 40, padx = 16, gap = 8, across = ui.Center } {
      look.icon ui.icons.Volume look.colors.text
      ui.cuttitle pane.place.target.label look.colors.text ui.Start
      if c >= 0 && data.cells[c].client && !data.cells[c].home then {
        if look.button 73 "Show Window" false then frame.open t.id
      } else if w >= 356 && pane.window != frame.FILES && look.button 74 (files.homecommand ()) false then files.home pane.place.id
      if c >= 0 && look.button 83 "Refresh" false then refresh pane
    }
    ui.box { w = ui.FILL, h = ui.FILL, scroll = true, clip = true, color = look.colors.window } {
      if c < 0 then {
        if row pane.place.id < 0 && data.cellindex t.id >= 0 then ui.box { w = ui.FILL, pad = 16, gap = 6 } {
          ui.title (look.num "Run ended   ·   Cell " t.id) look.colors.text
          ui.para "Another run is using this cell number." look.colors.quiet
        } else cell.gone p t.id
      } else properties p c w
      files.rule ()
      cell.logview p
      if c >= 0 then {
        files.rule ()
        cell.capabilities p (w < 494)
      }
    }
    footer pane p c w
  }
}

fn properties p ref cell.Page, c int, w int = {
  use std.ui
  let r = ref data.cells[c]
  let busy = data.acting == r.id && data.actinginc == r.incarnation
  let paused = r.state == data.Paused
  let controls = controllable c && r.state != data.Stopped && data.acting < 0
  if !controls || !paused then p.confirm = false
  ui.box { row = true, w = ui.FILL, h = 48, padx = 16, gap = 8, across = ui.Center } {
    ui.rect { w = 7, h = 7, radius = 4, color = (if paused then 0x3C000000341439AB else 0x3C00305733A1201C) }
    ui.cuttitle (cell.state r.state busy) look.colors.text ui.Start
    if !controllable c && !r.role then ui.label "View only" look.colors.quiet 11 false
    ui.label (look.num (if w >= 400 then "This instance   /   Cell " else "Cell ") r.id) look.colors.quiet 12 false
  }
  files.rule ()
  if p.confirm then ui.box { w = ui.FILL, pad = 16, gap = 8 } {
    ui.reveal ()
    ui.title "Stop this cell?" look.colors.text
    ui.para "This ends the cell and its children for everyone using them. Unsaved work may be lost." look.colors.text
    ui.box { w = ui.FILL, row = true, gap = 8, along = ui.End } {
      if look.button 95 "Cancel" false then {
        p.confirm = false
        ui.again ()
      }
      if look.button 96 "Stop Cell" true then {
        p.confirm = false
        data.stop r.id
      }
    }
  }
  ui.box { w = ui.FILL, padx = 16, pady = 14, gap = 2 } {
    if data.noted == r.id && data.cellnote.len > 0 then ui.para data.cellnote look.colors.quiet
    if r.role then look.kv "Role" "System" cell.KEYW look.colors.quiet else if r.client then look.kv "Role" "Window" cell.KEYW look.colors.quiet
    let preview = editor.preview r.id r.incarnation
    if preview >= 0 then {
      look.kv "Entry" editor.previews[preview].name cell.KEYW look.colors.quiet
      look.kv "Draft" (std.base58.encode editor.previews[preview].root) cell.KEYW look.colors.quiet
    } else {
      if r.program.len > 0 then look.kv "Entry" r.program cell.KEYW look.colors.quiet
      if r.entry.len > 0 then look.kv "Entry" r.entry cell.KEYW look.colors.quiet
      if r.pin.len > 0 then look.kv "Revision" (look.sourcehash r.pin) cell.KEYW look.colors.quiet
      if r.follows.len > 0 then look.kv "Source" r.follows cell.KEYW look.colors.quiet
    }
  }
  files.rule ()
  ui.box { w = ui.FILL, padx = 16, pady = 12, gap = 4 } {
    ui.title "Resources" look.colors.text
    cell.memory c
  }
}

fn footer pane ref files.Browser, p ref cell.Page, c int, w int = {
  use std.ui
  ui.box { w = ui.FILL, h = 48, row = true, padx = 12, gap = 8, across = ui.Center, color = look.colors.chrome } {
    if c < 0 || w >= (if data.cells[c].named then 470 else 400) then {
      if look.button 71 "Running Cells" false then files.reveal pane files.CELLS
    }
    if c < 0 then return
    let r = ref data.cells[c]
    let preview = editor.preview r.id r.incarnation
    if preview >= 0 then {
      if look.button 72 "Show Source" false then editor.inspect preview
    } else if r.pin.len > 0 then {
      if look.button 72 "Show Source" false then revision.show (look.unhex r.pin) 0
    } else if r.named && look.button 72 "Browse Current Source" false then editor.currententry r
    ui.rect { w = ui.FILL }
    if !controllable c || r.state == data.Stopped || data.acting >= 0 || p.confirm then return
    if r.state == data.Paused then {
      if look.button 93 "Resume" true then data.resume r.id
      if look.button 92 "Stop..." false then {
        p.confirm = true
        ui.again ()
      }
    } else if look.button 94 "Pause" true then data.pause r.id
  }
}

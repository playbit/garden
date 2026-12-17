-- The launcher supplies this page only when it has a filesystem and
-- can attach views. At most one operation is outstanding. The two
-- coroutines exchange ownership of the request and list at each turn.
type Action = enum#u32 Browse#0 | Open#1 | Create#2 | Rename#3 | Alias#4 | Duplicate#5 | Close#6 | Retry#7

type Entry = rec name buffer 255 byte, id int, desktop bool

const LIMIT int = 128

-- Enumeration yields between files. Present only the last complete
-- reply so every visible entry has its measured label.
global catalog buffer LIMIT Entry

global rows buffer LIMIT Entry
global original int
global name buffer 255 byte
global unsaved bool
global committed bool
global entry arr 32 byte

type Binding = rec code arr 32 byte, argument arr 32 byte, missing bool

-- Set only for an explicit Open. Keep the original selection until Add
-- finishes, even if the selected row is an alias.
global offer opt std.session.Record

global queries opt rchan arr 32 byte
global replies opt wchan Binding
global selected Entry
global scene u32
global requests opt wchan Action
global answers opt rchan std.fs.Status
global busy bool
global pending Action
global lost bool
global status std.fs.Status
global input arr 255 byte
global field std.ui.Field
global editing Action
global focus bool
global source arr 32 byte

-- Only the live desktop services the gateway and file replies.
fn available -> bool = if requests then data.live else false

fn retained result int, text str = {
  if result == 0 && real.starts text "ready locally" then dispatch pending else done (Some std.fs.Unavailable)
}

-- Source reads the immutable closure. The declaration is checked before
-- supplying a grant even when a binary with this code hash is cached.
fn resolve hash arr 32 byte = {
  if !real.queue real.AskOpener 0 "std.open_file.OpenFile" (fs.shared.hex hash) "" then resolvedentry (-1) "" ""
}

-- An installed program with an incompatible argument cannot be
-- repaired by fetching it again.
fn resolvedentry result int, text str, hash str = {
  if result > 0 && pending == Open && real.queue real.AskStatus (-1) "" hash "" then return
  var answer = Binding { }
  if result == 0 && text.len == 130 && text[64] == 32 && look.ishex text[0..64] && look.ishex text[65..129] then {
    answer = Binding { look.unhex text[0..64], look.unhex text[65..129], false }
  }
  select { send replies answer _ => { } }
}

fn checked result int, text str = {
  let missing = result == 0 && (real.starts text "absent " || real.starts text "published " || real.starts text "fetching " || real.starts text "failed ")
  select { send replies Binding { missing = missing } _ => { } }
}

fn dispatch action Action = {
  select {
    send requests action ok => if !ok then done None
    default => done None
  }
}

fn ask action Action = {
  if busy then return
  offer = None
  pending = action
  committed = false
  lost = false
  busy = true
  status = std.fs.Ok
  std.ui.again ()
  if action == Create || action == Duplicate || action == Rename || action == Alias then {
    trim name
    for b in input[0..field.len] {
      if b == 47 || b < 32 then {
        done (Some std.fs.Invalid)
        return
      }
      push name b
    }
    if name.len == 0 || data.same name "." || data.same name ".." then {
      done (Some std.fs.Invalid)
      return
    }
  }
  if action == Create || action == Duplicate then {
    let hash = if action == Duplicate then entry else source
    if std.ap.equal hash (arr 32 byte) || !real.queue real.AskOnDemand (-1) "" (fs.shared.hex hash) "" then done (Some std.fs.Unavailable)
  } else dispatch action
}

-- Show the failure first, but let the person return to the live
-- drawing to finish a stroke before retrying.
fn done result opt std.fs.Status = {
  use std.ui std.fs
  busy = false
  rows = catalog
  most = 1
  for i in 0..rows.len {
    var r = ui.latin.shaperun rows[i].name (ui.latin.medium ())
    let cost = panel.packets r 0 r.glyphs.len
    shorten[i] = cost > NAMEPACKETS
    most = look.max most (look.min cost NAMEPACKETS)
  }
  if let r = result then status = r else {
    status = fs.Offline
    answers = None
    requests = None
  }
  if status != fs.Ok || scene == 0 || pending == Alias then frame.open frame.FILES else frame.open frame.SHEET
  if status == fs.Ok || committed || unsaved then {
    editing = Browse
    if frame.front () == frame.FILES then ui.letgo ()
  }
  ui.again ()
}

fn edit action Action, name str = {
  frame.open frame.FILES
  offer = None
  editing = action
  status = std.fs.Ok
  let _ = std.ui.set (ref field) input name
  field.anchor = 0
  focus = true
  keywish = HOMEKEYS
  std.ui.again ()
}

fn error -> str = {
  use std.fs
  if lost then return "The program stopped. Reopen the last save."
  if unsaved && status == fs.Busy then return "Finish a stroke to save before switching."
  if unsaved && status != fs.Stale then return "Changes are still in memory. Save before switching."
  if committed then return "File saved. Could not open the drawing."
  match status {
    fs.Stale => "The view closed unexpectedly. Select the drawing to reopen it."
    fs.Busy => "Home is busy. Try again."
    fs.Occupied => "That name is already taken."
    fs.Invalid => if editing == Browse then "This session could not be opened." else "Use one name without a slash."
    fs.DanglingAlias => "This alias has lost its drawing."
    fs.Full => "No room for another file or view."
    fs.Conflict => "The file changed. Open it again to continue."
    fs.Unavailable => "The saved program is unavailable."
    fs.Denied => "No permission to change this file."
    fs.Missing => "The file could not be found."
    fs.Damaged => "This drawing could not be read."
    _ => "The filesystem is unavailable."
  }
}

const HOME int = 1

fn button key int, text str, icon std.ui.icons.Icon, primary bool -> bool = {
  use std.ui
  let p = ui.press key { row = true, across = ui.Center, h = 24, padx = 8, gap = 5, color = (if primary then look.DARKGREY else look.BUTTON), hover = (if primary then look.BLACK else look.SELCHROME), radius = 6 } { _ =>
    ui.icon icon primary
    ui.label text (look.ink primary) 11 false
  }
  p.clicked && (!busy || key == HOME)
}

-- The list describes only visible rows and the kit's overscan. Count
-- one box, an icon and a possible ellipsis in addition to the largest
-- number of font packets in a name, measured when the listing arrived.
global most int = 1

fn listcost -> int = look.min rows.len (std.ui.winh / 32 + 2 + 2 * std.ui.OVERSCAN) * (most + 3)

fn folder desktop bool = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = 32, padx = 10, gap = 7, across = ui.Center, color = look.LIGHTGREY } {
    ui.icon (if desktop then ui.icons.Display else ui.icons.Folder) false
    ui.title (if desktop then "Desktop" else "Drawings") look.BLACK
  }
}

-- Alternating fonts can take one scene node per character. Leave room
-- for the other windows even with 68 rows including overscan at 1600 units.
-- Keep both ends of such names, including any distinguishing number.
-- Only the label changes. Opening and renaming use the complete entry.
const NAMEPACKETS int = 16

global shorten arr LIMIT bool

fn filename i int = {
  use std.ui
  let name = rows[i].name
  if !shorten[i] then {
    ui.cut name look.BLACK ui.Start
    return
  }
  var label = buffer 18 byte
  let first = ui.latin.prefix name 8
  var last = look.max first (name.len - 7)
  while last < name.len && name[last] & 192 == 128 { last = last + 1 }
  for b in name[0..first] { push label b }
  for b in "…" { push label b }
  for b in name[last..name.len] { push label b }
  ui.cut label look.BLACK ui.Start
}

fn file i int = {
  use std.ui
  let r = rows[i]
  let active = r.id == selected.id
  let p = ui.press (100 + i) { row = true, h = 32, w = ui.FILL, across = ui.Center, padx = 12, gap = 7, color = (if active then look.SELCHROME else look.WHITE), hover = (if active then look.SELCHROME else look.HOVER) } { _ =>
    ui.icon (if r.desktop then ui.icons.ArrowNorthEast else ui.icons.File) false
    filename i
  }
  if p.clicked && !busy then {
    editing = Browse
    choice = r
    ask Open
  }
}

-- The volume enumerates Drawings followed by Desktop. Each gets a
-- heading and, when empty, a single explanatory row.
fn listing = {
  use std.ui
  var split = 0
  while split < rows.len && !rows[split].desktop { split = split + 1 }
  let second = 1 + look.max 1 split
  let total = second + 1 + look.max 1 (rows.len - split)
  ui.list 15 { w = ui.FILL, h = ui.FILL, color = look.WHITE } total 32 { i =>
    if i == 0 || i == second then folder (i == second) else {
      let desktop = i > second
      if if desktop then split == rows.len else split == 0 then ui.box { padx = 12, along = ui.Center } {
        if !busy then ui.text (if desktop then "No aliases" else "No drawings yet") look.DARKGREY
      } else file (if desktop then split + i - second - 1 else i - 1)
    }
  }
}

global choice Entry

fn browser w int = {
  use std.ui std.ui.icons std.fs
  ui.box { row = true, w = ui.FILL, h = 42, padx = 8, gap = 8, across = ui.Center } {
    if button HOME "Home" icons.ChevronLeft false then frame.open frame.HOME
    ui.rect { w = ui.FILL }
    if button 2 "New Drawing" icons.Plus true then edit Create ""
  }
  ui.rect { w = ui.FILL, h = 1, color = look.MENURULE }
  listing ()
  ui.rect { w = ui.FILL, h = 1, color = look.MENURULE }
  if editing != Browse && !busy then editor ()
  if !busy && !unsaved && status == fs.Unavailable then if let record = offer then {
    ui.box { w = ui.FILL, pad = 12, gap = 7, color = look.WHITE } {
      ui.cuttitle choice.name look.BLACK ui.Start
      ui.text (error ()) look.BLACK
      ui.para "Get this version from a publisher and keep it for offline use? It can read and edit this file." look.BLACK
      ui.para (std.base58.encode record.entry) look.GREY
      ui.box { w = ui.FILL, row = true, gap = 8, along = ui.End } {
        if button 12 "Cancel" icons.Cross false then {
          offer = None
          status = fs.Ok
          ui.again ()
        }
        if button 13 "Get and Keep" icons.Plus true then sharing.keep record.entry choice.name
      }
    }
    return
  }
  if status != fs.Ok || unsaved then ui.box { w = ui.FILL, padx = 10, pady = 8, gap = 6, color = look.WHITE } {
    ui.para (error ()) look.BLACK
    if unsaved && button 11 "Retry Save" icons.Reload false then ask Retry
  }
  if busy then ui.box { padx = 10, pady = 12 } {
    ui.text "Opening…" look.BLACK
  } else if selected.id == 0 then ui.box { w = ui.FILL, padx = 10, pady = 12, gap = 6 } {
    ui.text (if rows.len == 0 then "Choose New Drawing to begin." else "Choose a drawing or start a new one.") look.BLACK
  } else if editing == Browse then {
    if selected.desktop then for item in rows {
      if item.id == original then ui.box { row = true, w = ui.FILL, padx = 10, pady = 5, gap = 6 } {
        ui.text "Alias of" look.DARKGREY
        ui.cut item.name look.BLACK ui.Start
      }
    }
    let narrow = w < 422
    ui.box { row = !narrow, w = ui.FILL, padx = 8, pady = 8, gap = 7, across = (if narrow then ui.Start else ui.Center) } {
      if button 3 "Rename" icons.Rename false then edit Rename selected.name
      if !selected.desktop && button 4 "Make Desktop Alias" icons.ArrowNorthEast false then edit Alias selected.name
      if button 5 "Duplicate" icons.Copy false then edit Duplicate (copyname ())
    }
  }
}

fn copyname -> buffer 255 byte = {
  var name = selected.name
  if name.len <= 250 then for b in " copy" { push name b }
  name
}

fn editor = {
  use std.ui
  let prompt = match editing {
    Create => "New drawing"
    Alias => "Desktop alias"
    Duplicate => "Private copy of the last save"
    _ => "Rename"
  }
  ui.box { w = ui.FILL, padx = 10, pady = 8, color = look.WHITE } { ui.title prompt look.BLACK }
  ui.box { row = true, w = ui.FILL, h = 44, padx = 10, gap = 6, across = ui.Center, color = look.WHITE } {
    if focus then {
      ui.grab ()
      focus = false
    }
    var cancel = false
    if frame.front () == frame.FILES then for i in 0..ui.keyn {
      if ui.keyevents[i].logical == ui.KEY_ESC then cancel = true
    }
    let submit = ui.hinted 8 (ref field) input { w = ui.FILL, pad = 7, color = look.WHITE, border = 0.5, bordercolor = look.OUTLINE, radius = 2 } look.BLACK "Name" look.GREY
    if button 9 "Cancel" ui.icons.Cross false || cancel then {
      editing = Browse
      status = std.fs.Ok
      ui.letgo ()
      ui.again ()
    } else if button 10 (if editing == Create then "Create" else if editing == Duplicate then "Duplicate" else if editing == Alias then "Make Alias" else "Rename") ui.icons.Checkmark true || submit then ask editing
  }
}

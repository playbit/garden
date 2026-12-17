-- The launcher supplies this page only when it has a filesystem and
-- can attach views. At most one operation is outstanding. The two
-- coroutines exchange ownership of the request and list at each turn.
type Action = enum#u32 Browse#0 | Open#1 | Create#2 | Rename#3 | Alias#4 | Duplicate#5 | Close#6 | Retry#7

type Entry = rec name buffer 255 byte, id int, desktop bool

const LIMIT int = 128

global rows buffer LIMIT Entry
global original int
global name buffer 255 byte
global unsaved bool
global committed bool
global entry arr 32 byte

type Binding = rec code arr 32 byte, argument arr 32 byte

global queries opt rchan arr 32 byte
global replies opt wchan Binding
global selected Entry
global scene u32
global visible bool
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
global code arr 32 byte
global protocol arr 32 byte

const ARGUMENT str = "std.open_file.OpenFile"

-- Ask for an exact local source closure before creating the first file.
-- Once pinned, reopening never consults a moving name.
fn prepare = {
  busy = true
  if std.ap.equal source (arr 32 byte) then {
    if real.queue real.AskDrawing 0 ARGUMENT "main" "" then return
  } else {
    dispatch Browse
    return
  }
  done (Some std.fs.Busy)
}

-- The local library selects the supported declaration, even when there
-- is no Sketch template. Never learn that identity from a file.
fn resolved name str, result int, text str = {
  if data.same name ARGUMENT then {
    if result == 0 && text.len > 64 && text[64] == 32 && look.ishex text[0..64] then {
      protocol = look.unhex text[0..64]
      if real.queue real.AskDrawing 0 "sketch.window.main" "main" "" then return
    }
    dispatch Browse
    return
  }
  if result == 0 && text.len >= 130 && text[64] == 32 && look.ishex text[0..64] && look.ishex text[65..129] && std.ap.equal code (look.unhex text[65..129]) then source = look.unhex text[0..64]
  dispatch Browse
}

fn retained result int, text str = {
  if result == 0 && real.starts text "ready locally" then dispatch pending else done (Some std.fs.Unavailable)
}

-- Source reads the immutable closure. The declaration is checked before
-- supplying a grant even when a binary with this code hash is cached.
fn resolve hash arr 32 byte = {
  if !real.queue real.AskOpener 0 ARGUMENT (fs.shared.hex hash) "" then resolvedentry (-1) ""
}

fn resolvedentry result int, text str = {
  var answer = Binding { }
  if result == 0 && text.len == 130 && text[64] == 32 && look.ishex text[0..64] && look.ishex text[65..129] then {
    answer = Binding { look.unhex text[0..64], look.unhex text[65..129] }
  }
  select { send replies answer _ => { } }
}

fn dispatch action Action = {
  select {
    send requests action ok => if !ok then done None
    default => done None
  }
}

fn ask action Action = {
  if busy then return
  if action == Open || action == Create || action == Duplicate || action == Rename then {
    rolled = false
    browsing = false
  }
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
    pending = action
    let hash = if action == Duplicate then entry else source
    if std.ap.equal hash (arr 32 byte) || !real.queue real.AskOnDemand (-1) "" (fs.shared.hex hash) "" then done (Some std.fs.Unavailable)
  } else dispatch action
}

-- Show the failure first, but let the person return to the live
-- drawing to finish a stroke before retrying.
fn done result opt std.fs.Status = {
  busy = false
  if let r = result then status = r else {
    status = std.fs.Offline
    answers = None
    requests = None
  }
  if status != std.fs.Ok || selected.id == 0 then {
    browsing = true
    listrolled = false
  }
  if status == std.fs.Ok || committed || unsaved then {
    editing = Browse
    if visible then std.ui.letgo ()
  }
  std.ui.again ()
}

fn edit action Action, name str = {
  browsing = true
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
    fs.Conflict => "The drawing changed. Reopen it to continue."
    fs.Unavailable => "The saved program is unavailable."
    fs.Denied => "No permission to change this file."
    fs.Missing => "The file could not be found."
    fs.Damaged => "This drawing could not be read."
    _ => "The filesystem is unavailable."
  }
}

const BLUE u64 = 0x3C00366C2F600000
const GREY u64 = 0x3C003A003A003A00
const RULE u64 = 0x3C00320032003200
const HOME int = 1

fn button key int, text str, icon std.ui.icons.Icon, primary bool -> bool = {
  use std.ui
  let p = ui.press key { row = true, across = ui.Center, h = 28, padx = 9, gap = 6, border = 1, bordercolor = RULE, color = (if primary then BLUE else look.WHITE), hover = (if primary then look.BLACK else look.PATH), radius = 3 } { _ =>
    ui.icon icon primary
    ui.text text (look.ink primary)
  }
  p.clicked && (!busy || key == HOME)
}

fn folder desktop bool = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = 32, padx = 10, gap = 7, across = ui.Center, color = look.LIGHTGREY } {
    ui.icon (if desktop then ui.icons.Display else ui.icons.Folder) false
    ui.title (if desktop then "Desktop" else "Drawings") look.BLACK
  }
  var count = 0
  for i in 0..rows.len {
    let r = rows[i]
    if r.desktop != desktop then continue
    count = count + 1
    let active = r.id == selected.id
    let p = ui.press (100 + i) { row = true, h = 34, w = ui.FILL, across = ui.Center, padx = 12, gap = 7, color = (if active then BLUE else look.WHITE), hover = (if active then BLUE else GREY) } { _ =>
      ui.icon (if desktop then ui.icons.ArrowNorthEast else ui.icons.File) active
      ui.cut r.name (look.ink active) ui.Start
    }
    if p.clicked && !busy then {
      editing = Browse
      choice = r
      ask Open
    }
  }
  if count == 0 && !busy then ui.box { padx = 12, pady = 10 } {
    ui.text (if desktop then "No aliases" else "No drawings yet") look.DARKGREY
  }
}

global choice Entry
global listrolled bool
global rolled bool
global browsing bool
global activated opt rchan bool

fn activate = {
  if visible && !busy && !rolled && editing == Browse && browsing then {
    browsing = false
    std.ui.again ()
  }
}

fn leave = {
  visible = false
  editing = Browse
  listrolled = false
  std.ui.letgo ()
  std.ui.again ()
}

fn browser = {
  use std.ui std.ui.icons std.ap
  ui.box { row = true, w = ui.FILL, h = 42, padx = 8, gap = 8, across = ui.Center } {
    if button HOME "Home" icons.ChevronLeft false then leave ()
    ui.rect { w = ui.FILL }
    if !ap.equal source (arr 32 byte) && button 2 "New Drawing" icons.Plus true then edit Create ""
  }
  ui.rect { w = ui.FILL, h = 1, color = RULE }
  ui.box { w = ui.FILL, h = ui.FILL, scroll = true, color = look.WHITE } {
    folder false
    folder true
  }
  ui.rect { w = ui.FILL, h = 1, color = RULE }
  if editing != Browse && !busy then editor ()
  if status != std.fs.Ok || unsaved then ui.box { w = ui.FILL, padx = 10, pady = 8, gap = 6, color = look.WHITE } {
    ui.para (error ()) look.BLACK
    if unsaved && button 11 "Retry Save" icons.Reload false then ask Retry
  }
  if busy then ui.box { padx = 10, pady = 12 } {
    ui.text "Opening…" look.BLACK
  } else if selected.id == 0 then ui.box { w = ui.FILL, padx = 10, pady = 12, gap = 6 } {
    if ap.equal source (arr 32 byte) then {
      ui.para "Import the matching Sketch source into main to start drawing." look.BLACK
      if button 7 "Check Source" icons.Reload false then prepare ()
    } else ui.text (if rows.len == 0 then "Choose New Drawing to begin." else "Choose a drawing or start a new one.") look.BLACK
  } else if editing == Browse then {
    if selected.desktop then for item in rows {
      if item.id == original then ui.box { row = true, w = ui.FILL, padx = 10, pady = 5, gap = 6 } {
        ui.text "Alias of" look.DARKGREY
        ui.cut item.name look.BLACK ui.Start
      }
    }
    let narrow = ui.winw < 422
    ui.box { row = !narrow, w = ui.FILL, padx = 8, pady = 8, gap = 7, across = (if narrow then ui.Start else ui.Center) } {
      if button 3 "Rename" icons.Rename false then edit Rename selected.name
      if !selected.desktop && button 4 "Make Desktop Alias" icons.ArrowNorthEast false then edit Alias selected.name
      if button 5 "Duplicate" icons.Copy false then edit Duplicate (copyname ())
    }
  }
}

-- Keep room for the full sheet and its tools beside the browser.
fn view = {
  use std.ui
  let compact = ui.winw < 1092
  let paper = scene != 0 && !busy
  let pad = if compact then 6 else 20
  let height = ui.min 789 (ui.winh - 2 * pad)
  let width = ui.min 456 (ui.winw - 2 * pad)
  let sheet = ui.min 760 (ui.winw - 2 * pad - (if compact then 0 else width + 24))
  let filesonly = !paper || editing != Browse
  let canroll = editing == Browse && !busy
  let listup = canroll && (if compact && paper then !browsing && !rolled else listrolled)
  let sheetup = rolled || compact && !listup
  ui.box { w = ui.FILL, h = ui.FILL, row = !compact, pad = pad, gap = (if compact then 6 else 24), across = (if compact then ui.Center else ui.Start), along = (if compact then ui.Start else ui.Center), color = 0x3C00387536AE32D0 } {
    let title = if unsaved && listup then "My Garden (Save pending)" else "My Garden"
    let a = frame.window 21 title width (ui.min 552 (height - (if compact && paper then 28 else 0))) (filesonly || browsing || sheetup) listup {
      browser ()
    }
    if a == frame.Close then leave ()
    if a == frame.Select || a == frame.Roll && canroll then {
      browsing = a == frame.Select || listup
      listrolled = !browsing
      if listrolled then rolled = false
      ui.again ()
    }
    if paper then {
      let b = frame.window 22 selected.name sheet (height - (if compact then 28 else 0)) (!filesonly && (!browsing || listup)) sheetup {
        ui.show scene false { w = ui.FILL, h = ui.FILL }
      }
      if b == frame.Close then ask Close
      if b == frame.Select || b == frame.Roll then {
        rolled = b == frame.Roll && !sheetup
        browsing = rolled
        if rolled then listrolled = false
        ui.again ()
      }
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
    for i in 0..ui.keyn { if ui.keyevents[i].logical == ui.KEY_ESC then cancel = true }
    let submit = ui.hinted 8 (ref field) input { w = ui.FILL, pad = 7, color = look.WHITE, border = 1, bordercolor = BLUE } look.BLACK "Name" look.GREY
    if button 9 "Cancel" ui.icons.Cross false || cancel then {
      editing = Browse
      status = std.fs.Ok
      ui.letgo ()
      ui.again ()
    } else if button 10 (if editing == Create then "Create" else if editing == Duplicate then "Duplicate" else if editing == Alias then "Make Alias" else "Rename") ui.icons.Checkmark true || submit then ask editing
  }
}

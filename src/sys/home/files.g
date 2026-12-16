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
global pinned bool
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

-- Ask for an exact local source closure before creating the first file.
-- Once pinned, reopening never consults a moving name.
fn prepare = {
  busy = true
  if std.ap.equal source (arr 32 byte) then {
    if real.queue real.AskDrawing 0 "sketch.named" "main" "" then return
  } else if real.queue real.AskStatus (-1) "" (fs.shared.hex source) "" then return
  done (Some std.fs.Busy)
}

fn resolved result int, text str = {
  if result == 0 && text.len >= 130 && text[64] == 32 && look.ishex text[0..64] && look.ishex text[65..129] && std.ap.equal code (look.unhex text[65..129]) then source = look.unhex text[0..64]
  dispatch Browse
}

fn retained creating bool, result int, text str = {
  pinned = result == 0 && (if creating then real.starts text "ready locally" else real.starts text "on-demand " || real.starts text "installed ")
  if !creating then dispatch Browse else if pinned then dispatch pending else done (Some std.fs.Unavailable)
}

fn dispatch action Action = {
  select {
    send requests action ok => if !ok then done None
    default => done None
  }
}

fn ask action Action = {
  if busy then return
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
    if std.ap.equal source (arr 32 byte) || !real.queue real.AskOnDemand (-1) "" (fs.shared.hex source) "" then done (Some std.fs.Unavailable)
  } else dispatch action
}

fn done result opt std.fs.Status = {
  busy = false
  if let r = result then status = r else {
    status = std.fs.Offline
    answers = None
    requests = None
  }
  if status == std.fs.Ok || committed || unsaved then {
    editing = Browse
    if visible then std.ui.letgo ()
  }
  std.ui.again ()
}

fn edit action Action, name str = {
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
  if lost then return "Sketch stopped. Reopen the drawing from its last save."
  if unsaved && status == fs.Busy then return "Finish a stroke to save before switching."
  if unsaved && status != fs.Stale then return "Changes are still in memory. Save before switching."
  if committed then return "File saved. Could not open the drawing."
  match status {
    fs.Stale => "The view closed unexpectedly. Select the drawing to reopen it."
    fs.Busy => "Home is busy. Try again."
    fs.Occupied => "That name is already taken."
    fs.Invalid => "Use one name without a slash."
    fs.DanglingAlias => "This alias has lost its drawing."
    fs.Full => "No room for another file or view."
    fs.Conflict => "The drawing changed. Reopen it to continue."
    fs.Unavailable => "This Sketch revision is unavailable."
    fs.Denied => "No permission to change this file."
    fs.Missing => "The file could not be found."
    fs.Damaged => "This drawing could not be read."
    _ => "The filesystem is unavailable."
  }
}

const BLUE u64 = 0x3C00366C2F600000
const GREY u64 = 0x3C003A003A003A00
const RULE u64 = 0x3C00320032003200
const WIDTH int = 224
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

fn view = {
  use std.ui
  ui.box { w = ui.FILL, h = ui.FILL, color = GREY } {
    use std.ui.icons std.ap
    ui.box { row = true, w = ui.FILL, h = 46, padx = 10, gap = 8, across = ui.Center } {
      if button HOME "Home" icons.ChevronLeft false then {
        visible = false
        editing = Browse
        ui.letgo ()
        ui.again ()
      }
      if !ap.equal source (arr 32 byte) && button 2 "New Drawing" icons.Plus true then edit Create ""
      ui.rect { w = 4 }
      if selected.id > 0 then {
        ui.box { w = ui.FILL, clip = true, row = true, across = ui.Center, gap = 8 } {
          ui.cuttitle selected.name look.BLACK ui.Start
          if selected.desktop then for item in rows {
            if item.id == original then {
              ui.text "Alias of" look.DARKGREY
              ui.cut item.name look.DARKGREY ui.Start
            }
          }
        }
        if button 3 "Rename" icons.Rename false then edit Rename selected.name
        if !selected.desktop && button 4 "Make Desktop Alias" icons.ArrowNorthEast false then edit Alias selected.name
        if button 5 "Duplicate" icons.Copy false then edit Duplicate (copyname ())
        if button 6 "Close" icons.Cross false then ask Close
      }
    }
    ui.rect { w = ui.FILL, h = 1, color = RULE }
    if editing != Browse && !busy then editor ()
    if status != std.fs.Ok || unsaved then ui.box { row = true, across = ui.Center, w = ui.FILL, padx = 12, pady = 6, gap = 8, color = look.WHITE } {
      ui.text (error ()) look.BLACK
      if unsaved && button 11 "Retry Save" icons.Reload false then ask Retry
    }
    ui.box { row = true, w = ui.FILL, h = ui.FILL } {
      ui.box { w = WIDTH, h = ui.FILL, scroll = true, color = look.WHITE } {
        folder false
        folder true
      }
      ui.rect { w = 1, h = ui.FILL, color = RULE }
      if scene != 0 && !busy then ui.show scene false { w = ui.FILL, h = ui.FILL } else ui.box { w = ui.FILL, h = ui.FILL, gap = 12, across = ui.Center, along = ui.Center } {
        ui.title (if busy then "Opening…" else "Sketch") look.BLACK
        if !busy then {
          if ap.equal source (arr 32 byte) then {
            ui.text "Import the matching Sketch source into main to start drawing." look.DARKGREY
            if button 7 "Check Source" icons.Reload false then prepare ()
          } else ui.text (if rows.len == 0 then "Choose New Drawing to begin." else "Choose a drawing or start a new one.") look.DARKGREY
        }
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
  ui.box { row = true, w = ui.FILL, h = 50, padx = 12, gap = 10, across = ui.Center, color = look.WHITE } {
    ui.title prompt look.BLACK
    if focus then {
      ui.grab ()
      focus = false
    }
    var cancel = false
    for i in 0..ui.keyn { if ui.keyevents[i].logical == ui.KEY_ESC then cancel = true }
    let submit = ui.hinted 8 (ref field) input { w = look.min 350 (ui.winw / 3), pad = 7, color = look.WHITE, border = 1, bordercolor = BLUE } look.BLACK "Name" look.GREY
    if button 9 "Cancel" ui.icons.Cross false || cancel then {
      editing = Browse
      status = std.fs.Ok
      ui.letgo ()
      ui.again ()
    } else if button 10 (if editing == Create then "Create" else if editing == Duplicate then "Duplicate" else if editing == Alias then "Make Alias" else "Rename") ui.icons.Checkmark true || submit then ask editing
  }
}

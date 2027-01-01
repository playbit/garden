-- The document keeps each window in its rail slot, including fullscreen clients.
-- A normal client is identified by its slot and incarnation. Negative
-- numbers are Home's own views, never sent as cell identifiers.
const HOME int = -1

const FILES int = -2
const CODE int = FILES - files.BROWSERS
const APP int = CODE - revision.WINDOWS
const NONE int = APP - files.VIEWS

fn iscode id int -> bool = id <= CODE && id > APP
fn isapp id int -> bool = id <= APP && id > NONE
fn isbrowser id int -> bool = id <= FILES && id > CODE

-- Each drawing keeps its own key across changes to the rail order.
const SHEET int = NONE - 1

const BAR int = 24

-- Run the draft window manager as an ordinary scene client. Without
-- a gateway it uses Home's sample data and controls only its own windows.
fn main startup std.start.Grants = {
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  client { out = try out, inbox = try inbox }
}

type Window = rec
  id int,
  inc u64,
  width int,
  zoomed bool,
  rail int

const WINDOWS int = 65 + files.BROWSERS + 2 * files.VIEWS + revision.WINDOWS

global stack arr WINDOWS Window
global count int
global started bool
global opening int = NONE
global openinginc u64
global closing int = NONE

-- Activation never reorders the rail.
fn front -> int = rail.active

fn index id int -> int = {
  for i in 0..count { if stack[i].id == id then return i }
  -1
}

fn remove i int = {
  if i < 0 then return
  let id = stack[i].id
  let r = stack[i].rail
  count = count - 1
  for j in i..count { stack[j] = stack[j + 1] }
  rail.removed id i r
}

-- Show Window is applied on the next frame, possibly after a new
-- cell snapshot. Only reveal the client whose row was pressed.
fn open id int = {
  if id >= 0 then {
    let c = data.cellindex id
    if c < 0 then return
    openinginc = data.cells[c].incarnation
  }
  rail.after = rail.origin
  opening = id
  std.ui.again ()
}

fn close id int = {
  if isapp id then {
    launch.closing = APP - id
    std.ui.again ()
    return
  }
  if iscode id && !revision.canclose id then return
  if isbrowser id && !branch.leave (files.bywindow id) then return
  if id <= SHEET then {
    if trial.owns (SHEET - id) then return trial.discard ()
    if !files.busy then {
      files.working = SHEET - id
      files.ask (files.bywindow FILES) files.Close
    }
  } else {
    if isbrowser id && files.requester == id then {
      if files.busy then return
      files.offer = None
      files.status = std.fs.Ok
    }
    if isbrowser id then {
      finder.leave id
      updates.close (files.bywindow id)
    }
    closing = id
    std.ui.again ()
  }
}

-- Count by slot so switching focus never renumbers like titles.
fn label id int -> buffer 64 byte = {
  if isapp id then return launch.windows[APP - id].title
  if iscode id then return revision.title id
  if isbrowser id then {
    let root = (files.bywindow id).place.root
    var name = look.words (files.title root)
    var number = 1
    for i in 0..FILES - id {
      let other = FILES - i
      if (i == 0 || index other >= 0) && (files.bywindow other).place.root == root then number = number + 1
    }
    if number > 1 then {
      data.add (ref name) (look.num " (" number)
      data.add (ref name) ")"
    }
    return name
  }
  if id >= 0 then {
    let c = data.cellindex id
    if c >= 0 then return data.cells[c].label
  }
  look.words (if id == HOME && files.available () then "Project Tools" else "Home")
}

fn bring id int = {
  if isapp id && launch.windows[APP - id].scene == 0 then return
  if id <= SHEET && files.sheets[SHEET - id].scene == 0 then return
  var next = Window { id = id }
  let i = index id
  if i >= 0 then return rail.choose id
  if id >= 0 then {
    let c = data.cellindex id
    if c < 0 || !data.cells[c].client || data.cells[c].home then return
    next.inc = data.cells[c].incarnation
  }
  if count == stack.len then return
  rail.insert next
}

-- The display owner already focused the exact node under the pointer.
-- Several presses can arrive while the last frame is in flight.
fn activate event sys.desktop.Pick = {
  use sys.desktop
  if event.kind == desktop.SkyOpen then {
    if !rail.overview () then rail.climb ()
    return
  }
  if event.kind == desktop.SkyDismiss then return rail.dive rail.active false
  if event.kind == desktop.SkyMenu || event.kind == desktop.SkyVertical || event.kind == desktop.SkyHorizontal then return rail.mapinput event
  if event.kind == desktop.Swipe || event.kind == desktop.Lift || event.kind == desktop.AbortSwipe then return rail.swipe event
  if event.kind == desktop.PreviousSpace then return rail.switchspace (-1)
  if event.kind == desktop.NextSpace then return rail.switchspace 1
  if event.kind == desktop.RestoreActive then {
    if rail.fullscreen then rail.leave ()
    return
  }
  let scene = event.scene
  var id = int scene
  if scene != 0 then for i in 0..files.VIEWS {
    if files.sheets[i].scene == scene then id = SHEET - i
    if launch.windows[i].scene == scene then id = APP - i
  }
  if index id < 0 then return
  if event.kind == desktop.Restore then {
    rail.restore id
  } else if event.kind == desktop.Typing then {
    rail.reveal = id
    std.ui.again ()
  } else rail.activate id
}

-- Change the window list between descriptions. Never reorder or
-- insert clients while walking the scene. Forget a recycled slot.
fn sync = {
  if !started then {
    started = true
    bring (if files.available () then FILES else HOME)
  }
  var i = count
  while i > 0 {
    i = i - 1
    let w = stack[i]
    if w.id >= 0 then {
      let c = data.cellindex w.id
      if c < 0 || data.cells[c].incarnation != w.inc || !data.cells[c].client then remove i
    }
    if isapp w.id && launch.windows[APP - w.id].scene == 0 then remove i
    if w.id <= SHEET && files.sheets[SHEET - w.id].scene == 0 then remove i
  }
  if data.live then for c in 0..data.ncells {
    let cell = data.cells[c]
    if cell.client && !cell.home && !cell.presented then {
      bring cell.id
      data.cells[c].presented = true
    }
  }
  if closing != NONE then remove (index closing)
  if opening >= 0 then {
    let c = data.cellindex opening
    if c >= 0 && data.cells[c].incarnation == openinginc then bring opening
  } else if opening != NONE then bring opening
  rail.sync ()
  closing = NONE
  opening = NONE
}

fn focus id int = {
  keywish = HOMEKEYS
  if id >= 0 then {
    let c = data.cellindex id
    if c >= 0 && data.cells[c].state != data.Paused then keywish = id
  }
  if isapp id then keywish = int launch.windows[APP - id].scene
  if id <= SHEET then keywish = int files.sheets[SHEET - id].scene
}

-- The conversation budgets the remaining description before the
-- foreground scenes are visited. Include the bar and a possible menu,
-- each later frame and its picture, and the file list if it comes later.
fn remaining -> int = {
  let here = index HOME
  if here < 0 then return 0
  var room = 32 + (count - here - 1) * 28
  for i in 0..files.BROWSERS {
    let id = FILES - i
    let j = index id
    if j > here || j >= 0 && id == rail.active then room = room + 64 + files.listcost (files.bywindow id)
  }
  if rail.showmenu then room = room + 12 + 3 * data.ncells
  room
}

fn contents id int, w int, h int = {
  if id == HOME then browser w else if iscode id then revision.view (revision.page id) w h else if isbrowser id then files.browser (files.bywindow id) w h else if id <= SHEET || isapp id then {
    let scene = if isapp id then launch.windows[APP - id].scene else files.sheets[SHEET - id].scene
    if scene != 0 then std.ui.show scene false { w = std.ui.FILL, h = std.ui.FILL }
  } else {
    let c = data.cellindex id
    if c >= 0 then cell.picture c
  }
}

fn command k int, name str -> bool = {
  use std.ui
  let p = ui.press k { w = ui.FILL, h = BAR, padx = 10, along = ui.Center, hover = look.colors.button, radius = 4 } {
    ui.cut name look.colors.text ui.Start
  }
  if p.clicked then {
    rail.showmenu = false
    ui.again ()
  }
  p.clicked
}

fn commands which int, id int = {
  let pane = files.bywindow (if isbrowser id then id else FILES)
  if which == 0 then {
    if command 1 "Show Home" then open (if files.available () then FILES else HOME)
    if files.available () then if command 2 "Drawings" then files.home files.DRAWINGS
    if isapp id then {
      let app = ref launch.windows[APP - id]
      if command 5 "Show Source" then revision.inspect app.hash 0 app.space
      if app.space != 0 && command 6 "Show Branch" then sources.returnto app.space
      if app.branch.len > 0 && command 6 "Show Branch" then revision.reopen app.branch
      programs.load ()
      if !programs.requested && !finder.kept app.hash && sharing.phase == sharing.Closed && command 7 "Keep Offline" then sharing.pin app.hash false
    }
    if id >= 0 && command 3 "Inspect Cell" then { running.inspect id }
    if id != NONE && command 4 "Close Window" then close id
  } else if which == 3 && id <= SHEET then {
    if files.ready () && pane.editing == files.Browse then {
      if command 1 "New Drawing..." then files.edit pane files.Create ""
      if files.sheets[SHEET - id].sketch && command 7 "Programs and Defaults..." then files.home files.SKETCH
      if trial.owns (SHEET - id) then {
        if trial.branch.len > 0 && command 2 "Show Branch" then revision.reopen trial.branch
        if command 5 "Keep as Copy..." then trial.keep ()
        if trial.canupdate () && command 6 (trial.updatecommand true) then trial.review ()
      } else if command 2 "Inspect" then {
        files.reveal pane (files.rowof (SHEET - id))
        open FILES
      }
    }
    if command 4 "Show Source" then revision.show files.sheets[SHEET - id].entry (if files.sheets[SHEET - id].view == views.PERSONAL then files.sheets[SHEET - id].original else 0)
    if command 3 "Close View" then close id
  } else if which == 3 then {
    if files.ready () && pane.editing == files.Browse && command 1 "New Drawing..." then files.edit pane files.Create ""
    if (files.ready () || sources.here pane.place.id) && pane.editing == files.Browse then {
      if (files.folder pane.place.id || running.item pane.place.id || sources.dynamic pane.place.id || pane.place.id > 0) && command 2 "Open" then files.activate pane
      if command 7 "Open in New Window" then files.separate pane
      if id != FILES && command 8 (files.homecommand ()) then files.home pane.place.id
    }
    if files.ready () && pane.editing == files.Browse && pane.place.id > 0 then {
      if files.duplicable (files.original pane.place.id) && command 5 "Duplicate..." then files.edit pane files.Duplicate (files.copyname pane)
      if files.current pane >= 0 then {
        let row = files.rows[files.findfile pane.place.id]
        if command 4 "Rename..." then files.edit pane files.Rename row.name
        if !row.desktop && command 6 "Make Alias..." then files.edit pane files.Alias row.name
      }
    }
    if command 3 "Close Window" then close id
  } else if which == 4 then {
    if pane.cursor > 0 && command 1 "Back" then files.travel pane (-1)
    if pane.cursor < pane.last && command 2 "Forward" then files.travel pane 1
    if pane.place.root != files.GARDEN && command 3 "Up" then files.up pane
    if command 4 "My Garden" then files.reveal pane files.GARDEN
    if command 5 "Drawings" then files.reveal pane files.DRAWINGS
    if command 6 "Desktop" then files.reveal pane files.DESKTOP
    if command 7 "Devices" then files.reveal pane files.DEVICES
    if command 8 "Programs" then files.reveal pane files.PROGRAMS
    if command 9 "Find a Program..." then files.reveal pane files.FIND
    if command 10 "Sources" then files.reveal pane files.SOURCES
  } else if which == 1 then {
    if isbrowser id then {
      if command 1 (if pane.hidden then "Show Sidebar" else "Hide Sidebar") then pane.hidden = !pane.hidden
      if pane.editing == files.Browse && command 2 "Refresh" then {
        if sources.here pane.place.id then sources.refresh pane else if files.depth pane.place.id files.INSTANCES >= 0 then running.refresh pane else files.ask pane files.Browse
      }
    }
    if id == HOME then {
      if sidefits && command 1 (if sideopen then "Hide Sidebar" else "Show Sidebar") then flipside ()
      if panelfits && command 2 (if panelopen then "Hide Conversation" else "Show Conversation") then panelopen = !panelopen
    }
  } else {
    if files.available () then for i in 0..files.BROWSERS {
      let target = FILES - i
      if (i == 0 || index target >= 0) && command (20 + i) (label target) then open target
    }
    if command 1 (label HOME) then open HOME
    for i in 0..revision.WINDOWS {
      let target = CODE - i
      if index target >= 0 && command (30 + i) (label target) then open target
    }
    for i in 0..files.VIEWS {
      if launch.windows[i].scene != 0 && command (40 + i) launch.windows[i].title then open (APP - i)
      if files.sheets[i].scene != 0 && command (3 + i) (files.sheetname i) then open (SHEET - i)
    }
    for i in 0..data.ncells {
      let c = data.cells[i]
      if c.client && !c.home && command (100 + i) c.label then open c.id
    }
  }
}

fn desktop = {
  sync ()
  rail.desktop ()
}

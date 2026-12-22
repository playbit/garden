-- Garden Home v2. The order here is also the order of the scene.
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

-- Each drawing keeps its own key across changes to the stacking order.
const SHEET int = NONE - 1

const BAR int = 24
const MIN_TITLE_VISIBLE f32 = 40

-- Run the draft window manager as an ordinary scene client. Without
-- a gateway it uses Home's sample data and controls only its own windows.
fn main startup std.start.Grants = {
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  client { out = try out, inbox = try inbox }
}

type Rect = rec
  x f32,
  y f32,
  w f32,
  h f32

type Window = rec
  id int,
  inc u64,
  area Rect,
  zoom bool,
  collapsed bool

const WINDOWS int = 65 + files.BROWSERS + 2 * files.VIEWS + revision.WINDOWS

global stack arr WINDOWS Window
global count int
global started bool
global opening int = NONE
global raising bool
global clickedfield u64
global clientpress bool
global closing int = NONE
global zooming int = NONE
global anchorx f32
global anchory f32
global dragstart Rect

-- Activation never reorders the rail.
fn front -> int = if rail.enabled then rail.active else if count == 0 then NONE else stack[count - 1].id

fn index id int -> int = {
  for i in 0..count { if stack[i].id == id then return i }
  -1
}

fn remove i int = {
  if i < 0 then return
  let id = stack[i].id
  count = count - 1
  for j in i..count { stack[j] = stack[j + 1] }
  if rail.enabled then rail.removed id i
}

fn open id int = {
  if rail.enabled then rail.after = rail.origin
  opening = id
  raising = false
  clientpress = false
  clickedfield = 0
  std.ui.again ()
}

-- A title press raises a collapsed window as it is. An explicit Open
-- (including the Window menu) also reveals its contents.
fn raise id int = {
  open id
  raising = true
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

fn zoom id int = {
  zooming = id
  open id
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
  look.words "Home"
}

fn area x int, y int, w int, h int -> Rect = Rect { f32 x, f32 y, f32 w, f32 h }

fn bounds id int -> Rect = {
  use std.ui
  let width = ui.winw
  let height = ui.max 1 (ui.winh - BAR)
  let gap = if width < 760 || height < 500 then 0 else 20
  let available = ui.max 1 (height - 2 * gap)
  if id == HOME then {
    let w = ui.min 1192 (width - gap * 2)
    let h = ui.min 796 available
    return area ((width - w) / 2) (BAR + (height - h) / 2) w h
  }
  if isapp id then {
    let w = ui.min 444 (width - gap * 2)
    let h = ui.min 359 available
    let step = (APP - id) * 22
    return area ((width - w) / 2 + step) (BAR + (height - h) / 3 + step) w h
  }
  let h = ui.min 750 available
  if iscode id then {
    let offset = (CODE - id) * 33
    let beside = width - (31 + offset) - 16 - 444 - 24
    let w = ui.min 852 (if revision.standalone (revision.page id) && beside >= 620 && ui.winh >= 680 then beside else width - gap * 2)
    return area (ui.min (width - w) (31 + offset)) (BAR + gap + offset) w (ui.min 934 (available - offset))
  }
  if id == FILES then {
    let inset = if width >= 900 then 31 else gap
    return area inset (BAR + gap) (ui.min 763 (width - inset * 2)) (ui.min 934 available)
  }
  if isbrowser id then {
    let w = ui.min 655 (width - 2 * gap)
    let step = (FILES - id - 1) * 32
    return area (width - w - 56 - step) (BAR + gap + step) w (ui.min 405 available)
  }
  if id <= SHEET then {
    let slot = SHEET - id
    let w = ui.min (width - 2 * gap) (ui.min 610 (ui.max 544 ((width - 192) / 2)))
    let high = ui.min available (w + 64)
    let margin = ui.max gap ((width - 2 * w - 76) / 2)
    let step = slot / 2 * 24
    let left = if slot % 2 == 0 then margin + step else width - margin - w - step
    let top = BAR + ui.min 98 (ui.max gap ((height - high - 48) / 2))
    return area left (top + slot % 2 * 48 + step) w high
  }
  let w = ui.min 760 (width - gap * 2)
  let step = count % 5 * 18
  area (width - w - gap - step) (BAR + gap + ui.min step (available - h)) w h
}

-- Open fully on the desktop. After that, keep enough of the title bar
-- reachable to drag the window back from either edge.
fn fit a Rect, initial bool -> Rect = {
  use std.ui
  let w = ui.clampf a.w 1 (f32 ui.winw)
  let h = ui.clampf a.h 1 (f32 (ui.winh - BAR))
  let visiblew = if initial then w else MIN_TITLE_VISIBLE
  let visibleh = if initial then h else f32 BAR
  Rect { ui.clampf a.x (visiblew - w) (f32 ui.winw - visiblew), ui.clampf a.y (f32 BAR) (f32 ui.winh - visibleh), w, h }
}

fn bring id int = {
  if isapp id && launch.windows[APP - id].scene == 0 then return
  if id <= SHEET && files.sheets[SHEET - id].scene == 0 then return
  var next = Window { id = id }
  let i = index id
  if rail.enabled && i >= 0 then return rail.choose id
  if i >= 0 then {
    next = stack[i]
    remove i
  } else if !rail.enabled then next.area = fit (bounds id) true
  if id >= 0 then {
    let c = data.cellindex id
    if c < 0 || !data.cells[c].client || data.cells[c].home then return
    next.inc = data.cells[c].incarnation
  }
  if count == stack.len then return
  if rail.enabled then return rail.insert next
  if !raising || id != opening then next.collapsed = false
  if zooming == id then next.zoom = !next.zoom
  stack[count] = next
  count = count + 1
}

-- The display owner already focused the exact node under the pointer.
-- Several presses can arrive while the last frame is in flight.
fn activate event sys.desktop.Pick = {
  use sys.desktop
  if event.kind == desktop.Swipe || event.kind == desktop.Lift || event.kind == desktop.AbortSwipe then return rail.swipe event
  if event.kind == desktop.PreviousSpace then return rail.switchspace (-1)
  if event.kind == desktop.NextSpace then return rail.switchspace 1
  if event.kind == desktop.Restore && event.scene == 0 then {
    if rail.fullscreen then rail.leave ()
    return
  }
  let scene = event.scene
  var id = int scene
  if scene != 0 then for i in 0..files.VIEWS {
    if files.sheets[i].scene == scene then id = SHEET - i
    if launch.windows[i].scene == scene then id = APP - i
  }
  if rail.enabled then {
    if index id >= 0 then {
      if event.kind == desktop.Restore then {
        rail.restore id
      } else if event.kind == desktop.Typing then {
        rail.reveal = id
        std.ui.again ()
      } else rail.activate id
    }
    return
  }
  if index id >= 0 && (front () != id || opening != NONE) then {
    raise id
    clientpress = true
  }
}

-- Change the stacking order between descriptions. Never reorder or
-- insert clients while walking the scene. Forget a recycled slot.
fn sync = {
  if !started then {
    started = true
    bring (if files.available () then FILES else HOME)
    if rail.enabled && files.available () then {
      bring HOME
      rail.choose FILES
    }
  }
  let before = front ()
  let previous = if count > 0 then stack[count - 1].inc else 0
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
  if opening != NONE then bring opening
  if rail.enabled then {
    launch.arrange = 0
    rail.sync ()
    closing = NONE
    opening = NONE
    return
  }
  if launch.arrange != 0 then launch.compare ()
  if trial.arrange then trial.compare ()
  if trial.placing then trial.place ()
  let id = front ()
  let changed = id != before || count > 0 && stack[count - 1].inc != previous
  if changed || opening != NONE then {
    if !clientpress then focus id
    if id != HOME then menu = false
    if changed && !dialog () then {
      std.ui.letgo ()
      std.ui.focus = clickedfield
    }
  }
  opening = NONE
  raising = false
  clickedfield = 0
  clientpress = false
  closing = NONE
  zooming = NONE
}

fn focus id int = {
  keywish = HOMEKEYS
  if count > 0 && stack[count - 1].collapsed then return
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
    if j > here && !stack[j].collapsed then room = room + 64 + files.listcost (files.bywindow id)
  }
  if menuopen () then room = room + 12 + 3 * data.ncells
  room
}

fn collapse i int = {
  stack[i].collapsed = !stack[i].collapsed
  focus (front ())
  std.ui.again ()
}

-- The compositor reports points relative to the captured control.
-- Subtracting the original grab point gives the remaining motion,
-- even after the title bar itself has moved.
-- The handle follows the pointer. A second grab at the same
-- local point after a drag must start a new click sequence.
fn handle i int, resize bool, b std.ui.Box, body (fn) = {
  use std.ui
  let _ = ui.pressed (if resize then 842 else 841) b
  if ui.sunk == 0 then {
    ui.els[ui.current].drags = true
    let key = ui.els[ui.current].key
    if ui.pressin.owner == key then {
      anchorx = ui.pressin.x
      anchory = ui.pressin.y
      dragstart = stack[i].area
      if i != count - 1 then raise stack[i].id
      if !resize && ui.pressin.clicks % 2 == 0 then collapse i
    }
    if ui.dragin.owner == key && !stack[i].zoom then {
      let dx = ui.dragin.x - anchorx
      let dy = ui.dragin.y - anchory
      var a = stack[i].area
      if resize then {
        let minimum = if isbrowser stack[i].id || iscode stack[i].id then 500 else if stack[i].id == HOME then 300 else if stack[i].id <= SHEET then 200 else 96
        a.w = ui.clampf (a.w + dx) (f32 minimum) (f32 ui.winw - a.x)
        let minheight = if isbrowser stack[i].id || iscode stack[i].id then 400 else if stack[i].id < 0 then 224 else 80
        a.h = ui.clampf (a.h + dy) (f32 minheight) (f32 ui.winh - a.y)
      } else {
        a.x = a.x + dx
        a.y = a.y + dy
        let x = a.x - dragstart.x
        let y = a.y - dragstart.y
        let near = std.scene.CLICKNEAR
        if ui.lastdown == key && (x < -near || x > near || y < -near || y > near) then ui.lastdown = 0
      }
      stack[i].area = a
      ui.dragin.owner = 0
      ui.again ()
    }
  }
  body ()
  ui.leave ()
}

-- A background window folds and unfolds without coming forward.
fn sizebutton i int, active bool = {
  use std.ui
  let collapsed = stack[i].collapsed
  ui.press 3 { w = BAR, h = BAR, watch = true, hover = 0x2C80000000000000, pressed = look.PRESS } { p =>
    let mods = if p.held || p.clicked then ui.pressmods else ui.modifiers
    let compact = !collapsed && mods & std.scene.MOD_ALT != 0
    art.sizebutton active compact (p.hovered || p.held)
    if collapsed || compact then {
      if ui.sunk == 0 && ui.pressin.owner == ui.els[ui.current].key then raise (front ())
      if p.clicked then collapse i
    } else if p.clicked then zoom stack[i].id
  }
}

-- Shift only the fill down one device pixel, exposing the highlight
-- along the rounded top edge. The controls keep their full hit area.
-- Keep the location menu out of the draggable strip beside each button.
fn titlebar i int, title str, active bool, dw f32 = {
  use std.ui
  let id = stack[i].id
  ui.box { row = true, w = ui.FILL, h = BAR, trimw = dw, radius = 4, square = ui.BOTTOM, shadowpixels = true, shadowy = 1, shadowcolor = (if active then look.TITLE else 0) } {
    let p = ui.press 1 { w = BAR, h = BAR, hover = look.HOVER, pressed = look.PRESS } {
      art.closebutton active
    }
    if p.clicked then close id
    let location = isbrowser id && active
    let inset = if location then int MIN_TITLE_VISIBLE - BAR else 4
    handle i false { w = ui.FILL, h = BAR, padx = inset, along = ui.Center } {
      if location then roottitle (files.bywindow id) title else ui.cutspaced title (if active then look.BLACK else look.MUTED) ui.Center (ui.latin.medium ()) (13 * 64) 20
    }
    sizebutton i active
  }
}

-- Only the name itself opens the location menu. The rest of the
-- title bar still drags or, on a double click, folds or unfolds the window.
fn roottitle pane ref files.Browser, title str = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = BAR, along = ui.Center, across = ui.Center, clip = true } {
    ui.press 85 { row = true, h = BAR, gap = 2, padx = 6, across = ui.Center, hover = look.HOVER, radius = 4 } { p =>
      ui.label title look.BLACK 13 false
      ui.icon ui.icons.DropDown false
      if p.clicked then {
        menus[5] = true
        ui.again ()
      }
      ui.menu 1 (ref menus[5]) { w = 182, pad = 4, color = look.PAPER, radius = 4, shadow = 10, shadowy = 5, shadowcolor = look.PRESS } {
        var root = pane.place.root
        while root != 0 {
          if command (-root) (files.title root) then files.visit pane root pane.place.id
          root = files.parent root
        }
        if pane.place.root == files.GARDEN then {
          ui.rect { h = 1, w = ui.FILL, color = look.MENURULE }
          if command 21 "Drawings" then files.visit pane files.DRAWINGS files.DRAWINGS
          if command 22 "Desktop" then files.visit pane files.DESKTOP files.DESKTOP
        }
      }
    }
  }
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

-- A title or resize handle is Home input, even when the window
-- belongs to a client. Return the keys to that client as well.
-- Only the front window participates in key handling and Tab order.
-- A click on a background field can still focus it as we raise it.
-- Only the blur scales. Figma's 2× hard shadow uses Linear Burn
-- (PlusDarker), spread 2 px, one pixel right and two down. The
-- outside outline covers one pixel on every side.
-- Lay out the client to cover the last pixel, then clip it to the
-- exact frame. Keep the resize grip anchored to the same outer edge.
-- Use the same Gaussian fit as the expanded shadows (54 to 22, 21 to
-- 8.5) for the active collapsed shadow (33 to 13.5, spread 3).
fn window i int = {
  use std.ui
  let id = stack[i].id
  let active = i == count - 1
  let collapsed = stack[i].collapsed
  var a = if stack[i].zoom then area 0 BAR ui.winw (ui.winh - BAR) else stack[i].area
  if collapsed then a.h = f32 BAR
  a = fit a false
  if a.h < f32 BAR || a.w < f32 (BAR * 2) then return
  if !stack[i].zoom then {
    stack[i].area = Rect { a.x, a.y, a.w, (if collapsed then stack[i].area.h else a.h) }
  }
  let first = ui.count
  let press = ui.pressin.owner
  let keys = ui.keyn
  let grab = ui.grabbing
  let field = ui.focus
  let previous = ui.fieldbefore
  if !active then {
    ui.keyn = 0
    ui.grabbing = false
    ui.focus = 0
    ui.fieldbefore = 0
  }
  let w = -std.text.floorunit (-a.w)
  let full = -std.text.floorunit (-a.h)
  let panel = if id <= SHEET then trial.panel (SHEET - id) w full else 0
  let h = full - panel
  let dw = f32 w - a.w
  let dh = f32 full - a.h
  let blur = if !active then 8.5 else if collapsed then 13.5 else 22.0
  let offset = if !active then 7.0 else if collapsed then 13.0 else 18.0
  let opacity = if !active then 0.20 else if collapsed then 0.23 else 0.30
  ui.key (3000 + id)
  ui.box { overlay = true, w = w, h = h, gap = -h, offsetx = a.x, offsety = a.y } {
    ui.rect { w = w, h = h, trimw = dw, trimh = dh, radius = 4, shadow = f32 blur, shadowy = f32 offset, spread = (if active && collapsed then 3.0 else 0.0), shadowcolor = ui.half (f32 opacity) << 48 }
    ui.rect { w = w, h = h, trimw = dw, trimh = dh, radius = 4, shadowpixels = true, spread = 2, shadowx = 1, shadowy = 2, blend = std.scene.PlusDarker, shadowcolor = ui.half (if active then 0.08 else 0.05) << 48 }
    ui.rect { w = w, h = h, trimw = dw, trimh = dh, radius = 4, shadowpixels = true, spread = 1, shadowcolor = ui.half (if active then 0.50 else 0.40) << 48 }
    ui.press 2 { w = w, h = h, trimw = dw, trimh = dh, clip = true, color = look.PAPER, radius = 4 } {
      ui.box { w = w, h = BAR, trimw = dw, clip = true, radius = 4, square = ui.BOTTOM, color = (if active then look.TITLEHIGHLIGHT else look.PAPER) } {
        if id <= SHEET then titlebar i (files.sheetname (SHEET - id)) active dw else titlebar i (label id) active dw
      }
      if !collapsed then ui.box { w = ui.FILL, h = ui.FILL, clip = true } { contents id w h }
    }
    if !collapsed && !stack[i].zoom then ui.box { w = w, h = h, along = ui.End, across = ui.End } {
      handle i true { w = 12, h = 12, offsetx = -dw, offsety = -dh } { }
    }
    if !collapsed && h > BAR then ui.rect { w = w, trimw = dw, h = 1, offsety = f32 BAR, color = (if active then look.PRESS else look.HOVER) }
  }
  if panel > 0 then trial.controls (SHEET - id) w panel a.x (a.y + f32 h - dh)
  let clicked = ui.focus
  if !active then {
    ui.keyn = keys
    ui.grabbing = grab
    ui.focus = field
    ui.fieldbefore = previous
    if opening == id then clickedfield = clicked
  }
  if (!active || id >= 0 || id <= SHEET || isapp id) && press != 0 && opening == NONE && closing == NONE then {
    for j in first..ui.count {
      if ui.els[j].key == press then {
        raise id
        clickedfield = clicked
        break
      }
    }
  }
}

global menus arr 6 bool

fn menuopen -> bool = menus[0] || menus[1] || menus[2] || menus[3] || menus[4] || menus[5]

fn command k int, name str -> bool = {
  use std.ui
  let p = ui.press k { w = ui.FILL, h = BAR, padx = 10, along = ui.Center, hover = look.BUTTON, radius = 4 } {
    ui.cut name look.BLACK ui.Start
  }
  if p.clicked then {
    menus = arr 6 bool
    ui.again ()
  }
  p.clicked
}

fn commands which int, id int = {
  let pane = files.bywindow (if isbrowser id then id else FILES)
  if which == 0 then {
    if command 1 "Show Home" then open HOME
    if files.available () then if command 2 "Drawings" then open FILES
    if isapp id then {
      let app = ref launch.windows[APP - id]
      if command 5 "Show Source" then revision.inspect app.hash 0 app.space
      if app.space != 0 && command 6 "Show Branch" then sources.returnto app.space
      if app.branch.len > 0 && command 6 "Show Branch" then revision.reopen app.branch
      programs.load ()
      if !programs.requested && !finder.kept app.hash && sharing.phase == sharing.Closed && command 7 "Keep Offline" then sharing.pin app.hash
    }
    if id >= 0 && command 3 "Inspect Cell" then {
      selectcell id
      open HOME
    }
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
        files.reveal pane files.sheets[SHEET - id].original
        open FILES
      }
    }
    if command 4 "Show Source" then revision.show files.sheets[SHEET - id].entry files.sheets[SHEET - id].original
    if command 3 "Close View" then close id
  } else if which == 3 then {
    if files.ready () && pane.editing == files.Browse && command 1 "New Drawing..." then files.edit pane files.Create ""
    if (files.ready () || sources.here pane.place.id) && pane.editing == files.Browse then {
      if (files.folder pane.place.id || sources.dynamic pane.place.id || pane.place.id > 0) && command 2 "Open" then files.activate pane
      if command 7 "Open in New Window" then files.separate pane
      if id != FILES && command 8 (files.homecommand ()) then files.home pane.place.id
    }
    if files.ready () && pane.editing == files.Browse && pane.place.id > 0 then {
      if files.current pane >= 0 then {
        let row = files.rows[files.findfile pane.place.id]
        if command 4 "Rename..." then files.edit pane files.Rename row.name
        if command 5 "Duplicate..." then files.edit pane files.Duplicate (files.copyname pane)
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
        if sources.here pane.place.id then sources.refresh pane else files.ask pane files.Browse
      }
    }
    if id == HOME then {
      if sidefits && command 1 (if sideopen then "Hide Sidebar" else "Show Sidebar") then flipside ()
      if panelfits && command 2 (if panelopen then "Hide Conversation" else "Show Conversation") then panelopen = !panelopen
    }
    if !rail.enabled && id != NONE && command 3 (if stack[count - 1].zoom then "Restore Size" else "Zoom") then zoom id
  } else {
    if command 1 "Home" then open HOME
    if files.available () then for i in 0..files.BROWSERS {
      let target = FILES - i
      if (i == 0 || index target >= 0) && command (20 + i) (label target) then open target
    }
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

fn heading which int, name str, id int = {
  use std.ui
  ui.press (80 + which) { h = BAR, padx = 8, along = ui.Center, hover = look.DARKGREY, color = (if menus[which] then look.DARKGREY else look.BLACK) } { p =>
    if p.clicked then {
      menus[which] = true
      ui.again ()
    }
    if which == 0 then ui.box { maxw = ui.min 240 (ui.winw / 3) } {
      ui.cutat name look.WHITE ui.Start (ui.latin.semibold ()) (12 * 64)
    } else ui.label name look.WHITE 12 false
    ui.menu 1 (ref menus[which]) { w = 222, pad = 4, maxh = ui.winh - BAR, scroll = true, color = look.PAPER, radius = 4, shadow = 10, shadowy = 5, shadowcolor = look.PRESS } {
      commands which id
    }
  }
}

fn desktop = {
  use std.ui
  sync ()
  if rail.enabled then return rail.desktop ()
  ui.box { w = ui.FILL, h = ui.FILL, color = look.BLACK } {
    ui.rect { h = BAR }
    ui.box { w = ui.FILL, h = ui.FILL, clip = true, radius = 6 } {
      art.wallpaper ui.winw (ui.winh - BAR)
    }
  }
  for i in 0..count { window i }
  let id = front ()
  let hadmenu = menuopen ()
  ui.key 2900
  ui.box { overlay = true, w = ui.FILL } {
    ui.box { row = true, w = ui.FILL, h = BAR, across = ui.Center, color = look.BLACK } {
      if id >= 0 || isapp id then heading 0 (label id) id else heading 0 (if id > SHEET then "Home" else if files.sheets[SHEET - id].sketch then "Sketch" else "Session") id
      if isbrowser id then heading 3 "File" id else if id <= SHEET then heading 3 "Drawing" id
      if id != NONE then heading 1 "View" id
      if isbrowser id then heading 4 "Go" id
      heading 2 "Window" id
      ui.rect { w = ui.FILL }
      if data.live then sign_in.control () else ui.box { padx = 8 } {
        ui.label "Anne's Garden" look.WHITE 12 true
      }
    }
  }
  if hadmenu && !menuopen () && opening == NONE && closing == NONE && (id >= 0 || id <= SHEET || isapp id) then focus id
}

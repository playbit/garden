-- Garden Home v2. The order here is also the order of the scene.
-- A normal client is identified by its slot and incarnation. Negative
-- numbers are Home's own views, never sent as cell identifiers.
const HOME int = -1

const FILES int = -2
const SHEET int = -3
const NONE int = -4
const BAR int = 24

-- Run the draft window manager as an ordinary scene client. Without
-- a gateway it uses Home's sample data and controls only its own windows.
fn main startup std.start.Grants = {
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  client { out = try out, inbox = try inbox }
}

type Rect = rec
  x int,
  y int,
  w int,
  h int

type Window = rec
  id int,
  inc u64,
  area Rect,
  zoom bool

global stack arr 67 Window
global count int
global started bool
global opening int = NONE
global clickedfield u64
global clientpress bool
global closing int = NONE
global zooming int = NONE
global anchorx int
global anchory int

fn front -> int = if count == 0 then NONE else stack[count - 1].id

fn index id int -> int = {
  for i in 0..count { if stack[i].id == id then return i }
  -1
}

fn remove i int = {
  if i < 0 then return
  count = count - 1
  for j in i..count { stack[j] = stack[j + 1] }
}

fn open id int = {
  opening = id
  clientpress = false
  clickedfield = 0
  std.ui.again ()
}

fn close id int = {
  if id == SHEET then {
    if !files.busy then files.ask files.Close
  } else {
    closing = id
    std.ui.again ()
  }
}

fn zoom id int = {
  zooming = id
  open id
}

fn label id int -> buffer 64 byte = {
  if id == FILES then return look.words "My Garden"
  if id >= 0 then {
    let c = data.cellindex id
    if c >= 0 then return data.cells[c].label
  }
  look.words "Home"
}

fn bounds id int -> Rect = {
  use std.ui
  let width = ui.winw
  let height = ui.max 1 (ui.winh - BAR)
  let gap = if width < 760 || height < 500 then 0 else 20
  let available = ui.max 1 (height - 2 * gap)
  if id == HOME then {
    let w = ui.min 1192 (width - gap * 2)
    let h = ui.min 796 available
    return Rect { (width - w) / 2, BAR + (height - h) / 2, w, h }
  }
  let h = ui.min 750 available
  if id == FILES then return Rect { gap, BAR + gap, ui.min 456 (width - gap * 2), h }
  let w = ui.min 760 (width - gap * 2)
  let step = if id == SHEET then 0 else count % 5 * 18
  Rect { width - w - gap - step, BAR + gap + ui.min step (available - h), w, h }
}

fn fit a Rect -> Rect = {
  use std.ui
  let w = ui.max 1 (ui.min a.w ui.winw)
  let h = ui.max 1 (ui.min a.h (ui.winh - BAR))
  Rect { ui.max 0 (ui.min a.x (ui.winw - w)), ui.max BAR (ui.min a.y (ui.winh - h)), w, h }
}

fn bring id int = {
  var next = Window { id = id, area = bounds id }
  let i = index id
  if i >= 0 then {
    next = stack[i]
    remove i
  }
  if id >= 0 then {
    let c = data.cellindex id
    if c < 0 || !data.cells[c].client || data.cells[c].home then return
    next.inc = data.cells[c].incarnation
  }
  if count == stack.len then return
  if zooming == id then next.zoom = !next.zoom
  stack[count] = next
  count = count + 1
}

-- The display owner already focused the exact node under the pointer.
-- Several presses can arrive while the last frame is in flight.
fn activate scene u32 = {
  let id = if scene == files.scene && scene != 0 then SHEET else int scene
  if index id >= 0 && (front () != id || opening != NONE) then {
    open id
    clientpress = true
  }
}

-- Change the stacking order between descriptions. Never reorder or
-- insert clients while walking the scene. Forget a recycled slot.
fn sync = {
  if !started then {
    started = true
    bring (if files.available () then FILES else HOME)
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
    if w.id == SHEET && files.scene == 0 then remove i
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
  clickedfield = 0
  clientpress = false
  closing = NONE
  zooming = NONE
}

fn focus id int = {
  keywish = HOMEKEYS
  if id >= 0 then {
    let c = data.cellindex id
    if c >= 0 && data.cells[c].state != data.Paused then keywish = id
  }
  if id == SHEET then keywish = int files.scene
}

-- The conversation budgets the remaining description before the
-- foreground scenes are visited. Include the bar and a possible menu,
-- each later frame and its picture, and the file list if it comes later.
fn remaining -> int = {
  let here = index HOME
  if here < 0 then return 0
  var room = 32 + (count - here - 1) * 28
  if index FILES > here then room = room + 64 + files.listcost ()
  if menus[0] || menus[1] || menus[2] then room = room + 12 + 3 * data.ncells
  room
}

-- The compositor reports points relative to the captured control.
-- Subtracting the original grab point gives the remaining motion,
-- even after the title bar itself has moved.
fn handle i int, resize bool, b std.ui.Box, body (fn) = {
  use std.ui
  let _ = ui.pressed (if resize then 842 else 841) b
  if ui.sunk == 0 then {
    ui.els[ui.current].drags = true
    let key = ui.els[ui.current].key
    if ui.pressin.owner == key then {
      anchorx = int ui.pressin.x
      anchory = int ui.pressin.y
      if !resize && ui.pressin.clicks == 2 then zoom stack[i].id
    }
    if ui.dragin.owner == key && !stack[i].zoom then {
      let dx = int ui.dragin.x - anchorx
      let dy = int ui.dragin.y - anchory
      var a = stack[i].area
      if resize then {
        let minimum = if stack[i].id == FILES then 330 else if stack[i].id == HOME then 300 else 96
        a.w = ui.min (ui.winw - a.x) (ui.max minimum (a.w + dx))
        a.h = ui.min (ui.winh - a.y) (ui.max (if stack[i].id < 0 && stack[i].id != SHEET then 224 else 80) (a.h + dy))
      } else {
        a.x = a.x + dx
        a.y = a.y + dy
      }
      stack[i].area = fit a
      ui.dragin.owner = 0
      ui.again ()
    }
  }
  body ()
  ui.leave ()
}

fn control right bool, active bool -> bool = {
  let p = std.ui.press (if right then 3 else 1) { w = BAR, h = BAR, hover = look.HOVER, pressed = look.PRESS } {
    art.button right active
  }
  p.clicked
}

fn titlebar i int, title str, active bool = {
  use std.ui
  let id = stack[i].id
  ui.box { row = true, w = ui.FILL, h = BAR, gap = 4, color = (if active then look.TITLE else look.PAPER), radius = 4, square = ui.BOTTOM } {
    if control false active then close id
    handle i false { w = ui.FILL, h = BAR, along = ui.Center } {
      ui.cutspaced title (if active then look.BLACK else look.MUTED) ui.Center (ui.latin.medium ()) (13 * 64) 20
    }
    if control true active then zoom id
  }
  ui.rect { w = ui.FILL, h = 1, color = (if active then 0x3C00361A361A361A else 0x3C00392839283928) }
}

fn contents id int, w int = {
  if id == HOME then browser w else if id == FILES then files.browser w else if id == SHEET then {
    if files.scene != 0 then std.ui.show files.scene false { w = std.ui.FILL, h = std.ui.FILL }
  } else {
    let c = data.cellindex id
    if c >= 0 then cell.picture c
  }
}

-- A title or resize handle is Home input, even when the window
-- belongs to a client. Return the keys to that client as well.
-- Only the front window participates in key handling and Tab order.
-- A click on a background field can still focus it as we raise it.
-- Back to front: soft shadow, hard offset and outside outline.
-- At 2x the hard shadow peeks out one pixel to the right. Match the
-- light desktop's contrast in linear light. The soft edge is tuned
-- for partial coverage on the wallpaper, the two hard edges for full
-- coverage. These are Home colors, independent of the blur geometry.
fn window i int = {
  use std.ui
  let id = stack[i].id
  let active = i == count - 1
  let a = if stack[i].zoom then Rect { 0, BAR, ui.winw, ui.winh - BAR } else fit stack[i].area
  if a.h < BAR || a.w < BAR * 2 then return
  if !stack[i].zoom then stack[i].area = a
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
  ui.key (3000 + id)
  ui.box { overlay = true, w = ui.FILL } {
    ui.rect { h = a.y }
    ui.box { row = true, w = ui.FILL, h = a.h } {
      ui.rect { w = a.x }
      ui.box { w = a.w, h = a.h, gap = -a.h } {
        ui.rect { w = a.w, h = a.h, radius = 4, shadow = (if active then 27.0 else 10.5), shadowy = (if active then 18.0 else 7.0), shadowcolor = (if active then 0x38CD000000000000 else 0x368F000000000000) }
        ui.rect { w = a.w, h = a.h, radius = 4, spread = 1, shadowx = 0.5, shadowy = 1, shadowcolor = (if active then 0x3666000000000000 else 0x32B8000000000000) }
        ui.rect { w = a.w, h = a.h, radius = 4, spread = 1, shadowcolor = 0x3852000000000000 }
        ui.press 2 { w = a.w, h = a.h, clip = true, color = look.PAPER, radius = 4 } {
          if id == SHEET then titlebar i files.selected.name active else titlebar i (label id) active
          ui.box { w = ui.FILL, h = ui.FILL, clip = true } { contents id a.w }
        }
        if !stack[i].zoom then ui.box { w = a.w, h = a.h, along = ui.End, across = ui.End } {
          handle i true { w = 12, h = 12 } { }
        }
      }
    }
  }
  let clicked = ui.focus
  if !active then {
    ui.keyn = keys
    ui.grabbing = grab
    ui.focus = field
    ui.fieldbefore = previous
    if opening == id then clickedfield = clicked
  }
  if (!active || id >= 0 || id == SHEET) && press != 0 && opening == NONE && closing == NONE then {
    for j in first..ui.count {
      if ui.els[j].key == press then {
        open id
        clickedfield = clicked
        break
      }
    }
  }
}

global menus arr 3 bool

fn command k int, name str -> bool = {
  use std.ui
  let p = ui.press k { w = ui.FILL, h = BAR, padx = 10, along = ui.Center, hover = look.BUTTON, radius = 4 } {
    ui.cut name look.BLACK ui.Start
  }
  if p.clicked then {
    menus = arr 3 bool
    ui.again ()
  }
  p.clicked
}

fn commands which int, id int = {
  if which == 0 then {
    if command 1 "Show Home" then open HOME
    if files.available () then if command 2 "Drawings" then open FILES
    if id >= 0 && command 3 "Inspect Cell" then {
      selectcell id
      open HOME
    }
    if id != NONE && command 4 "Close Window" then close id
  } else if which == 1 then {
    if id == HOME then {
      if sidefits && command 1 (if sideopen then "Hide Sidebar" else "Show Sidebar") then flipside ()
      if panelfits && command 2 (if panelopen then "Hide Conversation" else "Show Conversation") then panelopen = !panelopen
    }
    if id != NONE && command 3 (if stack[count - 1].zoom then "Restore Size" else "Zoom") then zoom id
  } else {
    if command 1 "Home" then open HOME
    if files.available () then if command 2 "My Garden" then open FILES
    if files.scene != 0 && command 3 files.selected.name then open SHEET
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
  ui.box { w = ui.FILL, h = ui.FILL, color = look.BLACK } {
    ui.rect { h = BAR }
    ui.box { w = ui.FILL, h = ui.FILL, clip = true, radius = 6 } {
      art.wallpaper ui.winw (ui.winh - BAR)
    }
  }
  for i in 0..count { window i }
  let id = front ()
  let hadmenu = menus[0] || menus[1] || menus[2]
  ui.key 2900
  ui.box { overlay = true, w = ui.FILL } {
    ui.box { row = true, w = ui.FILL, h = BAR, across = ui.Center, color = look.BLACK } {
      if id >= 0 then heading 0 (label id) id else heading 0 (if id == SHEET then "Drawing" else "Home") id
      if id != NONE then heading 1 "View" id
      heading 2 "Window" id
      ui.rect { w = ui.FILL }
      if data.live then sign_in.control () else ui.box { padx = 8 } {
        ui.label "Anne's Garden" look.WHITE 12 true
      }
    }
  }
  if hadmenu && !menus[0] && !menus[1] && !menus[2] && opening == NONE && closing == NONE && (id >= 0 || id == SHEET) then focus id
}

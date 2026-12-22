-- Width belongs to the tile. The scroll box owns the local viewport.
const BUTTON int = frame.BAR

const GAP int = BUTTON + 8
const BACKGROUND u64 = 0x3C003A1639E7399C
const INK u64 = 0x3C002C442B9E2A2A

global active int = frame.NONE
global fullscreen bool

-- A rail has a stable slot even as fullscreen spaces move past it.
-- The zero-initialized first space is the permanent first rail.
type Space = rec full bool, id int

type Rail = rec
  last int,
  choice int,
  off f32,
  width int

const RAILS int = frame.WINDOWS + 1
const SPACES int = RAILS + frame.WINDOWS

global rails arr RAILS Rail
global spaces arr SPACES Space
global nspaces int
global desk int
global returning bool
global outgoing Space
global direction int
global tracking bool
global band std.scene.elastic.Band
global offset f32
global startoffset f32
global tangent f32
global travel f32
global alternate bool
global parked opt f32
global scroll opt f32
global panning bool
global elapsed f32
global scrollkey u64
global origin int = frame.NONE
global after int = frame.NONE
global reveal int = frame.NONE
global moving int = frame.NONE
global heldx f32
global slide int = frame.NONE
global resizing bool
global dropping bool
global revealing bool
global transition bool
global phase f32
global sampled MonoTime
global anchor f32
global tap bool

-- nspaces is the last index. Fullscreen keeps a tile's rail and
-- position in the document, so restoring it needs no saved geometry.
fn railindex r int -> int = {
  for i in 0..nspaces + 1 { if !spaces[i].full && spaces[i].id == r then return i }
  -1
}

fn expanded id int -> int = {
  for i in 1..nspaces + 1 { if spaces[i].full && spaces[i].id == id then return i }
  0
}

fn owner id int -> int = {
  let i = frame.index id
  if i < 0 then desk else frame.stack[i].rail
}

fn spaceof id int -> int = {
  let n = expanded id
  if n != 0 then n else railindex (owner id)
}

fn onrail i int, r int -> bool = frame.stack[i].rail == r && expanded frame.stack[i].id == 0

fn stopslide = {
  direction = 0
  tracking = false
  band = std.scene.elastic.Band { }
}

fn erase n int = {
  if n <= 0 then return
  if spaces[n].full && (outgoing.full && spaces[n].id == outgoing.id || spaces[n].id == active) then stopslide ()
  for i in n..nspaces { spaces[i] = spaces[i + 1] }
  nspaces = nspaces - 1
}

fn neighbor r int, i int, step int -> int = {
  var j = i + step
  while j >= 0 && j < frame.count {
    if onrail j r then return j
    j = j + step
  }
  -1
}

fn vacate r int, id int, i int = {
  let row = ref rails[r]
  if row.last == id then {
    var j = neighbor r (i - 1) 1
    if j < 0 then j = neighbor r i (-1)
    row.last = if j < 0 then frame.NONE else frame.stack[j].id
  }
  if row.choice == id then row.choice = row.last
}

-- Offset is the position of the active page in screen heights. Settle
-- to zero with the release velocity and a stationary end. Limit the
-- initial tangent so the curve stays between the two pages.
fn settle velocity f32 = {
  tracking = false
  band = std.scene.elastic.Band { }
  startoffset = offset
  let slope = velocity * f32 SWITCH / f32 1000ms
  tangent = if offset < 0 then std.ui.clampf slope 0 (-3 * offset) else std.ui.clampf slope (-3 * offset) 0
  travel = 0
  sampled = monotime ()
  if offset == 0 then direction = 0
}

-- Switching spaces leaves the other apps fullscreen. A pointer press
-- has already given its exact node the keys.
-- Exchange the roles of two visible pages without moving either.
fn visit id int, r int = {
  if active == id && desk == r then return
  let old = spaceof active
  let next = if id == frame.NONE then railindex r else spaceof id
  if old != next && !transition && !dialog () then {
    let dest = spaces[next]
    let step = if next > old then 1 else -1
    offset = if direction != 0 && outgoing.full == dest.full && outgoing.id == dest.id then offset - f32 direction else f32 step
    outgoing = spaces[old]
    direction = step
    alternate = !alternate
    settle 0
  } else stopslide ()
  if old != next || transition then parked = Some rails[r].off
  desk = r
  active = id
  slide = frame.NONE
  moving = frame.NONE
  transition = false
  fullscreen = spaces[next].full
  phase = if fullscreen then 1 else 0
  returning = fullscreen
  if !fullscreen then rails[r].last = id
  if !dialog () then std.ui.letgo ()
  std.ui.again ()
}

fn activate id int = visit id (owner id)

-- A client arriving in the map can populate the empty rail, but the
-- window Escape returns to stays put for as long as it exists.
fn choose id int = {
  let r = owner id
  if expanded id == 0 && rails[r].last == frame.NONE then {
    rails[r].last = id
    rails[r].choice = id
  }
  if mapping && (active != frame.NONE || r != desk) then return
  activate id
  if !fullscreen then reveal = id
  if !dialog () then frame.focus id
}

fn removed id int, i int, r int = {
  if carried == id then carried = frame.NONE
  erase (expanded id)
  vacate r id i
  if active == id then {
    activate rails[r].last
    frame.focus active
    reveal = active
  }
  if mapchoice == id then {
    mapdesk = r
    mapchoice = rails[r].last
  }
}

fn switchspace step int = {
  if dialog () || moving != frame.NONE || resizing then return
  let n = spaceof active + step
  if n < 0 || n > nspaces then return
  let dest = spaces[n]
  if dest.full then activate dest.id else visit rails[dest.id].last dest.id
  frame.focus active
}

-- Preview the neighbor without moving focus. The sign can change
-- mid-gesture, including when catching a slide already in flight.
-- Project the last 180 ms of motion forward. Ignore tiny flicks.
fn swipe event sys.desktop.Pick = {
  use std.scene.elastic std.ui sys.desktop
  if overview () || transition || dialog () || moving != frame.NONE || resizing || ui.winh <= 0 then {
    if tracking then settle 0
    return
  }
  let height = f32 ui.winh
  let n = spaceof active
  if direction == 0 then offset = 0
  let delta = offset * height + band.shift * elastic.RESISTANCE + event.delta
  let past = n == 0 && delta > 0 || n == nspaces && delta < 0
  tracking = event.kind == desktop.Swipe
  if past then {
    direction = 0
    offset = 0
    band = elastic.pull delta height
    if !tracking then elastic.release (ref band) (if event.kind == desktop.Lift then event.speed else 0) height
    return ui.again ()
  }
  band = elastic.Band { }
  offset = ui.clampf (delta / height) (-1) 1
  direction = if offset < 0 then -1 else if offset > 0 then 1 else 0
  let other = n - direction
  outgoing = spaces[other]
  if !tracking && direction != 0 then {
    let velocity = if event.kind == desktop.Lift then event.speed / height else 0
    let distance = f32 direction * offset
    if event.kind == desktop.Lift && distance >= 0.03 && distance + f32 direction * velocity * 0.18 >= 0.5 then switchspace (-direction)
    settle velocity
  }
  ui.again ()
}

fn insert window frame.Window = {
  var tile = window
  let id = tile.id
  var i = frame.index after
  if id <= frame.SHEET then {
    i = frame.index files.requester
    if trial.owns (frame.SHEET - id) then {
      let source = files.attached trial.origin.id
      if source >= 0 then i = frame.index (frame.SHEET - source)
    }
  }
  tile.rail = if i < 0 then desk else frame.stack[i].rail
  if i < 0 then i = frame.count - 1
  var j = frame.count
  while j > i + 1 {
    frame.stack[j] = frame.stack[j - 1]
    j = j - 1
  }
  let w = if id == frame.HOME then if files.available () then 437 else 1192 else if frame.isbrowser id then 771 else if frame.iscode id then 852 else if id <= frame.SHEET then 544 else 560
  frame.stack[j] = tile
  frame.stack[j].width = w
  frame.count = frame.count + 1
  choose id
}

-- Reorder only between descriptions. Moving one tile leaves all others
-- in their relative order, including clients which have keyboard focus.
-- The midpoint between two possible left edges is the same in
-- either direction, even for unequal tiles. A move can skip slots.
fn sync = {
  after = frame.NONE
  if trial.arrange then {
    trial.arrange = false
    if trial.owns trial.slot then frame.bring (frame.SHEET - trial.slot)
  }
  if trial.placing then {
    trial.placing = false
    let i = files.attached trial.origin.id
    if i >= 0 then frame.bring (frame.SHEET - i)
  }
  if std.ui.held == 0 then resizing = false
  if moving == frame.NONE then return
  let i = frame.index moving
  if i < 0 || fullscreen then {
    moving = frame.NONE
    return
  }
  if std.scene.host.own >= 0 then {
    edge ()
    heldx = sys.desktop.pointerx + viewport () - f32 (GAP + BUTTON) - anchor
  }
  var j = i
  var x = left i
  let step = if heldx < f32 x then -1 else 1
  var next = neighbor desk j step
  while next >= 0 {
    let distance = width next + GAP
    if (heldx - f32 x) * f32 step <= f32 distance / 2 then break
    let tile = frame.stack[j]
    frame.stack[j] = frame.stack[next]
    frame.stack[next] = tile
    x = x + step * distance
    j = next
    next = neighbor desk j step
  }
  if std.ui.held == 0 then {
    dropping = true
    moving = frame.NONE
  }
}

-- A fullscreen window occupies its original slot during the zoom.
fn visible i int, r int -> bool = transition && r == desk && frame.stack[i].id == active || onrail i r

-- Positions are relative to the start of the padded scroll content.
fn before r int, i int -> int = {
  var x = 0
  for j in 0..i { if visible j r then x = x + width j + GAP }
  x
}

fn left i int -> int = before desk i
fn extent r int -> int = before r frame.count + std.ui.winw / 4
fn limit r int -> f32 = f32 (std.ui.max 0 (extent r + 2 * GAP - std.ui.winw))

fn viewport -> f32 = {
  use std.ui
  if let offset = scroll then return offset
  let id = ui.find (ui.mix scrollkey 2)
  if id == 0 then return 0
  let off = -ui.sent[int id].n.scrollx
  if fullscreen && !transition then off else ui.clampf off 0 (limit desk)
}

-- Accelerate toward either edge. Even with a stationary pointer each
-- new frame advances the viewport and recomputes the held tile's slot.
fn edge = {
  use std.ui
  if ui.held == 0 || panning then return
  let margin = f32 (ui.min 80 (ui.winw / 4))
  if margin <= 0 then return
  let x = sys.desktop.pointerx
  let vx = ui.clampf ((x - f32 ui.winw + margin) / margin) 0 1 - ui.clampf ((margin - x) / margin) 0 1
  if vx == 0 then return
  let off = viewport ()
  let next = ui.clampf (off + vx * 1400 * elapsed) 0 (limit desk)
  if next == off then return
  scroll = Some next
  panning = true
}

fn width i int -> int = {
  let room = std.ui.max 1 (std.ui.winw - 2 * GAP)
  std.ui.min room frame.stack[i].width
}

-- The caption strip, gutters and the empty end of the rail all pan
-- with a vertical wheel. x is in document coordinates.
fn outside x f32, y f32 -> bool = {
  if y < f32 GAP || y >= f32 (std.ui.winh - GAP) then return true
  var left = GAP
  for i in 0..frame.count {
    if !visible i desk then continue
    if x < f32 left then return true
    left = left + width i
    if x < f32 left then return false
    left = left + GAP
  }
  true
}

-- Match the same logical keys at the display and in the rail, including
-- when an embedded client or a text field owns the rest of the keyboard.
type Shortcut = enum#u32 Unbound#0 | Step#1 | Close#2 | Fullscreen#3 | ChangeSpace#4 | ToggleMap#5 | Browse#6 | Dive#7

fn shortcut logical u32, mods u32 -> Shortcut = {
  use std.scene std.ui
  if logical == 32 && mods == scene.MOD_ALT && scene.host.own >= 0 || logical == ui.KEY_ESC && mapping then return ToggleMap
  if overview () then {
    if !mapping || mods != 0 && mods != scene.MOD_ALT then return Unbound
    if logical == ui.KEY_ENTER then return Dive
    if logical == ui.KEY_LEFT || logical == ui.KEY_RIGHT || logical == ui.KEY_UP || logical == ui.KEY_DOWN then return Browse
    return Unbound
  }
  if logical == ui.KEY_LEFT || logical == ui.KEY_RIGHT then {
    if mods == scene.MOD_META | scene.MOD_ALT then return Step
  }
  if logical == ui.KEY_UP || logical == ui.KEY_DOWN then {
    if mods == scene.MOD_CTRL || mods == scene.MOD_CTRL | scene.MOD_ALT then return ChangeSpace
  }
  if logical == ui.edit.KEY_TAB && mods & (0xFFFFFFFF ^ scene.MOD_SHIFT) == scene.MOD_META then return Step
  if mods == scene.MOD_META && logical == u32 "w"[0] then return Close
  if mods == scene.MOD_META | scene.MOD_SHIFT && logical == u32 "f"[0] then return Fullscreen
  Unbound
}

-- The client gets the live size throughout the zoom. Advance once per
-- presented frame, and reverse in place if the user toggles again.
const ZOOM Duration = 260ms

const SLIDE int = 180
const SWITCH Duration = 320ms

fn advance = {
  use std.ui
  if !overview () && !fullscreen && !transition then {
    if let off = parked then rails[desk].off = off else rails[desk].off = viewport ()
  }
  dropping = false
  revealing = false
  panning = false
  scroll = None
  let now = monotime ()
  if flying () then {
    let step = f32 (now - sampled) / f32 SWITCH
    altitude = ui.clampf (altitude + (if mapping then step else -step)) 0 1
    if altitude == 0 then frame.focus active
  }
  std.scene.elastic.advance (ref band) now
  elapsed = ui.clampf (f32 (now - sampled) / f32 1000ms) 0 0.033
  if direction != 0 && !tracking then {
    travel = ui.clampf (travel + f32 (now - sampled) / f32 SWITCH) 0 1
    let t = travel
    offset = (1 - t) * (1 - t) * ((1 + 2 * t) * startoffset + t * tangent)
    if t >= 1 then direction = 0
  }
  let step = f32 (now - sampled) / f32 ZOOM
  sampled = now
  if !transition then return
  phase = ui.clampf (phase + (if fullscreen then step else -step)) 0 1
  transition = if fullscreen then phase < 1 else phase > 0
}

fn leave = {
  carried = frame.NONE
  mapping = false
  altitude = 0
  stopslide ()
  fullscreen = false
  erase (expanded active)
  rails[desk].last = active
  showmenu = false
  transition = true
  sampled = monotime ()
  std.ui.again ()
}

-- A background app may relinquish its own space without changing
-- the one the user is looking at.
fn restore id int = {
  let n = expanded id
  if n == 0 then return
  if id == active then return leave ()
  let r = owner id
  erase n
  if rails[r].last == frame.NONE then {
    rails[r].last = id
    rails[r].choice = id
    if r == desk && !fullscreen then choose id
  }
  std.ui.again ()
}

fn toggle = {
  if fullscreen then return leave ()
  if active == frame.NONE then return
  stopslide ()
  moving = frame.NONE
  slide = frame.NONE
  transition = true
  sampled = monotime ()
  nspaces = nspaces + 1
  spaces[nspaces] = Space { full = true, id = active }
  vacate desk active (frame.index active)
  fullscreen = true
  returning = false
  std.ui.again ()
}

-- The empty rail may have gained a window since the last frame.
fn navigation = {
  use std.ui
  if mapping && mapchoice == frame.NONE then mapchoice = rails[mapdesk].choice
  var n = 0
  for i in 0..ui.keyn {
    let k = ui.keyevents[i]
    let step = if k.logical == ui.KEY_UP || k.logical == ui.KEY_LEFT || k.logical == ui.edit.KEY_TAB && k.modifiers & std.scene.MOD_SHIFT != 0 then -1 else 1
    let action = shortcut k.logical k.modifiers
    if carried != frame.NONE && action != ToggleMap then continue
    if overview () && action == Unbound then continue
    match action {
      ToggleMap => if mapping then dive active false else climb ()
      Browse => browse (k.logical == ui.KEY_LEFT || k.logical == ui.KEY_RIGHT) step
      Dive => dive mapchoice true
      ChangeSpace => switchspace step
      Step => {
        if fullscreen || transition then continue
        var j = neighbor desk (frame.index active) step
        if j < 0 && k.logical == ui.edit.KEY_TAB then j = neighbor desk (if step > 0 then -1 else frame.count) step
        if j >= 0 then choose frame.stack[j].id else reveal = active
      }
      Close => if active != frame.NONE then frame.close active
      Fullscreen => toggle ()
      Unbound => {
        if k.textsize > 0 || k.modifiers == 0 then reveal = active
        ui.keyevents[n] = k
        n = n + 1
      }
    }
  }
  ui.keyn = n
}

-- Record the point in the caption under the pointer. Once the tile
-- starts moving, use the display position so that motion of the captured
-- caption cannot feed back into the drag.
-- A nested Home only receives coordinates relative to its caption.
fn drag i int, resize bool = {
  use std.ui std.scene
  if ui.sunk != 0 then return
  let key = ui.els[ui.current].key
  ui.els[ui.current].drags = true
  if ui.pressin.owner == key then {
    anchor = ui.pressin.x
    resizing = resize
    slide = frame.NONE
    let id = frame.stack[i].id
    tap = active == id
    activate id
    frame.focus id
  }
  if ui.dragin.owner != key then return
  let dx = ui.dragin.x - anchor
  if dx > scene.CLICKNEAR || dx < -scene.CLICKNEAR then tap = false
  let tile = ref frame.stack[i]
  if resize then {
    let room = ui.winw - 2 * GAP
    if room <= 240 then return
    tile.width = int (ui.clampf (f32 (width i) + dx + 0.5) 240 (f32 room))
  } else {
    if moving != tile.id && dx <= scene.CLICKNEAR && dx >= -scene.CLICKNEAR then return
    tap = false
    if scene.host.own < 0 then heldx = (if moving == tile.id then heldx else f32 (left i)) + dx
    moving = tile.id
    slide = moving
  }
  ui.again ()
}

global popup int = frame.NONE
global adding bool
global showmenu bool

fn options id int, add bool, clicked bool = {
  use std.ui
  if clicked then {
    popup = id
    adding = add
    showmenu = true
    ui.again ()
  }
  if popup != id || adding != add then return
  let shown = showmenu
  ui.menu 1 (ref showmenu) { w = 224, maxh = ui.winh - GAP, scroll = true, pad = 5, radius = 6, color = look.WHITE, shadow = 14, shadowy = 6, shadowcolor = look.PRESS } {
    if add then {
      if files.available () && files.freewindow () >= 0 && frame.command 10 "New Browser" then files.separate (files.bywindow frame.FILES)
      if files.available () && frame.command 11 "Find a Program..." then files.home files.FIND
      ui.rect { w = ui.FILL, h = 1, color = look.RULE }
      frame.commands 2 id
      if data.live then {
        ui.rect { w = ui.FILL, h = 1, color = look.RULE }
        sign_in.control ()
      }
    } else if frame.isbrowser id then {
      frame.commands 3 id
      ui.rect { w = ui.FILL, h = 1, color = look.RULE }
      ui.key 31
      ui.box { w = ui.FILL } { frame.commands 1 id }
      ui.rect { w = ui.FILL, h = 1, color = look.RULE }
      ui.key 32
      ui.box { w = ui.FILL } {
        let pane = files.bywindow id
        var root = pane.place.root
        while root != 0 && root != files.GARDEN {
          if frame.command (100 - root) (files.title root) then files.visit pane root pane.place.id
          root = files.parent root
        }
        frame.commands 4 id
      }
    } else if id <= frame.SHEET then frame.commands 3 id else if id == frame.HOME then frame.commands 1 id else frame.commands 0 id
  }
  if shown && !showmenu && !dialog () then frame.focus active
}

-- The inset above each sheet carries the title. Only the active sheet
-- owns close and expand hit targets. Tap its title for its commands.
fn caption i int, name str = {
  use std.ui
  let id = frame.stack[i].id
  let selected = active == id
  let hide = moving != frame.NONE && moving != id || transition
  ui.box { w = ui.FILL, h = GAP, row = true, across = ui.Center, fade = (if hide then 1 else 0), curve = std.scene.EaseOut, duration = 100 } {
    if selected then {
      let close = ui.press 1 { w = BUTTON, h = GAP, along = ui.Center, across = ui.Center, pressed = look.PRESS } {
        ui.box { fade = 0.08 } { ui.sizedicon ui.icons.Cross false 14 }
      }
      if close.clicked then frame.close id
    } else ui.rect { w = BUTTON }
    ui.press 2 { w = ui.FILL, h = GAP, along = ui.Center, across = ui.Center } { p =>
      drag i false
      ui.box { w = ui.FILL, maxw = 224 } {
        ui.cutat name (if selected then INK else 0x3C00366F36053565) ui.Center (ui.latin.medium ()) (13 * 64)
        if selected then options id false (p.clicked && tap)
      }
      if p.clicked && !tap && slide != id then reveal = id
    }
    if selected then {
      let expand = ui.press 3 { w = BUTTON, h = GAP, along = ui.Center, across = ui.Center, pressed = look.PRESS } {
        ui.rect { w = 10, h = 10, border = 1.5, bordercolor = INK }
      }
      if expand.clicked then {
        frame.focus id
        toggle ()
      }
    } else ui.rect { w = BUTTON }
  }
}

fn plus id int = {
  use std.ui
  ui.press 9 { w = GAP, h = BUTTON, along = ui.Center, across = ui.Center, pressed = look.PRESS } { p =>
    ui.box { fade = (if id == active then 0.08 else 0.76) } { ui.icon ui.icons.Plus false }
    if p.clicked then activate id
    options id true p.clicked
  }
}

-- Figma 191:205872. Both tiles have the same soft shadow. The active
-- tile gets a second, tighter edge just outside its rounded clip.
-- Keep the motion group even at rest so a single large move can
-- animate directly from the previous slot.
-- Each tile appears once. Its local scroll groups and fields keep
-- their identity when the map or a drag changes its parent.
fn tile i int, x int, amount f32 = {
  use std.ui
  let id = frame.stack[i].id
  let w = width i + int (amount * f32 (ui.winw - width i) + 0.5)
  let inset = int ((1 - amount) * f32 GAP + 0.5)
  let full = ui.max 1 (ui.winh - 2 * inset)
  let panel = if amount == 0 && id <= frame.SHEET then trial.panel (frame.SHEET - id) w full else 0
  let h = full - panel
  let dx = if moving == id then heldx - f32 x else if amount == 1 && !transition then -f32 GAP else if amount > 0 then (viewport () - f32 (x + GAP)) * amount else 0
  let animate = id != moving && id != carried && !resizing && !transition && !flying () && amount == 0
  let lift = phase * phase * (3 - 2 * phase)
  let dy = if !transition then f32 0 else if id == active then 0.55 * f32 ui.winh * lift * (1 - lift) else -f32 ui.winh * lift
  origin = id
  ui.box { row = true, h = ui.winh } {
    if ui.sunk == 0 then ui.els[ui.current].key = ui.mix (u64 (3000 + id)) frame.stack[i].inc
    ui.rect { w = x }
    ui.box { row = true, w = w + GAP, h = ui.winh, offsetx = dx, offsety = f32 (inset - GAP) + dy, curve = (if animate then std.scene.EaseOut else std.scene.NoCurve), duration = SLIDE } {
      ui.box { w = w, h = full + GAP } {
        if amount == 1 then ui.rect { h = GAP } else if id <= frame.SHEET then caption i (files.sheetname (frame.SHEET - id)) else caption i (frame.label id)
        let first = ui.count
        let press = ui.pressin.owner
        ui.key 2
        ui.box { w = w, h = h, gap = -h } {
          if amount < 1 then {
            ui.rect { w = w, h = h, radius = 4, shadow = 22, shadowy = 18, shadowcolor = ui.half 0.30 << 48 }
            if active == id then ui.rect { w = w, h = h, radius = 4, shadow = 0.5, shadowy = 0.5, spread = 1, blend = std.scene.PlusDarker, shadowcolor = ui.half 0.20 << 48 }
            ui.rect { w = w, h = h, radius = 4, spread = 0.5, blend = std.scene.PlusDarker, shadowcolor = ui.half 0.15 << 48 }
          }
          ui.press 4 { w = w, h = h, clip = true, radius = 4, color = (if frame.isbrowser id then 0x3C003B943B713B5F else look.WHITE) } {
            frame.contents id w h
          }
        }
        if panel > 0 then trial.controls (frame.SHEET - id) w panel 0 0
        if !dialog () && (press != 0 || ui.focus != 0) then for j in first..ui.count {
          let node = ui.els[j].key
          if press == node || ui.focus == node && active != id then {
            let field = ui.focus
            activate id
            if field == node then ui.focus = field
            if press != node then reveal = id
            break
          }
        }
        if (reveal == id || dropping && slide == id) && !fullscreen && !transition && !overview () then {
          revealing = !dropping
          ui.reveal ()
        }
      }
      if amount == 0 && moving != id then {
        ui.key (4000 + id)
        ui.box { w = GAP, h = full, offsety = f32 GAP } {
          plus id
          ui.press 5 { w = GAP, h = ui.FILL, along = ui.Center, across = ui.Center } { p =>
            drag i true
            ui.rect { w = 4, h = ui.min 116 (full / 3), radius = 2, color = (if p.held then look.DARKGREY else ui.half 0.20 << 48) }
          }
          ui.rect { h = BUTTON }
        }
      }
    }
  }
  origin = frame.NONE
}

-- Each row paints one tile at its slot, with the lifted tile last.
-- Park the viewport while fullscreen so the rail and its scrollbar
-- cannot receive input over the app. Keep the same clipping group.
-- A later window step in the same batch takes precedence over the
-- saved map position. An explicit scroll offset would mask ui.reveal.
fn desktop = {
  use std.ui
  navigation ()
  zoom = 1
  if overview () then return atlas ()
  let full = fullscreen && !transition
  if let off = parked then {
    if !full then {
      if reveal == frame.NONE || reveal != active || transition then scroll = Some (ui.clampf off 0 (limit desk))
      parked = None
    }
  } else if full then parked = Some rails[desk].off
  if full then scroll = Some 0 else if transition then {
    var off = viewport ()
    if returning && !fullscreen then {
      let i = frame.index active
      off = -ui.shown (f32 (left i)) (f32 (width i + 2 * GAP)) (-off) (f32 ui.winw)
    }
    scroll = Some off
  }
  var dy = band.shift
  if direction != 0 then {
    let span = f32 (direction * ui.winh)
    dy = offset * f32 ui.winh
    let keys = ui.keyn
    let grab = ui.grabbing
    let field = ui.focus
    let before = ui.fieldbefore
    ui.keyn = 0
    ui.grabbing = false
    ui.focus = 0
    ui.fieldbefore = 0
    page false outgoing (dy - span)
    ui.keyn = keys
    ui.grabbing = grab
    ui.focus = field
    ui.fieldbefore = before
  }
  page true { full = full, id = (if full then active else desk) } dy
  if !transition || fullscreen then reveal = frame.NONE
}

-- Two live, independently clipped pages slide together. The outgoing
-- page keeps its key until it has left the screen, even on reversal.
-- Paint the active surface above the soft shadows of its neighbors.
fn page current bool, space Space, dy f32 = {
  use std.ui
  let full = space.full
  let r = space.id
  let amount = if transition then phase * phase * (3 - 2 * phase) else 0
  let lifted = if transition || slide == frame.NONE then active else slide
  let off = if current then scroll else if full then Some (f32 0) else Some rails[r].off
  ui.key (if current == alternate then 2901 else 2900)
  ui.box { overlay = true, w = ui.winw, h = ui.winh, row = true, clip = true, scroll = !full, scrollto = off, offsety = dy, padx = GAP, color = BACKGROUND } {
    if current then scrollkey = ui.els[ui.current].key
    if !full && !transition && neighbor r (-1) 1 < 0 then plus frame.NONE else ui.box { w = (if full then ui.winw else extent r), h = ui.winh, gap = -ui.winh } {
      if full then tile (frame.index space.id) 0 1 else {
        var x = 0
        var front = -1
        var pos = 0
        for i in 0..frame.count {
          if !visible i r then continue
          if frame.stack[i].id == lifted then {
            front = i
            pos = x
          } else tile i x 0
          x = x + width i + GAP
        }
        if front >= 0 then tile front pos amount
      }
    }
  }
}

-- The map is a camera over full-size, live pages. One unit in a client
-- always means the same thing to its layout, even while zooming out.
global mapping bool

global altitude f32
global zoom f32 = 1
global mapdesk int
global mapchoice int = frame.NONE
global carried int = frame.NONE
global gripx f32
global gripy f32
global dragx f32
global dragy f32

const HIGHLIGHT u64 = 0x3C00371B33CC2E66

fn overview -> bool = mapping || altitude > 0
fn flying -> bool = if mapping then altitude < 1 else altitude > 0

fn climb = {
  if dialog () || moving != frame.NONE || resizing || transition then return
  for i in 0..rails.len { rails[i].choice = rails[i].last }
  stopslide ()
  mapping = true
  mapchoice = active
  mapdesk = desk
  sampled = monotime ()
  std.ui.letgo ()
  std.ui.again ()
}

-- Browse without changing focus or the viewport. Remember the last
-- rail tile while visiting fullscreen spaces, even if it isn't active.
fn browse horizontal bool, step int = {
  let n = expanded mapchoice
  if horizontal then {
    if n != 0 then return
    let i = neighbor mapdesk (frame.index mapchoice) step
    if i < 0 then return
    mapchoice = frame.stack[i].id
    rails[mapdesk].choice = mapchoice
  } else {
    let next = (if n == 0 then railindex mapdesk else n) + step
    if next < 0 || next > nspaces then return
    let dest = spaces[next]
    mapdesk = if dest.full then owner dest.id else dest.id
    mapchoice = if dest.full then dest.id else rails[mapdesk].choice
  }
}

fn showtile r int, id int = {
  let i = frame.index id
  var off = rails[r].off
  if i >= 0 then off = -std.ui.shown (f32 (before r i)) (f32 (width i + 2 * GAP)) (-off) (f32 std.ui.winw)
  rails[r].off = std.ui.clampf off 0 (limit r)
}

fn dive id int, confirm bool = {
  if !mapping || id != frame.NONE && frame.index id < 0 then return
  carried = frame.NONE
  mapping = false
  mapchoice = id
  visit id (if confirm && id == frame.NONE then mapdesk else owner id)
  stopslide ()
  if confirm && !fullscreen then showtile desk id
  reveal = frame.NONE
  parked = Some rails[desk].off
  sampled = monotime ()
  if altitude == 0 then frame.focus active
  std.ui.again ()
}

-- A single hit layer over the live clients keeps a map click out of
-- their content. Keyboard input is reserved until the dive ends.
-- Use ordered drag samples from this fixed hit target. The display
-- pointer can already have moved past the release by the next frame.
fn destination id int, r int, x f32, y f32, w int, h int, radius int = {
  use std.ui
  ui.key (if id == frame.NONE then 10000 + r else 6000 + id)
  ui.box { overlay = true, offsetx = x, offsety = y } {
    let edge = if carried == frame.NONE && mapchoice == id && mapdesk == r then HIGHLIGHT else 0
    ui.press 1 { w = w, h = h, radius = radius, border = 3 / zoom, bordercolor = edge } { hit =>
      if !mapping || ui.sunk != 0 then return
      let key = ui.els[ui.current].key
      ui.els[ui.current].drags = id != frame.NONE
      if ui.pressin.owner == key then {
        gripx = ui.pressin.x
        gripy = ui.pressin.y
      }
      if ui.dragin.owner == key && !flying () then {
        let dx = (ui.dragin.x - gripx) * zoom
        let dy = (ui.dragin.y - gripy) * zoom
        if carried == id || dx * dx + dy * dy > std.scene.CLICKNEAR * std.scene.CLICKNEAR then {
          carried = id
          dragx = x + ui.dragin.x
          dragy = y + ui.dragin.y
          ui.again ()
        }
      }
      if hit.clicked && carried == frame.NONE then {
        mapdesk = r
        dive id true
      }
    }
  }
}

-- The map uses a common scale, but centers each rail independently.
-- Keep the hit geometry fixed while tiles slide into the proposed gap.
type Gap = rec
  full bool,
  create bool,
  rail int,
  rank int,
  x int

type Map = rec
  top f32,
  step f32,
  fade f32,
  scale f32,
  button f32

fn start r int, m Map -> f32 = {
  let row = ref rails[r]
  ((f32 std.ui.winw - f32 row.width * m.scale) / 2 * m.fade - row.off * (1 - m.fade)) / zoom
}

fn gap m Map -> Gap = {
  use std.ui
  if dragy >= m.button && dragx * zoom > f32 ui.winw / 2 - 66 && dragx * zoom < f32 ui.winw / 2 + 66 && canadd () then return Gap { create = true }
  var slot = Gap { full = true }
  for n in 0..nspaces + 1 {
    let space = spaces[n]
    let y = m.top + f32 n * m.step
    if !space.full && dragy < y + f32 ui.winh && (n == 0 || dragy >= y) then {
      let r = space.id
      let x = start r m
      slot = Gap { rail = r }
      var pos = GAP
      for i in 0..frame.count {
        if !onrail i r then continue
        let w = width i
        if dragx < x + f32 pos + f32 w / 2 then break
        pos = pos + w + GAP
        if frame.stack[i].id == carried then continue
        slot.x = slot.x + w + GAP
        slot.rank = slot.rank + 1
      }
      return slot
    }
    if n > 0 && dragy >= y + f32 ui.winh / 2 && (!space.full || space.id != carried) then slot.rank = slot.rank + 1
  }
  slot
}

fn canadd -> bool = {
  var count = 0
  for i in 0..nspaces + 1 { if !spaces[i].full then count = count + 1 }
  count < rails.len
}

fn addrail -> int = {
  for r in 1..rails.len {
    if railindex r >= 0 then continue
    rails[r] = Rail { last = frame.NONE, choice = frame.NONE }
    nspaces = nspaces + 1
    spaces[nspaces] = Space { id = r }
    mapdesk = r
    mapchoice = frame.NONE
    std.ui.again ()
    return r
  }
  -1
}

fn empty r int -> bool = {
  for i in 0..frame.count { if frame.stack[i].rail == r then return false }
  true
}

fn discard r int = {
  if r == 0 || !empty r then return
  erase (railindex r)
  if desk == r then {
    desk = 0
    active = rails[0].last
  }
  if mapdesk == r then {
    mapdesk = desk
    mapchoice = active
  }
  std.ui.again ()
}

-- Commit once on release. Switching rails keeps the width and only
-- permutes visible slots on the destination rail.
fn place slot Gap = {
  let id = carried
  carried = frame.NONE
  let i = frame.index id
  if i < 0 then return
  let source = frame.stack[i].rail
  let dest = if slot.create then addrail () else if slot.full then source else slot.rail
  if dest < 0 then return
  erase (expanded id)
  if slot.full then {
    var j = nspaces + 1
    while j > slot.rank + 1 {
      spaces[j] = spaces[j - 1]
      j = j - 1
    }
    spaces[j] = Space { full = true, id = id }
    nspaces = nspaces + 1
  } else {
    frame.stack[i].rail = dest
    var rank = 0
    for j in 0..i { if onrail j dest then rank = rank + 1 }
    var j = i
    while rank != slot.rank {
      let step = if rank < slot.rank then 1 else -1
      let next = neighbor dest j step
      if next < 0 then break
      let tile = frame.stack[j]
      frame.stack[j] = frame.stack[next]
      frame.stack[next] = tile
      rank = rank + step
      j = next
    }
    if active == frame.NONE && desk == dest then active = id
    if rails[dest].last == frame.NONE || active == id then rails[dest].last = id
    rails[dest].choice = id
  }
  if slot.full || source != dest then vacate source id i
  if active == id then {
    desk = dest
    fullscreen = slot.full
    phase = if fullscreen then 1 else 0
    returning = fullscreen
  }
  showtile source rails[source].last
  if dest != source then showtile dest rails[dest].last
  mapdesk = dest
  mapchoice = id
  slide = frame.NONE
  std.ui.again ()
}

-- Describe one row of the map. While dragging, the source and target
-- positions used for input stay put even as the other tiles move.
fn strip r int, x f32, y f32, radius int, lifted int, slot Gap = {
  use std.ui
  let row = ref rails[r]
  ui.key (50000 + r)
  ui.box { overlay = true, offsetx = x, offsety = y, curve = (if flying () then std.scene.NoCurve else std.scene.EaseOut), duration = SLIDE } {
    ui.box { w = row.width, h = ui.winh, padx = GAP, gap = -ui.winh, clip = true, color = BACKGROUND, radius = radius } {
      if row.last == frame.NONE then plus frame.NONE
      var pos = 0
      var rank = 0
      for i in 0..frame.count {
        if !onrail i r || i == lifted then continue
        if lifted >= 0 && frame.stack[lifted].rail == r && expanded carried == 0 && !slot.full && !slot.create && slot.rail == r && rank == slot.rank then pos = pos + width lifted + GAP
        tile i pos 0
        pos = pos + width i + GAP
        rank = rank + 1
      }
    }
  }
}

-- Commit the final ordered sample before consuming Return or Escape.
-- When the target is a rail, keep it under the pointer until
-- release. Only a fullscreen reorder shifts whole rows.
-- Consume the final move before a queued Return or Escape.
fn atlas = {
  use std.ui
  let t = altitude * altitude * (3 - 2 * altitude)
  let w = f32 ui.winw
  let h = f32 ui.winh
  var widest = ui.winw
  for i in 0..nspaces + 1 {
    if spaces[i].full then continue
    let r = spaces[i].id
    rails[r].width = ui.max ui.winw (before r frame.count + GAP)
    widest = ui.max widest rails[r].width
  }
  let stride = ui.winh + 2 * GAP
  let height = ui.winh + nspaces * stride
  let room = ui.max 1 (ui.winh - 56)
  let fit = std.paint.low (w / f32 (widest + 2 * GAP)) (f32 room / f32 (height + 2 * GAP))
  let target = std.paint.low 0.82 fit
  zoom = 1 - (1 - target) * t
  let radius = int (6 / zoom + 0.5)
  let current = spaceof active
  let top = (f32 room - f32 height * target) / 2
  let y = (top * t - f32 current * h * (1 - t)) / zoom
  let column = (w - w * target) / 2 * t / zoom
  let step = (f32 stride * target * t + h * (1 - t)) / zoom
  let wide = int (w / zoom) + 1
  let tall = int (h / zoom) + 1
  let m = Map { top = y, step = step, fade = t, scale = target, button = (h - 48) / zoom }
  let lifted = frame.index carried
  let full = expanded carried != 0
  var slot = Gap { }
  if lifted >= 0 then slot = gap m
  ui.key 5000
  ui.box { overlay = true } { ui.rect { w = wide, h = tall, color = 0x3C0031C031003040 } }
  var row = 0
  for i in 0..nspaces + 1 {
    let space = spaces[i]
    let id = space.id
    if space.full && id == carried then {
      if !slot.full then row = row + 1
      continue
    }
    if full && slot.full && row == slot.rank + 1 then row = row + 1
    let line = y + f32 row * step
    row = row + 1
    if !space.full then strip id (start id m) line radius lifted slot else {
      ui.key (8000 + id)
      ui.box { overlay = true, offsetx = column, offsety = line, curve = (if flying () then std.scene.NoCurve else std.scene.EaseOut), duration = SLIDE } {
        ui.box { w = ui.winw, h = ui.winh, padx = GAP, clip = true, radius = radius, color = BACKGROUND } {
          tile (frame.index id) 0 1
        }
      }
    }
  }
  if lifted >= 0 then {
    let compact = full && !slot.full
    let inset = if full && !compact then 0 else GAP
    let tw = if inset == 0 then ui.winw else width lifted
    let th = ui.winh - 2 * inset
    let r = if inset == 0 then radius else 4
    let px = dragx - (if compact then gripx * f32 tw / w else gripx)
    let py = dragy - (if compact then gripy * f32 th / h else gripy)
    ui.key 5004
    ui.box { overlay = true, offsetx = px, offsety = py, fade = 0.14 } {
      ui.box { w = tw, h = th, clip = true, radius = r, shadow = 16 / zoom, shadowy = 6 / zoom, shadowcolor = ui.half 0.38 << 48 } {
        ui.box { offsetx = f32 (GAP - inset), offsety = -f32 inset } {
          tile lifted 0 (if inset == 0 then 1 else 0)
        }
      }
    }
    ui.key 5005
    ui.box { overlay = true, offsetx = px, offsety = py } {
      ui.rect { w = tw, h = th, radius = r, border = 3 / zoom, bordercolor = HIGHLIGHT }
    }
    let bar = ui.max 1 (int (3 / zoom + 0.5))
    if slot.full && !full then {
      let line = ui.clampf (y + f32 (slot.rank + 1) * step - (step - h + f32 bar) / 2) 0 (f32 tall - 2 * f32 bar)
      ui.key 5006
      ui.box { overlay = true, offsetx = column, offsety = line } {
        ui.rect { w = ui.winw, h = bar, radius = bar / 2, color = HIGHLIGHT, spread = 1 / zoom, shadowcolor = look.WHITE }
      }
    } else if !slot.full && !slot.create && (full || slot.rail != frame.stack[lifted].rail) then {
      let x = start slot.rail m
      let line = y + f32 (railindex slot.rail) * step
      ui.key 5007
      ui.box { overlay = true, offsetx = x + f32 slot.x + f32 (GAP - bar) / 2, offsety = line + f32 GAP } {
        ui.rect { w = bar, h = ui.winh - 2 * GAP, radius = bar / 2, color = HIGHLIGHT, spread = 1 / zoom, shadowcolor = look.WHITE }
      }
    }
  }
  ui.key 5002
  ui.box { overlay = true } {
    let back = ui.press 1 { w = wide, h = tall } { }
    if back.clicked then dive active false
  }
  var closing = -1
  for n in 0..nspaces + 1 {
    let space = spaces[n]
    let r = space.id
    let line = y + f32 n * step
    if space.full then {
      destination r (owner r) column line ui.winw ui.winh radius
      continue
    }
    let x = start r m
    let railw = rails[r].width
    if rails[r].last == frame.NONE then {
      destination frame.NONE r x line railw ui.winh radius
      if r != 0 && empty r && !flying () then {
        ui.key (11000 + r)
        let size = ui.max 1 (ui.min ui.winh (int (32 / zoom)))
        ui.box { overlay = true, offsetx = x + f32 (railw - size), offsety = line } {
          let close = ui.press 1 { w = size, h = size, along = ui.Center, across = ui.Center, pressed = look.PRESS } {
            ui.sizedicon ui.icons.Cross false (size / 2)
          }
          if close.clicked then closing = r
        }
      }
    } else {
      ui.key (12000 + r)
      ui.box { overlay = true, offsetx = x, offsety = line } {
        let rail = ui.press 1 { w = railw, h = ui.winh, radius = radius } { }
        if rail.clicked then dive rails[r].last true
      }
      var pos = x + f32 GAP
      for i in 0..frame.count {
        if !onrail i r then continue
        destination frame.stack[i].id r pos (line + f32 GAP) (width i) (ui.winh - 2 * GAP) 4
        pos = pos + f32 (width i + GAP)
      }
    }
  }
  if closing >= 0 then discard closing
  if mapping && !flying () && canadd () then {
    let bw = int (132 / zoom)
    let bh = int (36 / zoom)
    ui.key 5008
    ui.box { overlay = true, offsetx = f32 (wide - bw) / 2, offsety = m.button } {
      let add = ui.press 1 { w = bw, h = bh, radius = bh / 2, row = true, along = ui.Center, across = ui.Center, gap = int (7 / zoom), color = (if slot.create then HIGHLIGHT else INK), pressed = look.PRESS } {
        ui.sizedicon ui.icons.Plus true (int (14 / zoom))
        ui.label "New rail" look.WHITE (int (14 / zoom + 0.5)) true
      }
      if add.clicked then { let _ = addrail () }
    }
  }
  if carried != frame.NONE && ui.held == 0 then place (gap m)
}

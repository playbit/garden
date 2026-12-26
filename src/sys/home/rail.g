-- Width belongs to the tile. The scroll box owns the local viewport.
const BUTTON int = frame.BAR

const GAP int = BUTTON + 8

global active int = frame.NONE
global fullscreen bool

-- A rail has a stable slot even as fullscreen spaces move past it.
-- Rail zero always exists, at any position in the list.
type Space = rec full bool, id int

type Rail = rec
  last int,
  choice int,
  off f32,
  sky f32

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

-- Remember the raised tile at rest too, so the first motion can
-- reuse the picture that is already on screen.
global shellindex int = -1

global bodyindex int = -1
global heldx f32
global slide int = frame.NONE
global resizing bool
global fitting bool
global fit Fit
global dropping bool
global revealing bool
global transition bool
global phase f32
global expansion Zoom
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
  for i in 0..nspaces + 1 { if spaces[i].full && spaces[i].id == id then return i }
  -1
}

fn owner id int -> int = {
  let i = frame.index id
  if i < 0 then desk else frame.stack[i].rail
}

fn spaceof id int -> int = {
  let n = expanded id
  if n >= 0 then n else railindex (owner id)
}

fn onrail i int, r int -> bool = frame.stack[i].rail == r && expanded frame.stack[i].id < 0

fn stopslide = {
  direction = 0
  tracking = false
  band = std.scene.elastic.Band { }
}

fn erase n int = {
  if n < 0 then return
  if movingrow == n then movingrow = -1 else if movingrow > n then movingrow = movingrow - 1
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
  fitting = false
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
  if expanded id < 0 && rails[r].last == frame.NONE then {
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
  if context == id then context = frame.NONE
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
-- A final move and release can arrive in the same description.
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
  if std.ui.held == 0 && std.ui.dragin.owner == 0 then resizing = false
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
fn before r int, i int, view int -> int = {
  var x = 0
  for j in 0..i { if visible j r then x = x + widthat j view + GAP }
  x
}

fn left i int -> int = before desk i std.ui.winw
fn extent r int -> int = before r frame.count std.ui.winw + std.ui.winw / 4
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

fn width i int -> int = widthat i std.ui.winw

fn widthat i int, view int -> int = {
  let room = std.ui.max 1 (view - 2 * GAP)
  let target = if frame.stack[i].zoomed then room else std.ui.min room frame.stack[i].width
  if !fitting || frame.stack[i].id != active then return target
  int (f32 fit.width + f32 (target - fit.width) * fit.amount + 0.5)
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
type Shortcut = enum#u32 Unbound#0 | Step#1 | Close#2 | Fullscreen#3 | ChangeSpace#4 | ToggleMap#5 | Browse#6 | Dive#7 | OpenSettings#8

fn shortcut logical u32, mods u32 -> Shortcut = {
  use std.scene std.ui
  if logical == 32 && mods == scene.MOD_ALT && scene.host.own >= 0 || logical == ui.KEY_ESC && mapping then return ToggleMap
  if overview () then {
    if !mapping || mods != 0 && mods != scene.MOD_ALT then return Unbound
    if logical == ui.KEY_ENTER then return Dive
    if logical == ui.KEY_LEFT || logical == ui.KEY_RIGHT || logical == ui.KEY_UP || logical == ui.KEY_DOWN then return Browse
    return Unbound
  }
  if logical == 32 && mods == scene.MOD_ALT | scene.MOD_META && files.available () then return OpenSettings
  if logical == ui.KEY_LEFT || logical == ui.KEY_RIGHT then {
    if mods == scene.MOD_META | scene.MOD_ALT then return Step
  }
  if logical == ui.KEY_UP || logical == ui.KEY_DOWN then {
    if mods == scene.MOD_META | scene.MOD_ALT || mods == scene.MOD_CTRL || mods == scene.MOD_CTRL | scene.MOD_ALT then return ChangeSpace
  }
  if logical == ui.edit.KEY_TAB && mods & (0xFFFFFFFF ^ scene.MOD_SHIFT) == scene.MOD_META then return Step
  if mods == scene.MOD_META && logical == u32 "w"[0] then return Close
  if mods == scene.MOD_META | scene.MOD_SHIFT && logical == u32 "f"[0] then return Fullscreen
  Unbound
}

-- Each zoom starts at the displayed value, including on reversal.
type Zoom = rec start MonoTime, initial f32

const ZOOM Duration = 180ms
const FULLSCREEN Duration = 250ms
const SLIDE int = 180
const SWITCH Duration = 320ms

-- UI Gallery's zero-bounce spring. Normalize its travel over one duration
-- so the live layout reaches its exact endpoint without a final jump.
fn spring age Duration, duration Duration, initial f32, target f32 -> f32 = {
  if age <= 0 then return initial
  if age >= duration then return target
  let now = std.scene.store.sprung 1 0 (float age / float duration)
  let end = std.scene.store.sprung 1 0 1
  initial + (target - initial) * f32 ((1 - now.p) / (1 - end.p))
}

-- The grip, neighboring tiles and scroll position share one curve.
-- Measure the final scroll limit at the target width, especially when
-- restoring the last tile. A reversal starts at the displayed size.
type Fit = rec
  start MonoTime,
  width int,
  initial f32,
  amount f32

fn fitwindow i int = {
  let w = width i
  let off = viewport ()
  frame.stack[i].zoomed = !frame.stack[i].zoomed
  fit = Fit { start = monotime (), width = w, initial = off }
  fitting = true
  std.ui.again ()
}

-- Earlier tiles and the scroll limit can also change during a resize.
fn advancefit now MonoTime = {
  if fit.amount == 1 then {
    fitting = false
    return
  }
  fit.amount = 1
  let target = std.ui.clampf (f32 (left (frame.index active))) 0 (limit desk)
  fit.amount = spring (now - fit.start) ZOOM 0 1
  scroll = Some (fit.initial + (target - fit.initial) * fit.amount)
}

-- Keep a maximized window aligned across display changes, unless the
-- person has scrolled away. Compare before clamping to the new extent.
fn realign view int, off f32 = {
  if view == std.ui.winw then return
  let i = frame.index active
  if i >= 0 && frame.stack[i].zoomed && off == f32 (before desk i view) then scroll = Some (f32 (left i))
}

fn advance now MonoTime = {
  use std.ui
  if !overview () && !fullscreen && !transition then {
    if let off = parked then rails[desk].off = off else rails[desk].off = viewport ()
  }
  dropping = false
  revealing = false
  panning = false
  scroll = None
  if fitting then advancefit now
  if !fitting && !overview () && !fullscreen && !transition then {
    let id = ui.find (ui.mix scrollkey 2)
    if id != 0 then realign (int ui.sent[int id].n.w) (-ui.sent[int id].n.scrollx)
  }
  if flying () then {
    altitude = spring (now - flight.start) ZOOM flight.initial (if mapping then 1 else 0)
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
  sampled = now
  if !transition then return
  phase = spring (now - expansion.start) FULLSCREEN expansion.initial (if fullscreen then 1 else 0)
  transition = if fullscreen then phase < 1 else phase > 0
}

fn leave = {
  carried = frame.NONE
  movingrow = -1
  context = frame.NONE
  holdkey = 0
  mapping = false
  altitude = 0
  stopslide ()
  fullscreen = false
  erase (expanded active)
  rails[desk].last = active
  showmenu = false
  transition = true
  expansion = Zoom { monotime (), phase }
  std.ui.again ()
}

-- A background app may relinquish its own space without changing
-- the one the user is looking at.
fn restore id int = {
  let n = expanded id
  if n < 0 then return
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
  fitting = false
  stopslide ()
  moving = frame.NONE
  slide = frame.NONE
  transition = true
  expansion = Zoom { monotime (), phase }
  nspaces = nspaces + 1
  spaces[nspaces] = Space { full = true, id = active }
  vacate desk active (frame.index active)
  fullscreen = true
  returning = false
  std.ui.again ()
}

-- The empty rail may have gained a window since the last frame.
-- Dialogs use the whole display and must receive ordinary typing,
-- including when a Skyview command opens one during a description.
fn navigation = {
  use std.ui
  if overview () && dialog () then {
    altitude = 0
    dive active false
    return
  }
  if mapping && mapchoice == frame.NONE then mapchoice = rails[mapdesk].choice
  var n = 0
  for i in 0..ui.keyn {
    let k = ui.keyevents[i]
    let step = if k.logical == ui.KEY_UP || k.logical == ui.KEY_LEFT || k.logical == ui.edit.KEY_TAB && k.modifiers & std.scene.MOD_SHIFT != 0 then -1 else 1
    let action = shortcut k.logical k.modifiers
    if (carried != frame.NONE || movingrow >= 0) && action != ToggleMap then continue
    if context != frame.NONE then {
      context = frame.NONE
      if action == ToggleMap && k.logical == ui.KEY_ESC then continue
    }
    if overview () && action == Unbound then continue
    match action {
      OpenSettings => files.home files.SETTINGS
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
-- Keep the manual width. Moving the grip under capture isn't a drag.
fn drag i int, resize bool = {
  use std.ui std.scene
  if ui.sunk != 0 then return
  let key = ui.els[ui.current].key
  ui.els[ui.current].drags = true
  let tile = ref frame.stack[i]
  if ui.pressin.owner == key then {
    anchor = ui.pressin.x
    resizing = resize
    slide = frame.NONE
    let id = tile.id
    tap = active == id
    activate id
    frame.focus id
    if resize && ui.pressin.clicks == 2 then {
      resizing = false
      fitwindow i
    }
  }
  if ui.dragin.owner != key || resize && !resizing then return
  let dx = ui.dragin.x - anchor
  if dx > scene.CLICKNEAR || dx < -scene.CLICKNEAR then tap = false
  if resize then {
    let room = ui.winw - 2 * GAP
    if room <= 240 then return
    let w = width i
    let next = int (ui.clampf (f32 w + dx + 0.5) 240 (f32 room))
    if next == w then return
    fitting = false
    tile.zoomed = false
    tile.width = next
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
  ui.menu 1 (ref showmenu) { w = 224, maxh = ui.winh - GAP, scroll = true, pad = 5, radius = 6, color = look.colors.window, shadow = 14, shadowy = 6, shadowcolor = look.SHADOW } {
    if add then {
      if files.available () && files.freewindow () >= 0 && frame.command 10 "New Browser" then files.separate (files.bywindow frame.FILES)
      if files.available () && frame.command 11 "Find a Program..." then files.home files.FIND
      ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
      frame.commands 2 id
      if data.live then {
        ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
        sign_in.control ()
      }
    } else if frame.isbrowser id then {
      frame.commands 3 id
      ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
      ui.key 31
      ui.box { w = ui.FILL } { frame.commands 1 id }
      ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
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
-- Fading the other titles would invalidate the stationary picture
-- on every frame at the start and end of a drag.
fn caption i int, name str = {
  use std.ui
  let id = frame.stack[i].id
  let selected = active == id
  ui.box { w = ui.FILL, h = GAP, row = true, across = ui.Center, fade = (if transition then 1 else 0), curve = std.scene.EaseOut, duration = 100 } {
    if selected then {
      let close = ui.press 1 { w = BUTTON, h = GAP, along = ui.Center, across = ui.Center, pressed = look.colors.pressed } {
        ui.box { fade = 0.08 } {
          look.sizedicon ui.icons.Cross look.colors.title look.colors.desktop 14
        }
      }
      if close.clicked then frame.close id
    } else ui.rect { w = BUTTON }
    ui.press 2 { w = ui.FILL, h = GAP, along = ui.Center, across = ui.Center } { p =>
      drag i false
      ui.box { w = ui.FILL, maxw = 224 } {
        ui.cutat name (if selected then look.colors.title else look.colors.dimtitle) ui.Center (ui.latin.medium ()) (13 * 64)
        if selected then options id false (p.clicked && tap)
      }
      if p.clicked && !tap && slide != id then reveal = id
    }
    if selected then {
      let expand = ui.press 3 { w = BUTTON, h = GAP, along = ui.Center, across = ui.Center, pressed = look.colors.pressed } {
        ui.rect { w = 10, h = 10, border = 1.5, bordercolor = look.colors.title }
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
  ui.press 9 { w = GAP, h = BUTTON, along = ui.Center, across = ui.Center, pressed = look.colors.pressed } { p =>
    ui.box { fade = (if id == active then 0.08 else 0.76) } {
      look.sizedicon ui.icons.Plus look.colors.title look.colors.desktop ui.icons.SIZE
    }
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
  let animate = id != moving && id != carried && !resizing && !fitting && !transition && !flying () && amount == 0
  let dy = if !transition then f32 0 else if id == active then 0.55 * f32 ui.winh * phase * (1 - phase) else -f32 ui.winh * phase
  let raised = (if moving != frame.NONE then moving else active) == id && amount == 0 && !overview ()
  origin = id
  ui.box { row = true, h = ui.winh } {
    if ui.sunk == 0 then ui.els[ui.current].key = ui.mix (u64 (3000 + id)) frame.stack[i].inc
    ui.rect { w = x }
    ui.box { row = true, w = w + GAP, h = ui.winh, keepgroup = raised, offsetx = dx, offsety = f32 (inset - GAP) + dy, curve = (if animate then std.scene.EaseOut else std.scene.NoCurve), duration = SLIDE } {
      if raised then shellindex = ui.current
      ui.box { w = w, h = full + GAP } {
        if amount == 1 || overview () then ui.rect { h = GAP } else if id <= frame.SHEET then caption i (files.sheetname (frame.SHEET - id)) else caption i (frame.label id)
        let first = ui.count
        let press = ui.pressin.owner
        ui.key 2
        ui.box { w = w, h = h, gap = -h } {
          let radius = if overview () then int (4 / zoom + 0.5) else 4
          if overview () && id != carried then {
            ui.rect { w = w, h = h, radius = radius, shadow = 6 / zoom, shadowy = 4 / zoom, shadowcolor = ui.half 0.25 << 48 }
          } else if amount < 1 && !overview () then {
            ui.rect { w = w, h = h, radius = 4, shadow = 22, shadowy = 18, shadowcolor = ui.half 0.30 << 48 }
            if active == id then ui.rect { w = w, h = h, radius = 4, shadow = 0.5, shadowy = 0.5, spread = 1, blend = std.scene.PlusDarker, shadowcolor = ui.half 0.20 << 48 }
            ui.rect { w = w, h = h, radius = 4, spread = 0.5, blend = std.scene.PlusDarker, shadowcolor = ui.half 0.15 << 48 }
          }
          ui.press 4 { w = w, h = h, clip = true, radius = radius, color = (if frame.isbrowser id then look.colors.browser else look.colors.window) } {
            if raised then bodyindex = ui.current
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
      if !overview () && amount == 0 && moving != id then {
        ui.key (4000 + id)
        ui.box { w = GAP, h = full, offsety = f32 GAP } {
          plus id
          ui.press 5 { w = GAP, h = ui.FILL, along = ui.Center, across = ui.Center } { p =>
            drag i true
            ui.rect { w = 4, h = ui.min 116 (full / 3), radius = 2, color = (if p.held then look.colors.accent else look.colors.grip) }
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
  shellindex = -1
  bodyindex = -1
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
  let amount = if transition then phase else 0
  let lifted = if transition || slide == frame.NONE then active else slide
  let off = if current then scroll else if full then Some (f32 0) else Some rails[r].off
  ui.key (if current == alternate then 2901 else 2900)
  ui.box { overlay = true, w = ui.winw, h = ui.winh, row = true, clip = true, scroll = !full, scrollto = off, offsety = dy, padx = GAP, color = look.colors.desktop } {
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
global flight Zoom
global zoom f32 = 1
global mapdesk int
global mapchoice int = frame.NONE
global carried int = frame.NONE
global movingrow int = -1
global scrolltop f32
global sweeping bool
global seek bool
global context int = frame.NONE
global menux f32
global menuy f32
global holdkey u64
global holdstart MonoTime

const HOLD Duration = 500ms

fn deadline other opt MonoTime -> opt MonoTime = {
  if std.ui.inflight then return other
  var end = other
  if let t = settings.tick then {
    if let earlier = end then { if t < earlier then end = Some t } else end = Some t
  }
  if !mapping || holdkey == 0 then return end
  let hold = holdstart + HOLD
  if let t = end then { if t < hold then return end }
  Some hold
}

global fromx f32
global fromy f32
global gripx f32
global gripy f32
global hiddenleft f32
global dragx f32
global dragy f32

fn overview -> bool = mapping || altitude > 0
fn flying -> bool = if mapping then altitude < 1 else altitude > 0

fn climb = {
  if dialog () || moving != frame.NONE || resizing || transition then return
  fitting = false
  for i in 0..rails.len { rails[i].choice = rails[i].last }
  stopslide ()
  seek = true
  mapping = true
  mapchoice = active
  mapdesk = desk
  flight = Zoom { monotime (), altitude }
  std.ui.letgo ()
  std.ui.again ()
}

-- Browse without changing focus or the viewport. Remember the last
-- rail tile while visiting fullscreen spaces, even if it isn't active.
fn browse horizontal bool, step int = {
  seek = true
  let n = expanded mapchoice
  if horizontal then {
    if n >= 0 then return
    let i = neighbor mapdesk (frame.index mapchoice) step
    if i < 0 then return
    mapchoice = frame.stack[i].id
    rails[mapdesk].choice = mapchoice
  } else {
    let next = (if n < 0 then railindex mapdesk else n) + step
    if next < 0 || next > nspaces then return
    let dest = spaces[next]
    mapdesk = if dest.full then owner dest.id else dest.id
    mapchoice = if dest.full then dest.id else rails[mapdesk].choice
  }
}

fn showtile r int, id int = {
  use std.ui
  let i = frame.index id
  var off = rails[r].off
  if i >= 0 then off = -ui.shown (f32 (before r i ui.winw)) (f32 (width i + 2 * GAP)) (-off) (f32 ui.winw)
  rails[r].off = ui.clampf off 0 (limit r)
}

fn dive id int, confirm bool = {
  if !mapping || id != frame.NONE && frame.index id < 0 then return
  carried = frame.NONE
  movingrow = -1
  context = frame.NONE
  holdkey = 0
  mapping = false
  mapchoice = id
  visit id (if confirm && id == frame.NONE then mapdesk else owner id)
  stopslide ()
  if confirm && !fullscreen then showtile desk id
  reveal = frame.NONE
  parked = Some rails[desk].off
  flight = Zoom { monotime (), altitude }
  if altitude == 0 then frame.focus active
  std.ui.again ()
}

-- Skyview uses the same coordinate system as the live tiles. Keep
-- separate scroll offsets here so Escape need not reconstruct the desktop.
type Map = rec
  top f32,
  step f32,
  left f32,
  gap int,
  wide int,
  tall int,
  button f32,
  fade f32

type Gap = rec
  full bool,
  create bool,
  rail int,
  rank int,
  x int

fn preview full bool -> int = if full then std.ui.winh else std.ui.winh - 2 * GAP
fn line m Map, n int -> f32 = m.top + f32 n * m.step
fn start r int, m Map -> f32 = m.left - rails[r].sky * m.fade - rails[r].off * (1 - m.fade)

fn span r int, gap int -> int = {
  var x = 0
  for i in 0..frame.count { if onrail i r then x = x + width i + gap }
  x
}

fn selection -> int = {
  let n = expanded mapchoice
  if n < 0 then railindex mapdesk else n
}

-- In Skyview the edges are measured on screen and the offsets in
-- unscaled space. A held space only pans vertically.
fn edgepan pos f32, lo f32, hi f32 -> f32 = {
  let margin = 48 / zoom
  let speed = std.ui.clampf ((pos - hi + margin) / margin) 0 1 - std.ui.clampf ((lo + margin - pos) / margin) 0 1
  speed * 860 * elapsed / zoom
}

-- Rail previews omit the two strips of desktop chrome. Reserve the
-- full height for every row when a fullscreen preview needs it.
fn layout -> Map = {
  use std.ui std.paint
  let t = altitude
  let w = f32 ui.winw
  let h = f32 ui.winh
  let count = ui.min 4 (nspaces + 1)
  let margin = f32 (ui.min 259 (ui.winw / 5))
  let gutter = if count <= 2 then f32 24 else f32 16
  var body = f32 (ui.max 1 (ui.winh - 2 * GAP))
  for i in 0..nspaces + 1 { if spaces[i].full then body = h }
  let fit = paint.low ((h - 52) / f32 count - gutter) (h * 0.422)
  let target = ui.clampf (paint.low (fit / body) ((w - margin - 16) / w)) 0.05 1
  zoom = 1 - (1 - target) * t
  let step = h + (body - h + gutter / zoom) * t
  let top = 24 / zoom
  let tall = int (h / zoom)
  let wide = int (w / zoom)
  let left = margin * t / zoom
  let gap = int (f32 GAP * (1 - t) + t * gutter / zoom + 0.5)
  let last = f32 (nspaces + 1) * step
  let bottom = if nspaces < 4 then f32 0 else paint.high 0 (top + last + 32 / zoom - f32 tall)
  if mapping && !flying () then {
    if seek then {
      let n = selection ()
      scrolltop = if n == nspaces then bottom else -ui.shown (f32 n * step) step (-scrolltop) (f32 tall - top)
      if expanded mapchoice < 0 && mapchoice != frame.NONE then {
        var pos = 0
        for i in 0..frame.count {
          if !onrail i mapdesk then continue
          if frame.stack[i].id == mapchoice then {
            rails[mapdesk].sky = -ui.shown (f32 pos) (f32 (width i + gap)) (-rails[mapdesk].sky) (f32 wide - left)
            break
          }
          pos = pos + width i + gap
        }
      }
      seek = false
    }
    let pan = !panning && ui.held != 0 && (movingrow >= 0 || carried != frame.NONE)
    let dy = if pan then edgepan dragy 0 (f32 tall) else 0
    let next = ui.clampf (scrolltop + dy) 0 bottom
    if dy != 0 && next != scrolltop then panning = true
    scrolltop = next
    for i in 0..nspaces + 1 {
      if spaces[i].full then continue
      let r = spaces[i].id
      let y = top + f32 i * step - scrolltop
      let dx = if pan && movingrow < 0 && dragy >= y && dragy < y + body then edgepan dragx left (f32 wide) else 0
      let x = ui.clampf (rails[r].sky + dx) 0 (paint.high 0 (f32 (span r gap - wide) + left))
      if dx != 0 && x != rails[r].sky then panning = true
      rails[r].sky = x
    }
  }
  let y = (top - scrolltop) * t - f32 (spaceof active) * h * (1 - t)
  Map { top = y, step = step, left = left, gap = gap, wide = wide, tall = tall, button = y + last, fade = t }
}

-- Pointer and wheel coordinates come from the frame that was hit,
-- including its zoom. Never scroll a client underneath Skyview.
fn mapinput event sys.desktop.Pick = {
  if !mapping || flying () || movingrow >= 0 || carried != frame.NONE then return
  let m = layout ()
  std.ui.again ()
  context = frame.NONE
  holdkey = 0
  if event.kind == sys.desktop.SkyVertical then {
    scrolltop = scrolltop - event.delta
    return
  }
  if event.y < m.top then return
  let n = int ((event.y - m.top) / m.step)
  if n > nspaces || event.y >= line m n + f32 (preview spaces[n].full) then return
  let space = spaces[n]
  if event.kind == sys.desktop.SkyHorizontal then {
    if !space.full then rails[space.id].sky = rails[space.id].sky - event.delta
    return
  }
  if event.x < m.left then return
  if space.full then {
    if event.x < m.left + f32 std.ui.winw then menu space.id event.x event.y
  } else {
    var x = start space.id m
    for i in 0..frame.count {
      if !onrail i space.id then continue
      if event.x >= x && event.x < x + f32 (width i) then return menu frame.stack[i].id event.x event.y
      x = x + f32 (width i + m.gap)
    }
  }
}

fn menu id int, x f32, y f32 = {
  context = id
  mapdesk = owner id
  mapchoice = id
  if expanded id < 0 then rails[mapdesk].choice = id
  menux = x
  menuy = y
  holdkey = 0
  std.ui.again ()
}

-- The original hit layer stays put during the drag. A space is
-- captured by its numbered label, a single window by its picture.
fn destination id int, r int, n int, x f32, y f32, w int, h int, hidden f32 = {
  use std.ui
  let label = n >= 0
  let captured = if label then movingrow == n else id != frame.NONE && carried == id
  ui.key (if label then 13000 + n else if id == frame.NONE then 10000 + r else 6000 + id)
  ui.box { overlay = true, offsetx = (if captured then fromx else x), offsety = (if captured then fromy else y) } {
    let edge = if !label && movingrow < 0 && carried == frame.NONE && mapchoice == id && mapdesk == r then look.colors.highlight else 0
    ui.press 1 { w = w, h = h, radius = int (4 / zoom + 0.5), border = 3 / zoom, bordercolor = edge } { hit =>
      if !mapping || ui.sunk != 0 || context != frame.NONE then return
      let key = ui.els[ui.current].key
      ui.els[ui.current].drags = label || id != frame.NONE
      if ui.pressin.owner == key then {
        gripx = ui.pressin.x
        gripy = ui.pressin.y
        hiddenleft = hidden
        fromx = x
        fromy = y
        holdstart = monotime ()
        holdkey = if label || id == frame.NONE then 0 else key
      }
      if ui.dragin.owner == key && !flying () then {
        let dx = (ui.dragin.x - gripx) * zoom
        let dy = (ui.dragin.y - gripy) * zoom
        if movingrow >= 0 || carried != frame.NONE || dx * dx + dy * dy > std.scene.CLICKNEAR * std.scene.CLICKNEAR then {
          holdkey = 0
          if label then movingrow = n else carried = id
          dragx = fromx + ui.dragin.x
          dragy = fromy + ui.dragin.y
          ui.again ()
        }
      }
      if holdkey == key && hit.held && monotime () - holdstart >= HOLD then return menu id (x + gripx) (y + gripy)
      if hit.clicked && carried == frame.NONE && movingrow < 0 then {
        mapdesk = r
        dive id true
      }
    }
  }
}

-- Rank counts the surviving rows before the proposed insertion,
-- including row zero. A fullscreen space can be above every rail.
fn gap m Map -> Gap = {
  if movingrow < 0 && dragy >= m.button && dragy < m.button + 24 / zoom && dragx >= m.left && dragx < m.left + 40 / zoom && canadd () then return Gap { create = true }
  var slot = Gap { full = true }
  for n in 0..nspaces + 1 {
    let space = spaces[n]
    let y = line m n
    if movingrow < 0 && !space.full && dragy >= y && dragy < y + f32 (preview false) then {
      let r = space.id
      let x = start r m
      slot = Gap { rail = r }
      var pos = 0
      for i in 0..frame.count {
        if !onrail i r then continue
        let w = width i
        if dragx < x + f32 pos + f32 w / 2 then break
        pos = pos + w + m.gap
        if frame.stack[i].id == carried then continue
        slot.x = slot.x + w + m.gap
        slot.rank = slot.rank + 1
      }
      return slot
    }
    if n != movingrow && dragy >= y + f32 (preview space.full) / 2 && (!space.full || space.id != carried) then slot.rank = slot.rank + 1
  }
  slot
}

fn moveplace rank int = {
  let space = spaces[movingrow]
  var i = movingrow
  movingrow = -1
  while i != rank {
    let next = if i < rank then i + 1 else i - 1
    spaces[i] = spaces[next]
    i = next
  }
  spaces[i] = space
  mapdesk = if space.full then owner space.id else space.id
  mapchoice = if space.full then space.id else rails[space.id].choice
  seek = true
  std.ui.again ()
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
    seek = true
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
    while j > slot.rank {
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
  seek = true
  mapchoice = id
  slide = frame.NONE
  std.ui.again ()
}

-- Draw the live contents once. The names and the hit layer use the
-- same rail order but stay independent of window widths and scrolling.
fn name id int -> buffer 64 byte = {
  if id <= frame.SHEET then return look.words (files.sheetname (frame.SHEET - id))
  frame.label id
}

-- Figma trims Inter to its caps. The 24dp numeral and a list start
-- at the tile top. A single title starts 8dp lower.
fn legend n int, m Map = {
  use std.ui
  let space = spaces[n]
  let size = int (33 / zoom + 0.5)
  let number = look.num "" (n + 1)
  ui.box { offsety = 12 / zoom - f32 (size / 2), w = int (58 / zoom + 0.5), h = ui.winh, across = ui.Center } {
    ui.label number look.colors.skytext size false
  }
  let first = if space.full then -1 else neighbor space.id (-1) 1
  let single = first < 0 || neighbor space.id first 1 < 0
  let height = int (16 / zoom + 0.5)
  let label = 57 / zoom
  let top = (if single then f32 13 else f32 5) / zoom - f32 (height / 2)
  ui.box { offsetx = label, offsety = top, w = ui.max 1 (int (m.left - label - 10 / zoom)), h = ui.winh, clip = true } {
    var i = first
    loop {
      let title = if space.full then name space.id else if i < 0 then look.words "Empty rail" else name frame.stack[i].id
      ui.box { w = ui.FILL, h = height, along = ui.Center } {
        ui.cutat title look.colors.skytext ui.Start (ui.latin.medium ()) (int (832 / zoom + 0.5))
      }
      if single then break
      i = neighbor space.id i 1
      if i < 0 then break
    }
  }
}

-- Only a scrolled rail needs a clip at the names. Leave room
-- above and below its windows for their shadows.
fn rowview n int, y f32, m Map, lifted int, slot Gap = {
  use std.ui
  let space = spaces[n]
  let r = space.id
  let moving = n == movingrow
  let height = preview space.full
  let curve = if !moving && (movingrow >= 0 || expanded carried >= 0) then std.scene.EaseOut else std.scene.NoCurve
  ui.key (if space.full then 8000 + r else 50000 + r)
  ui.box { overlay = true, w = m.wide, h = ui.winh, gap = -ui.winh, offsety = y, curve = curve, duration = SLIDE, fade = (if moving then 0.1 else 0) } {
    if moving then ui.rect { w = m.wide, h = ui.winh, color = look.colors.skyrow, radius = int (6 / zoom) }
    if !flying () then legend n m
    let left = int m.left
    let clipped = !space.full && start r m < m.left
    let bleed = if clipped then int (24 / zoom) else 0
    ui.box { offsetx = m.left, offsety = -f32 bleed, w = m.wide - left, h = ui.winh + 2 * bleed, clip = clipped } {
      if space.full then {
        ui.box { w = ui.winw, h = ui.winh, padx = GAP } { tile (frame.index r) 0 1 }
      } else if rails[r].last == frame.NONE then {
        ui.rect { w = ui.winw, h = height, color = look.colors.skyfill, radius = int (4 / zoom) }
      } else {
        let shift = start r m - m.left + f32 GAP * (1 - m.fade)
        let inset = f32 GAP * (1 - m.fade)
        ui.box { offsetx = shift, offsety = inset - f32 GAP + f32 bleed, w = ui.winw, h = ui.winh, gap = -ui.winh } {
          var pos = 0
          var rank = 0
          for i in 0..frame.count {
            if !onrail i r || i == lifted then continue
            if lifted >= 0 && onrail lifted r && !slot.full && !slot.create && slot.rail == r && rank == slot.rank then pos = pos + width lifted + m.gap
            tile i pos 0
            pos = pos + width i + m.gap
            rank = rank + 1
          }
        }
      }
    }
  }
}

fn targets n int, m Map -> bool = {
  use std.ui
  let space = spaces[n]
  let y = line m n
  let r = if space.full then owner space.id else space.id
  let id = if space.full then space.id else rails[r].choice
  let height = preview space.full
  destination id r n 0 y (int m.left) height 0
  if space.full || id == frame.NONE then {
    var closing = false
    destination id r (-1) m.left y ui.winw height 0
    if !space.full && r != 0 && empty r then {
      ui.key (11000 + r)
      let size = ui.min ui.winh (int (32 / zoom))
      ui.box { overlay = true, offsetx = m.left + f32 (ui.winw - size), offsety = y } {
        let close = ui.press 1 { w = size, h = size, along = ui.Center, across = ui.Center, pressed = look.colors.skypressed } {
          look.sizedicon ui.icons.Cross look.colors.skytext look.colors.sky (size / 2)
        }
        closing = close.clicked
      }
    }
    return closing
  }
  var x = start r m
  for i in 0..frame.count {
    if !onrail i r then continue
    let w = width i
    let left = std.paint.high m.left x
    let right = x + f32 w
    if right > left && left < f32 m.wide || carried == frame.stack[i].id then destination frame.stack[i].id r (-1) left y (ui.max 1 (int (right - left))) height (left - x)
    x = right + f32 m.gap
  }
  false
}

fn contextitem k int, icon std.ui.icons.Icon, text str -> bool = {
  use std.ui
  let hit = ui.press k { row = true, w = ui.FILL, h = int (26 / zoom), padx = int (10 / zoom), gap = int (6 / zoom), across = ui.Center, hover = look.colors.hover, pressed = look.colors.outline } {
    look.sizedicon icon look.colors.text look.colors.window (int (16 / zoom))
    ui.label text look.colors.text (int (13 / zoom + 0.5)) false
  }
  hit.clicked
}

fn actions m Map = {
  use std.ui
  let id = context
  let full = expanded id >= 0
  let w = int (196 / zoom)
  let h = int ((if canadd () then f32 112 else f32 86) / zoom)
  let x = ui.clampf menux 0 (f32 (ui.max 0 (m.wide - w)))
  let y = ui.clampf menuy 0 (f32 (ui.max 0 (m.tall - h)))
  ui.key 60001
  ui.box { overlay = true } {
    let away = ui.press 1 { w = m.wide, h = m.tall } { }
    if away.clicked then context = frame.NONE
  }
  ui.key 60002
  ui.box { overlay = true, offsetx = x, offsety = y } {
    ui.box { w = w, h = h, pady = int (4 / zoom), radius = int (5 / zoom), color = look.colors.chrome, shadow = 14 / zoom, shadowy = 4 / zoom, shadowcolor = look.SHADOW } {
      if contextitem 1 ui.icons.Window "Activate" then dive id true
      if contextitem 2 ui.icons.Cross "Close" then {
        context = frame.NONE
        frame.close id
      }
      if contextitem 3 ui.icons.Square (if full then "Return to Rail" else "Move to New Space") then {
        context = frame.NONE
        carried = id
        let r = owner id
        var rank = 0
        for i in 0..frame.index id { if onrail i r then rank = rank + 1 }
        place { full = !full, rail = r, rank = (if full then rank else spaceof id + 1) }
      }
      if canadd () && contextitem 4 ui.icons.Plus "Move to New Rail" then {
        context = frame.NONE
        carried = id
        place { create = true }
      }
    }
  }
  if context == frame.NONE then ui.again ()
}

fn dp units int -> int = int (f32 units / zoom + 0.5)

-- Keep the clock in display units as the map zooms. The passive
-- badge absorbs presses so they cannot activate the space behind it.
-- Reserve 160 dp for the widest dates after padding, mark and gap.
fn clock m Map = {
  use std.ui
  let pad = dp (ui.min 20 (ui.winw / 24))
  let width = ui.min (m.wide - 2 * pad) (dp (ui.max 96 (ui.min 219 (ui.winw / 5 - 28))))
  let height = ui.min (dp 36) (m.tall - 2 * pad)
  ui.key 61001
  ui.box { overlay = true, offsetx = f32 pad, offsety = f32 (m.tall - pad - height), fade = 1 - m.fade } {
    ui.press 1 { row = true, w = width, h = height, padx = dp 8, gap = dp 8, across = ui.Center, clip = true, radius = dp 12, color = look.colors.clock, border = 0.5 / zoom, bordercolor = look.colors.window } { _ =>
      look.sizedicon ui.icons.Garden look.colors.text look.colors.window (dp 20)
      ui.cutat (settings.now (width < dp 204)) look.colors.text ui.Start (ui.latin.medium ()) (dp (16 * 64))
    }
  }
}

-- Pan vertically between windows, leaving the previews themselves
-- available for rearranging with the same primary pointer.
fn atlas = {
  use std.ui
  let m = layout ()
  let lifted = frame.index carried
  let full = expanded carried >= 0
  var slot = Gap { }
  if lifted >= 0 || movingrow >= 0 then slot = gap m
  ui.key 5000
  ui.box { overlay = true } { ui.rect { w = m.wide + 1, h = m.tall + 1, color = look.colors.sky } }
  var row = 0
  for n in 0..nspaces + 1 {
    let space = spaces[n]
    if n == movingrow || space.full && space.id == carried then {
      if !slot.full then row = row + 1
      continue
    }
    if (movingrow >= 0 || full) && slot.full && row == slot.rank then row = row + 1
    rowview n (line m row) m lifted slot
    row = row + 1
  }
  if movingrow >= 0 then rowview movingrow (dragy - gripy) m lifted slot
  if lifted >= 0 then {
    let compact = full && !slot.full
    let big = full && !compact
    let tw = if big then ui.winw else width lifted
    let th = preview big
    let px = dragx - (if compact then gripx * f32 tw / f32 ui.winw else gripx + hiddenleft)
    let py = dragy - (if compact then gripy * f32 th / f32 ui.winh else gripy)
    let radius = int (4 / zoom)
    ui.key 5004
    ui.box { overlay = true, offsetx = px, offsety = py, fade = 0.14 } {
      ui.box { w = tw, h = th, clip = true, radius = radius, shadow = 16 / zoom, shadowy = 6 / zoom, shadowcolor = ui.half 0.38 << 48 } {
        ui.box { offsetx = (if big then f32 GAP else 0), offsety = (if big then f32 0 else -f32 GAP) } {
          tile lifted 0 (if big then 1 else 0)
        }
      }
    }
    ui.key 5005
    ui.box { overlay = true, offsetx = px, offsety = py } {
      ui.rect { w = tw, h = th, radius = radius, border = 3 / zoom, bordercolor = look.colors.highlight }
    }
  }
  let bar = ui.max 1 (int (3 / zoom))
  if slot.full && !full && lifted >= 0 || movingrow >= 0 then {
    let top = if movingrow >= 0 && slot.rank > movingrow then slot.rank + 1 else slot.rank
    let y = ui.clampf (line m top - f32 (m.gap + bar) / 2) 0 (f32 (m.tall - bar))
    ui.key 5006
    ui.box { overlay = true, offsetx = m.left, offsety = y } {
      ui.rect { w = ui.winw, h = bar, radius = bar / 2, color = look.colors.highlight }
    }
  } else if lifted >= 0 && !slot.full && !slot.create && (full || slot.rail != frame.stack[lifted].rail) then {
    let x = std.paint.high m.left (start slot.rail m + f32 slot.x - f32 m.gap / 2)
    ui.key 5007
    ui.box { overlay = true, offsetx = x, offsety = line m (railindex slot.rail) } {
      ui.rect { w = bar, h = preview false, radius = bar / 2, color = look.colors.highlight }
    }
  }
  ui.key 5002
  ui.box { overlay = true } {
    ui.press 1 { w = m.wide, h = m.tall } { back =>
      if ui.sunk != 0 || !mapping || flying () then return
      let key = ui.els[ui.current].key
      ui.els[ui.current].drags = true
      if ui.pressin.owner == key then {
        sweeping = false
        gripy = ui.pressin.y
        fromy = scrolltop
      }
      if ui.dragin.owner == key then {
        let delta = gripy - ui.dragin.y
        if sweeping || delta * zoom > std.scene.CLICKNEAR || delta * zoom < -std.scene.CLICKNEAR then {
          sweeping = true
          scrolltop = fromy + delta
          ui.again ()
        }
      }
      if back.clicked && !sweeping then dive active false
    }
  }
  if !flying () && mapping then {
    var closing = -1
    for n in 0..nspaces + 1 { if targets n m then closing = spaces[n].id }
    if closing >= 0 then discard closing
    if canadd () then {
      ui.key 5008
      ui.box { overlay = true, offsetx = m.left, offsety = m.button } {
        let add = ui.press 1 { w = int (40 / zoom), h = int (24 / zoom), radius = int (4 / zoom), along = ui.Center, across = ui.Center, color = (if slot.create then look.colors.highlight else look.colors.skyfill), pressed = look.colors.skypressed } {
          look.sizedicon ui.icons.Plus look.colors.skytext look.colors.sky (int (16 / zoom))
        }
        if add.clicked then { let _ = addrail () }
      }
    }
  }
  if mapping then clock m
  if context != frame.NONE then actions m
  if ui.held == 0 then {
    holdkey = 0
    if movingrow >= 0 then moveplace (gap m).rank else if carried != frame.NONE then place (gap m)
  }
}

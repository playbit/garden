-- Width belongs to the tile. The scroll box owns the local viewport.
const BUTTON int = frame.BAR

const GAP int = BUTTON + 8
const BACKGROUND u64 = 0x3C003A1639E7399C
const INK u64 = 0x3C002C442B9E2A2A

global active int = frame.NONE
global fullscreen bool
global spaces arr frame.WINDOWS int
global nspaces int
global railactive int = frame.NONE
global returning bool
global outgoing int = frame.NONE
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

-- Space zero is the desktop. The map orders the fullscreen spaces below it.
-- Keep their windows in the document so each has a slot to return to.
fn spaceof id int -> int = {
  for i in 0..nspaces { if spaces[i] == id then return i + 1 }
  0
}

fn stopslide = {
  direction = 0
  tracking = false
  band = std.scene.elastic.Band { }
}

fn forget id int = {
  let n = spaceof id
  if n == 0 then return
  if id == outgoing || id == active then stopslide ()
  for i in n..nspaces { spaces[i - 1] = spaces[i] }
  nspaces = nspaces - 1
}

fn neighbor i int, step int -> int = {
  var j = i + step
  while j >= 0 && j < frame.count {
    if spaceof frame.stack[j].id == 0 then return j
    j = j + step
  }
  -1
}

fn nearest i int -> int = {
  var j = neighbor (i - 1) 1
  if j < 0 then j = neighbor i (-1)
  if j < 0 then frame.NONE else frame.stack[j].id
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
fn activate id int = {
  if active == id then return
  let old = spaceof active
  let next = spaceof id
  if old != next && !transition && !dialog () then {
    let dest = if next == 0 then frame.NONE else id
    let step = if next > old then 1 else -1
    offset = if direction != 0 && outgoing == dest then offset - f32 direction else f32 step
    outgoing = if old == 0 then frame.NONE else active
    direction = step
    alternate = !alternate
    settle 0
  } else stopslide ()
  active = id
  slide = frame.NONE
  moving = frame.NONE
  transition = false
  fullscreen = next > 0
  phase = if fullscreen then 1 else 0
  returning = fullscreen
  if !fullscreen then railactive = id
  if !dialog () then std.ui.letgo ()
  std.ui.again ()
}

-- A client arriving in the map can populate the empty rail, but the
-- window Escape returns to stays put for as long as it exists.
fn choose id int = {
  if mapping && frame.index active >= 0 then {
    if railactive == frame.NONE && spaceof id == 0 then railactive = id
    return
  }
  activate id
  if !fullscreen then reveal = id
  if !dialog () then frame.focus id
}

fn removed id int, i int = {
  if carried == id then carried = frame.NONE
  forget id
  if railactive == id then railactive = nearest i
  if active == id then choose railactive
  if maprail == id then maprail = railactive
  if mapchoice == id then mapchoice = active
}

fn switchspace step int = {
  if dialog () || moving != frame.NONE || resizing then return
  let n = spaceof active + step
  if n < 0 || n > nspaces then return
  let id = if n == 0 then railactive else spaces[n - 1]
  activate id
  frame.focus id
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
  outgoing = if other == 0 then frame.NONE else spaces[other - 1]
  if !tracking && direction != 0 then {
    let velocity = if event.kind == desktop.Lift then event.speed / height else 0
    let distance = f32 direction * offset
    if event.kind == desktop.Lift && distance >= 0.03 && distance + f32 direction * velocity * 0.18 >= 0.5 then switchspace (-direction)
    settle velocity
  }
  ui.again ()
}

fn insert tile frame.Window = {
  let id = tile.id
  var i = frame.index after
  if id <= frame.SHEET then {
    i = frame.index files.requester
    if trial.owns (frame.SHEET - id) then {
      let source = files.attached trial.origin.id
      if source >= 0 then i = frame.index (frame.SHEET - source)
    }
  }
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
  var next = neighbor j step
  while next >= 0 {
    let distance = width next + GAP
    if (heldx - f32 x) * f32 step <= f32 distance / 2 then break
    let tile = frame.stack[j]
    frame.stack[j] = frame.stack[next]
    frame.stack[next] = tile
    x = x + step * distance
    j = next
    next = neighbor j step
  }
  if std.ui.held == 0 then {
    dropping = true
    moving = frame.NONE
  }
}

-- A fullscreen window occupies its original slot during the zoom.
fn visible i int -> bool = transition && frame.stack[i].id == active || spaceof frame.stack[i].id == 0

-- Positions are relative to the start of the padded scroll content.
fn left i int -> int = {
  var x = 0
  for j in 0..i { if visible j then x = x + width j + GAP }
  x
}

fn extent -> int = left frame.count + std.ui.winw / 4
fn limit -> f32 = f32 (std.ui.max 0 (extent () + 2 * GAP - std.ui.winw))

fn viewport -> f32 = {
  use std.ui
  if let offset = scroll then return offset
  let id = ui.find (ui.mix scrollkey 2)
  if id == 0 then return 0
  let off = -ui.sent[int id].n.scrollx
  if fullscreen && !transition then off else ui.clampf off 0 (limit ())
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
  let next = ui.clampf (off + vx * 1400 * elapsed) 0 (limit ())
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
    if !visible i then continue
    if x < f32 left then return true
    left = left + width i
    if x < f32 left then return false
    left = left + GAP
  }
  true
}

-- Match the same logical keys at the display and in the rail, including
-- when an embedded client or a text field owns the rest of the keyboard.
type Shortcut = enum#u32 Unbound#0 | Step#1 | Close#2 | Fullscreen#3 | Space#4 | Map#5 | Browse#6 | Dive#7

fn shortcut logical u32, mods u32 -> Shortcut = {
  use std.scene std.ui
  if logical == 32 && mods == scene.MOD_ALT && scene.host.own >= 0 || logical == ui.KEY_ESC && mapping then return Map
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
    if mods == scene.MOD_CTRL || mods == scene.MOD_CTRL | scene.MOD_ALT then return Space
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
  forget active
  railactive = active
  showmenu = false
  transition = true
  sampled = monotime ()
  std.ui.again ()
}

-- A background app may relinquish its own space without changing
-- the one the user is looking at.
fn restore id int = {
  if spaceof id == 0 then return
  if id == active then return leave ()
  forget id
  if railactive == frame.NONE then {
    railactive = id
    if !fullscreen then choose id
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
  spaces[nspaces] = active
  nspaces = nspaces + 1
  railactive = nearest (frame.index active)
  fullscreen = true
  returning = false
  std.ui.again ()
}

-- The empty rail may have gained a window since the last frame.
fn navigation = {
  use std.ui
  if mapping && maprail == frame.NONE then {
    maprail = railactive
    if mapchoice == frame.NONE then mapchoice = maprail
  }
  var n = 0
  for i in 0..ui.keyn {
    let k = ui.keyevents[i]
    let step = if k.logical == ui.KEY_UP || k.logical == ui.KEY_LEFT || k.logical == ui.edit.KEY_TAB && k.modifiers & std.scene.MOD_SHIFT != 0 then -1 else 1
    let action = shortcut k.logical k.modifiers
    if carried != frame.NONE && action != Map then continue
    if overview () && action == Unbound then continue
    match action {
      Map => if mapping then dive active false else climb ()
      Browse => browse (k.logical == ui.KEY_LEFT || k.logical == ui.KEY_RIGHT) step
      Dive => dive mapchoice true
      Space => switchspace step
      Step => {
        if fullscreen || transition then continue
        var j = neighbor (frame.index active) step
        if j < 0 && k.logical == ui.edit.KEY_TAB then j = neighbor (if step > 0 then -1 else frame.count) step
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
    ui.box { row = true, w = w + GAP, h = ui.winh, keepgroup = moving == id, offsetx = dx, offsety = f32 (inset - GAP) + dy, curve = (if animate then std.scene.EaseOut else std.scene.NoCurve), duration = SLIDE } {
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
      if reveal == frame.NONE || reveal != active || transition then scroll = Some (ui.clampf off 0 (limit ()))
      parked = None
    }
  } else if full then parked = Some (viewport ())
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
  page true (if full then active else frame.NONE) dy
  if !transition || fullscreen then reveal = frame.NONE
}

-- Two live, independently clipped pages slide together. The outgoing
-- page keeps its key until it has left the screen, even on reversal.
-- Paint the active surface above the soft shadows of its neighbors.
fn page current bool, window int, dy f32 = {
  use std.ui
  let full = window != frame.NONE
  let amount = if transition then phase * phase * (3 - 2 * phase) else 0
  let lifted = if transition || slide == frame.NONE then active else slide
  let off = if current then scroll else parked
  ui.key (if current == alternate then 2901 else 2900)
  ui.box { overlay = true, w = ui.winw, h = ui.winh, row = true, clip = true, scroll = !full, scrollto = off, offsety = dy, padx = GAP, color = BACKGROUND } {
    if current then scrollkey = ui.els[ui.current].key
    if !full && frame.count == nspaces && !transition then plus frame.NONE else ui.box { w = (if full then ui.winw else extent ()), h = ui.winh, gap = -ui.winh } {
      if full then tile (frame.index window) 0 1 else {
        var x = 0
        var front = -1
        var pos = 0
        for i in 0..frame.count {
          if !visible i then continue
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
global mapoff f32
global mapchoice int = frame.NONE
global maprail int = frame.NONE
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
  if altitude == 0 then mapoff = if let off = parked then off else viewport ()
  stopslide ()
  mapping = true
  mapchoice = active
  maprail = railactive
  sampled = monotime ()
  std.ui.letgo ()
  std.ui.again ()
}

-- Browse without changing focus or the viewport. Remember the last
-- rail tile while visiting fullscreen spaces, even if it isn't active.
fn browse horizontal bool, step int = {
  let n = spaceof mapchoice
  if horizontal then {
    if n != 0 then return
    let i = neighbor (frame.index mapchoice) step
    if i < 0 then return
    mapchoice = frame.stack[i].id
    maprail = mapchoice
  } else {
    let next = n + step
    if next < 0 || next > nspaces then return
    mapchoice = if next == 0 then maprail else spaces[next - 1]
  }
}

fn dive id int, confirm bool = {
  use std.ui
  if !mapping then return
  let i = frame.index id
  if i < 0 && id != frame.NONE then return
  carried = frame.NONE
  mapping = false
  mapchoice = id
  activate id
  stopslide ()
  if confirm && !fullscreen && i >= 0 then mapoff = -ui.shown (f32 (left i)) (f32 (width i + 2 * GAP)) (-mapoff) (f32 ui.winw)
  mapoff = ui.clampf mapoff 0 (limit ())
  reveal = frame.NONE
  parked = Some mapoff
  sampled = monotime ()
  if altitude == 0 then frame.focus active
  ui.again ()
}

-- A single hit layer over the live clients keeps a map click out of
-- their content. Keyboard input is reserved until the dive ends.
-- Use ordered drag samples from this fixed hit target. The display
-- pointer can already have moved past the release by the next frame.
fn destination id int, x f32, y f32, w int, h int, radius int = {
  use std.ui
  ui.key (6000 + id)
  ui.box { overlay = true, offsetx = x, offsety = y } {
    let edge = if carried == frame.NONE && mapchoice == id then HIGHLIGHT else 0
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
      if hit.clicked && carried == frame.NONE then dive id true
    }
  }
}

-- Locate the gap in the original layout. Windows can slide aside
-- without moving their own thresholds under a stationary pointer.
type Gap = rec full bool, rank int, x int

fn gap x f32, y f32, step f32 -> Gap = {
  var slot = Gap { full = dragy >= y + f32 std.ui.winh }
  if slot.full then {
    for i in 0..nspaces {
      if dragy < y + f32 (i + 1) * step + f32 std.ui.winh / 2 then break
      if spaces[i] != carried then slot.rank = slot.rank + 1
    }
  } else {
    var pos = GAP
    for i in 0..frame.count {
      if !visible i then continue
      let w = width i
      if dragx < x + f32 pos + f32 w / 2 then break
      pos = pos + w + GAP
      if frame.stack[i].id == carried then continue
      slot.x = slot.x + w + GAP
      slot.rank = slot.rank + 1
    }
  }
  slot
}

-- Commit once on release. Fullscreen windows keep their document
-- slot until explicitly placed back on the rail.
fn place slot Gap = {
  use std.ui
  let id = carried
  carried = frame.NONE
  let i = frame.index id
  if i < 0 then return
  forget id
  if slot.full then {
    var j = nspaces
    while j > slot.rank {
      spaces[j] = spaces[j - 1]
      j = j - 1
    }
    spaces[j] = id
    nspaces = nspaces + 1
    if railactive == id then railactive = nearest i
    if maprail == id then maprail = railactive
  } else {
    var rank = 0
    for j in 0..i { if visible j then rank = rank + 1 }
    var j = i
    while rank != slot.rank {
      let step = if rank < slot.rank then 1 else -1
      let next = neighbor j step
      if next < 0 then break
      let tile = frame.stack[j]
      frame.stack[j] = frame.stack[next]
      frame.stack[next] = tile
      rank = rank + step
      j = next
    }
    if railactive == frame.NONE || active == id then railactive = id
    if active == frame.NONE then active = id
    maprail = id
  }
  if active == id then {
    fullscreen = slot.full
    phase = if fullscreen then 1 else 0
    returning = fullscreen
  }
  let a = frame.index railactive
  if a >= 0 then mapoff = -ui.shown (f32 (left a)) (f32 (width a + 2 * GAP)) (-mapoff) (f32 ui.winw)
  mapoff = ui.clampf mapoff 0 (limit ())
  parked = if fullscreen then Some mapoff else None
  mapchoice = id
  slide = frame.NONE
  ui.again ()
}

-- The final move and release can arrive together. Commit that sample
-- before the next description consumes Return or Escape.
fn atlas = {
  use std.ui
  let t = altitude * altitude * (3 - 2 * altitude)
  let w = f32 ui.winw
  let h = f32 ui.winh
  let railw = ui.max ui.winw (left frame.count + GAP)
  let stride = ui.winh + 2 * GAP
  let height = ui.winh + nspaces * stride
  let fit = std.paint.low (w / f32 (railw + 2 * GAP)) (h / f32 (height + 2 * GAP))
  let target = std.paint.low 0.82 fit
  zoom = 1 - (1 - target) * t
  let radius = int (6 / zoom + 0.5)
  let current = spaceof active
  let top = (h - f32 height * target) / 2
  let x = ((w - f32 railw * target) / 2 * t - mapoff * (1 - t)) / zoom
  let y = (top * t - f32 current * h * (1 - t)) / zoom
  let column = (w - w * target) / 2 * t / zoom
  let step = (f32 stride * target * t + h * (1 - t)) / zoom
  let wide = int (w / zoom) + 1
  let tall = int (h / zoom) + 1
  let lifted = frame.index carried
  let sourcepage = spaceof carried
  var slot = Gap { }
  if lifted >= 0 then slot = gap x y step
  ui.key 5000
  ui.box { overlay = true } { ui.rect { w = wide, h = tall, color = 0x3C0031C031003040 } }
  ui.key 5001
  ui.box { overlay = true, offsetx = x, offsety = y } {
    ui.box { w = railw, h = ui.winh, padx = GAP, gap = -ui.winh, clip = true, color = BACKGROUND, radius = radius } {
      if frame.count == nspaces then plus frame.NONE
      var pos = 0
      var rank = 0
      for i in 0..frame.count {
        if !visible i || i == lifted then continue
        if lifted >= 0 && sourcepage == 0 && !slot.full && rank == slot.rank then pos = pos + width lifted + GAP
        tile i pos 0
        pos = pos + width i + GAP
        rank = rank + 1
      }
    }
  }
  var row = 0
  for i in 0..nspaces {
    let id = spaces[i]
    if id == carried then continue
    if sourcepage != 0 && slot.full && row == slot.rank then row = row + 1
    row = row + 1
    ui.key (8000 + id)
    ui.box { overlay = true, offsetx = column, offsety = y + f32 row * step, curve = (if flying () then std.scene.NoCurve else std.scene.EaseOut), duration = SLIDE } {
      ui.box { w = ui.winw, h = ui.winh, padx = GAP, clip = true, radius = radius, color = BACKGROUND } {
        tile (frame.index id) 0 1
      }
    }
  }
  if lifted >= 0 then {
    let full = sourcepage != 0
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
    } else if !slot.full && full then {
      ui.key 5007
      ui.box { overlay = true, offsetx = x + f32 slot.x + f32 (GAP - bar) / 2, offsety = y + f32 GAP } {
        ui.rect { w = bar, h = ui.winh - 2 * GAP, radius = bar / 2, color = HIGHLIGHT, spread = 1 / zoom, shadowcolor = look.WHITE }
      }
    }
  }
  ui.key 5002
  ui.box { overlay = true } {
    let back = ui.press 1 { w = wide, h = tall } { }
    if back.clicked then dive active false
  }
  if frame.count == nspaces then destination frame.NONE x y railw ui.winh radius else {
    ui.key 5003
    ui.box { overlay = true, offsetx = x, offsety = y } {
      let rail = ui.press 1 { w = railw, h = ui.winh, radius = radius } { }
      if rail.clicked then dive railactive true
    }
  }
  var pos = x + f32 GAP
  for i in 0..frame.count {
    let id = frame.stack[i].id
    let n = spaceof id
    if n == 0 then {
      destination id pos (y + f32 GAP) (width i) (ui.winh - 2 * GAP) 4
      pos = pos + f32 (width i + GAP)
    } else destination id column (y + f32 n * step) ui.winw ui.winh radius
  }
  if carried != frame.NONE && ui.held == 0 then place (gap x y step)
}

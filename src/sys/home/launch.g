-- A window program owns one presentation. Its only grants are the
-- two scene endpoints. File sessions have their own owners and views.
type Window = rec
  scene u32,
  space int,
  title buffer 64 byte,
  branch buffer 64 byte,
  hash arr 32 byte,
  child opt cell

global windows arr files.VIEWS Window
global control opt wchan std.scene.host.Boot
global job opt task bool
global results opt rchan Prepared
global started opt rchan starter.Started
global hash arr 32 byte
global title buffer 64 byte
global owner int
global pending int
global closing int = -1

type Prepared = rec status int, entry opt cap prog std.start.Grants

fn request service wchan arr byte, entry arr 32 byte -> int, opt cap prog std.start.Grants = sys.prepare.ask service entry (sourceof std.start.Grants)

fn prepare service wchan arr byte, entry arr 32 byte, reply wchan Prepared -> bool = {
  let status, program = request service entry
  send reply Prepared { status, program }
}

fn note window int, message str = {
  if frame.iscode window then revision.tell (revision.page window) message else finder.note window message
}

fn start window int, entry arr 32 byte, label str, space int = {
  if owner != 0 then return
  if let service = drawings.writer (ref drawings.preparer) then {
    let tx, rx = channel Prepared 1
    owner = window
    pending = space
    title = look.words label
    hash = entry
    results = Some rx
    job = Some (spawn coro prepare service entry tx)
    std.ui.again ()
  } else note window "Preparation is unavailable in this Garden."
}

fn cancel = {
  job = None
  results = None
  started = None
  owner = 0
  pending = 0
  std.ui.again ()
}

-- Resolving the starter itself can suspend, too. Cancellation drops
-- this task's Cell handle and closes the private reply in Home.
fn run program cap prog std.start.Grants, reply wchan starter.Started -> bool = {
  if let worker = spawn prog starter.main starter.Request { program, reply } then {
    let _ = await worker
    return true
  }
  false
}

fn ready answer opt Prepared = {
  let window = owner
  if window == 0 then return
  job = None
  results = None
  if let value = answer then {
    var prepared = value
    if prepared.status != 0 then {
      cancel ()
      return note window (look.num "Preparation failed. Check the program source. Status " prepared.status)
    }
    if let program = prepared.entry then {
      if !drawings.room () then {
        cancel ()
        return note window "Close a window to make room, then try again."
      }
      let reply, result = channel starter.Started 1
      started = Some result
      job = Some (spawn coro run program reply)
      return
    }
  }
  cancel ()
  note window "Preparation failed. Check the source and that the entry accepts std.start.Grants."
}

-- Keep the revision visible in the Window menu, even if the entire
-- program name would fill the title or push the hash past the cut.
-- Of 222 points, leave 28 for menu and row padding and 20 for ellipsis.
fn drafttitle name str, entry arr 32 byte, branchname str -> buffer 64 byte = {
  let pin = std.base58.encode entry
  var label = look.words name
  data.add (ref label) "  ·  Draft "
  data.add (ref label) pin[0..6]
  if label.len == 64 || std.ui.wide label > 174 then {
    label = look.words "Draft "
    data.add (ref label) pin[0..6]
    data.add (ref label) "  ·  "
    var end = look.min name.len (64 - label.len)
    while end > 0 && end < name.len && name[end] & 192 == 128 { end = end - 1 }
    data.add (ref label) name[0..end]
  }
  if label.len + 3 + branchname.len <= 64 then {
    data.add (ref label) " / "
    data.add (ref label) branchname
  }
  label
}

fn open answer opt starter.Started = {
  let window = owner
  if window == 0 then return
  let space = pending
  cancel ()
  if let value = answer then {
    var app = value
    var slot = -1
    for i in 0..files.VIEWS {
      if windows[i].scene == 0 then {
        slot = i
        break
      }
    }
    if slot < 0 || !drawings.room () then return note window "Close a window to make room, then try again."
    let id = drawings.sceneid ()
    var label = title
    var branch = buffer 64 byte
    if space != 0 then {
      let t = (sources.node (sources.node space).root).thread
      label = drafttitle title hash data.threads[t].name
    } else if frame.iscode window then {
      branch = (revision.page window).branch
      data.add (ref label) "   ·   Trial   /   "
      data.add (ref label) (programs.pretty branch)
    }
    windows[slot] = Window { id, space, label, branch, hash, app.child }
    select {
      send control std.scene.host.Boot { kind = u32 BootClient, cell = id, send = app.down, recv = app.up } ok => if !ok then {
        windows[slot] = Window { }
        return note window "Could not open this window. Try again."
      }
    }
    if space != 0 || branch.len > 0 then {
      base = if space != 0 then look.unhex (sources.node space).tag else (revision.page window).pin
      arrange = frame.APP - slot
    }
    frame.open (frame.APP - slot)
    if rail.enabled then rail.after = window
    return
  }
  note window "The program could not start. Check its source and try again."
}

fn close i int = {
  let id = windows[i].scene
  if id == 0 then return
  windows[i] = Window { }
  select { send control std.scene.host.Boot { kind = u32 BootGone, cell = id } ok => assert ok }
  std.ui.again ()
}

-- Arrange a new trial once. Later focus changes keep both window positions.
global arrange int

global base arr 32 byte

fn compare = {
  use std.ui
  let trial = arrange
  arrange = 0
  let j = frame.index trial
  if j < 0 then return
  let space = windows[frame.APP - trial].space
  if space != 0 then {
    for i in 0..frame.count {
      let old = ref frame.stack[frame.count - 1 - i]
      if old.id == trial || !frame.isapp old.id || windows[frame.APP - old.id].space != space then continue
      let r = old.area
      let x = if r.x >= 24 then r.x - 24 else r.x + 24
      let y = if r.y + r.h + 24 <= f32 ui.winh then r.y + 24 else r.y - 24
      frame.stack[j].area = frame.fit frame.Rect { x, y, r.w, r.h } true
      return
    }
  }
  let vertical = ui.winh >= 680
  let w = ui.min 444 (if vertical then ui.winw - 40 else (ui.winw - 60) / 2)
  let h = ui.min 359 (if vertical then (ui.winh - frame.BAR - 60) / 2 else ui.winh - frame.BAR - 40)
  let x = ui.winw - w - 24
  let y = frame.BAR + 24
  var paired = false
  for i in 0..files.VIEWS {
    let original = frame.APP - i
    if original == trial || windows[i].scene == 0 || !std.ap.equal windows[i].hash base then continue
    if frame.index original < 0 then continue
    frame.bring original
    let other = ref frame.stack[frame.count - 1]
    other.zoom = false
    other.area = frame.fit (frame.area (if vertical then x else x - w - 16) y w h) true
    paired = true
    break
  }
  frame.bring trial
  frame.stack[frame.count - 1].area = frame.fit (frame.area x (if paired && vertical then y + h + 16 else y) w h) true
}

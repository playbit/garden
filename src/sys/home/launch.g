-- A window program owns one presentation. Its only grants are the
-- two scene endpoints. File sessions have their own owners and views.
type Window = rec
  scene u32,
  title buffer 64 byte,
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
global closing int = -1

type Prepared = rec status int, entry opt cap prog std.start.Grants

fn request service wchan arr byte, entry arr 32 byte -> int, opt cap prog std.start.Grants = sys.prepare.ask service entry (sourceof std.start.Grants)

fn prepare service wchan arr byte, entry arr 32 byte, reply wchan Prepared -> bool = {
  let status, program = request service entry
  send reply Prepared { status, program }
}

fn start window int, entry arr 32 byte, label str = {
  if owner != 0 then return
  if let service = drawings.writer (ref drawings.preparer) then {
    let tx, rx = channel Prepared 1
    owner = window
    title = look.words label
    hash = entry
    results = Some rx
    job = Some (spawn coro prepare service entry tx)
    std.ui.again ()
  } else finder.note window "Preparation is unavailable in this Garden."
}

fn cancel = {
  job = None
  results = None
  started = None
  owner = 0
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
      return finder.note window (look.num "Preparation failed. Check the program source. Status " prepared.status)
    }
    if let program = prepared.entry then {
      if !drawings.room () then {
        cancel ()
        return finder.note window "Close a window to make room, then try again."
      }
      let reply, result = channel starter.Started 1
      started = Some result
      job = Some (spawn coro run program reply)
      return
    }
  }
  cancel ()
  finder.note window "Preparation failed. Check the source and that the entry accepts std.start.Grants."
}

fn open answer opt starter.Started = {
  let window = owner
  if window == 0 then return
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
    if slot < 0 || !drawings.room () then return finder.note window "Close a window to make room, then try again."
    let id = drawings.sceneid ()
    windows[slot] = Window { id, title, hash, app.child }
    select {
      send control std.scene.host.Boot { kind = u32 BootClient, cell = id, send = app.down, recv = app.up } ok => if !ok then {
        windows[slot] = Window { }
        return finder.note window "Could not open this window. Try again."
      }
    }
    frame.open (frame.APP - slot)
    return
  }
  finder.note window "The program could not start. Check its source and try again."
}

fn close i int = {
  let id = windows[i].scene
  if id == 0 then return
  windows[i] = Window { }
  select { send control std.scene.host.Boot { kind = u32 BootGone, cell = id } ok => assert ok }
  std.ui.again ()
}

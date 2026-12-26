-- Ordinary launches get only the scene endpoints. The text editor
-- also receives a file grant and handles requests to close its window.
type Window = rec
  scene u32,
  space int,
  title buffer 64 byte,
  branch buffer 64 byte,
  hash arr 32 byte,
  child opt cell,
  request opt wchan bool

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

-- Keep the root in Home. Attach away from the UI and check the
-- filesystem as well as the numeric ID before moving the session.
fn scoped supplied std.fs.Root, target std.fs.FileRef, name buffer 255 byte, reply wchan starter.Started -> bool = {
  use std.fs
  var root = supplied
  let status, access = fs.subtree (ref root) target.file
  if status != fs.Ok then return send reply starter.Started { status = status }
  var session = try access
  let file = fs.lookup session target.file
  if file.status != fs.Ok then return send reply starter.Started { status = file.status }
  let closed = fs.close session file.file 0 { }
  if closed.status != fs.Ok then return send reply starter.Started { status = closed.status }
  if file.info.file != target.file || !std.ap.equal file.info.filesystem target.filesystem then return send reply starter.Started { status = fs.Conflict }
  let waiting, observer = fs.readonly (ref root) target.file
  if waiting != fs.Ok then return send reply starter.Started { status = waiting }
  run { grant = session, watch = try observer, target = target, name = name, reply = reply }
}

-- The browser supplies a resolved identity and a label for display.
-- Never grant a whole volume or truncate a UTF-8 character in the rail.
fn edit window int, root std.fs.Root, target std.fs.FileRef, name str = {
  assert frame.isbrowser window
  if owner != 0 || sharing.phase != sharing.Closed then return note window "Finish the current program request first."
  if target.file <= 1 || name.len == 0 || name.len > 255 then return note window "Select an existing file to edit."
  if !drawings.room () then return note window "Close a window to make room, then try again."
  if control then {
    var label = buffer 255 byte
    for b in name { push label b }
    var end = look.min name.len 64
    while end > 0 && end < name.len && name[end] & 192 == 128 { end = end - 1 }
    owner = window
    pending = 0
    title = look.words name[0..end]
    hash = sourceof text_editor.main
    let reply, result = channel starter.Started 1
    started = Some result
    job = Some (spawn coro scoped root target label reply)
    note window ""
  } else note window "Windows are unavailable in this Garden."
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
fn run request starter.Request -> bool = {
  if let worker = spawn prog starter.main request then {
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
      job = Some (spawn coro run { program = Some program, reply = reply })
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
    if app.status == std.fs.Full then return note window "Too many files are open. Close a file and try again."
    if app.status != std.fs.Ok then return note window "Could not open this file. Check the selection and try again."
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
    windows[slot] = Window { id, space, label, branch, hash, app.child, app.request }
    select {
      send control std.scene.host.Boot { kind = u32 BootClient, cell = id, send = app.down, recv = app.up } ok => if !ok then {
        windows[slot] = Window { }
        return note window "Could not open this window. Try again."
      }
    }
    var anchor = window
    if space != 0 || branch.len > 0 then {
      let base = if space != 0 then look.unhex (sources.node space).tag else (revision.page window).pin
      anchor = beside base slot window
    }
    frame.open (frame.APP - slot)
    rail.after = anchor
    return
  }
  note window "The program could not start. Check its source and try again."
}

-- Multiple clicks can share one outstanding request. Keep the scene
-- and Cell handle until the editor accepts and actually exits.
fn requestclose i int = {
  if windows[i].request then {
    select {
      send windows[i].request true _ => { }
      default => { }
    }
    frame.open (frame.APP - i)
  } else close i
}

fn close i int = {
  let id = windows[i].scene
  if id == 0 then return
  windows[i] = Window { }
  select { send control std.scene.host.Boot { kind = u32 BootGone, cell = id } ok => assert ok }
  std.ui.again ()
}

-- A trial belongs beside its running base, even for an unchanged copy.
fn beside base arr 32 byte, slot int, fallback int -> int = {
  for i in 0..files.VIEWS {
    if i != slot && windows[i].scene != 0 && std.ap.equal windows[i].hash base then return frame.APP - i
  }
  fallback
}

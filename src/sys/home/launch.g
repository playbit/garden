-- Ordinary launches get only the scene endpoints. The text editor
-- also receives a file grant and the Channel to the model, when Home has
-- one, and handles requests to close its window.
type Window = rec
  scene u32,
  space int,
  title buffer 64 byte,
  branch buffer 64 byte,
  file views.Target,
  hash arr 32 byte,
  child opt cell,
  asks opt wchan text_editor.Ask

global windows arr files.VIEWS Window
global control opt wchan std.scene.host.Boot

-- What opens a program, until it is there or canceled. In a record, since a
-- program that native G builds does not release the task that a global had
-- when it gets another.
type Job = rec task opt task bool

global job Job
global results opt rchan Prepared
global started opt rchan starter.Started
global hash arr 32 byte
global title buffer 64 byte
global owner int
global edited views.Target
global pending int
global closing int = -1

type Prepared = rec status int, entry opt cap prog std.start.Grants

fn request service wchan arr byte, entry arr 32 byte -> int, opt cap prog std.start.Grants = sys.prepare.ask service entry (sourceof std.start.Grants)
fn checker service wchan arr byte, entry arr 32 byte -> int, opt cap prog compiler.constants.Start = sys.prepare.ask service entry (sourceof compiler.constants.Start)

fn prepare service wchan arr byte, entry arr 32 byte, reply wchan Prepared -> bool = {
  let status, program = request service entry
  send reply Prepared { status, program }
}

const NOTREADY str = "This program is not ready on this computer, and this Garden has no compiler."
const TOOBUSY str = "Home is busy. Try again."

fn note window int, message str = {
  if frame.iscode window then revision.tell (revision.page window) message else finder.note window message
}

-- Why the last program asked for on this page did not open.
fn refusal window int = {
  let p = finder.page window
  if p.message.len > 0 then std.ui.para p.message look.colors.text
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
    job.task = Some (spawn coro prepare service entry tx)
    std.ui.again ()
  } else note window "Preparation is unavailable in this Garden."
}

fn free -> int = {
  for i in 0..files.VIEWS { if windows[i].scene == 0 then return i }
  -1
}

-- The window slot that the editor being opened has its name from.
global named int

-- One editor owns the draft of a file in one view. A G file's opens with
-- the compiler's check of its numbers, which the first one waits for.
fn editing t views.Target -> int = {
  for i in 0..files.VIEWS {
    if windows[i].scene != 0 && views.equal windows[i].file t then return i
  }
  -1
}

-- The browser supplies a resolved identity and a label for display.
-- Never grant a whole volume or truncate a UTF-8 character in the rail.
-- With its path in its project, a G file gets controls. begin is one of
-- the file's versions when it has several.
fn edit window int, view int, root std.fs.Root, target std.fs.FileRef, name str, path str, begin text_editor.document.Version = {
  use std.fs
  var version = begin
  assert frame.isbrowser window
  let open = editing views.Target { view, target.file }
  if open >= 0 then {
    if fs.same version.revision (fs.any ()) then return frame.open (frame.APP - open)
    let sent = ask open { begin = text_editor.document.Version { version.revision, version.size, version.text } }
    note window (if sent then "" else "This file's window is busy. Try again.")
    return if sent then frame.open (frame.APP - open)
  }
  if owner == window && edited.view == view && edited.file == target.file && fs.same version.revision (fs.any ()) then return
  if owner != 0 || sharing.phase != sharing.Closed then return note window "Finish the current program request first."
  if target.file <= 1 || name.len == 0 || name.len > 255 then return note window "Select an existing file to edit."
  if !drawings.room () then return note window "Close a window to make room, then try again."
  if control then {
    var label = buffer 255 byte
    for b in name { push label b }
    var own = buffer 255 byte
    for b in path { push own b }
    let code = views.iscode path
    owner = window
    pending = 0
    edited = views.Target { view, target.file }
    title = look.words name[0..look.fit name 64]
    hash = sourceof text_editor.main
    let reply, result = channel starter.Started 1
    started = Some result
    named = free ()
    let tx, rx = channel arr 32 byte 1
    found = Some tx
    job.task = Some (spawn coro run (Some rx) { root = Some (clone root.tx), view = views.scope view, target = target, name = label, path = own, slot = named, begin = version, models = llm.lend (), reply = reply })
    if !code then checked (arr 32 byte) else if !std.ap.equal check (arr 32 byte) then checked check else if !real.queue real.AskHash (-2) CHECK "main" "" then checked (arr 32 byte)
    note window ""
  } else note window "Windows are unavailable in this Garden."
}

-- The check by name. Its sourceof would make the compiler's source a part of
-- Home's, which everyone who changes their desktop then builds with. What it
-- takes is bound by sourceof, so a check with another argument is refused.
const CHECK str = "sys.compiler.constants.main"

-- An editor being opened waits here for the source hash of a check that
-- Source keeps. Zeros say that there is none, and the file opens as text.
global found opt wchan arr 32 byte

-- What the last check was prepared from. One that failed is asked for again.
global check arr 32 byte

-- The preparation service takes only source that Source was asked to keep.
-- It then forgets the versions of the check that it kept before.
fn resolved hash str = {
  if found then if hash.len != 64 || !real.queue real.AskOnDemand (-2) "" hash "" then checked (arr 32 byte)
}

-- The answer to one that was canceled can come during the next.
fn checked entry arr 32 byte = {
  if found then select {
    send found entry _ => { }
    default => { }
  }
}

fn cancel = {
  found = None
  job.task = None
  results = None
  started = None
  owner = 0
  pending = 0
  edited = views.Target { }
  std.ui.again ()
}

-- Resolving the starter itself can suspend, too. Cancellation drops
-- this task's Cell handle and closes the private reply in Home.
fn run source opt rchan arr 32 byte, asked starter.Request -> bool = {
  var request = asked
  if let answer = source then if let entry = recv answer then if !std.ap.equal entry (arr 32 byte) then if let service = drawings.writer (ref drawings.preparer) then {
    let status, program = checker service entry
    check = if status == 0 then entry else arr 32 byte
    request.check = program
  }
  if let worker = spawn prog starter.main request then {
    let _ = await worker
    return true
  }
  false
}

fn ready answer opt Prepared = {
  let window = owner
  if window == 0 then return
  job.task = None
  results = None
  if let value = answer then {
    var prepared = value
    if prepared.status != 0 then {
      cancel ()
      if prepared.status == sys.prepare.NOCOMPILER then return note window NOTREADY
      if prepared.status == sys.prepare.BUSY then return note window TOOBUSY
      return note window (look.num "Preparation failed. Check the program source. Status " prepared.status)
    }
    if let program = prepared.entry then {
      if !drawings.room () then {
        cancel ()
        return note window "Close a window to make room, then try again."
      }
      let reply, result = channel starter.Started 1
      started = Some result
      job.task = Some (spawn coro run None ({ program = Some program, reply = reply }))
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
    data.add (ref label) name[0..look.fit name (64 - label.len)]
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
  let file = edited
  cancel ()
  if let value = answer then {
    var app = value
    if app.status == std.fs.Full then return note window "Too many files are open. Close a file and try again."
    if app.status != std.fs.Ok then return note window "Could not open this file. Check the selection and try again."
    let slot = if file.file != 0 then named else free ()
    if slot < 0 || !drawings.room () then return note window "Close a window to make room, then try again."
    if file.file != 0 && !views.granted file.view then return note window "You no longer have access to this version."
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
    windows[slot] = Window { id, space, label, branch, file, hash, app.child, app.asks }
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
    note window ""
    frame.open (frame.APP - slot)
    rail.after = anchor
    return
  }
  note window "The program could not start. Check its source and try again."
}

-- Multiple clicks can share one outstanding request. Keep the scene
-- and Cell handle until the editor accepts and actually exits.
fn requestclose i int = {
  if windows[i].asks then {
    let _ = ask i { close = true }
    frame.open (frame.APP - i)
  } else close i
}

fn ask i int, what text_editor.Ask -> bool = select {
  send windows[i].asks what ok => ok
  default => false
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

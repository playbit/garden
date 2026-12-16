-- Version 1 is the entry source hash followed by the ordered stream.
-- Each segment has four little-endian u16 coordinates, radius and ink.
const KIND str = "garden.sketch"

const VERSION byte = 1
const HEADER int = 33
const SEGMENT int = 10

type Header = rec version byte, entry arr 32 byte

type Record = rec
  target std.fs.FileRef,
  revision std.fs.Token,
  entry arr 32 byte,
  count int

fn request -> std.fs.RequestId = {
  var bytes = arr 16 byte
  if !randombytes bytes then return std.fs.RequestId { }
  std.fs.RequestId { load u64 bytes 0 | 1, load u64 bytes 8 | 1 }
}

-- Keep id in the launcher so it can recover a lost creation receipt.
fn create s ref std.fs.Session, path str, entry arr 32 byte, id std.fs.RequestId -> std.fs.Status, Record = {
  use std.fs
  if std.ap.equal entry (arr 32 byte) then return fs.Invalid, Record { }
  if id.client == 0 || id.number == 0 then return fs.Invalid, Record { }
  let w = fs.open s path (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  if w.status != fs.Ok then return w.status, Record { }
  var kind = buffer 255 byte
  for b in KIND { push kind b }
  var status = (fs.setinfo s w.file fs.Kind { kind }).status
  if status == fs.Ok then {
    let wrote, n = fs.write s w.file 0 (encode Header { VERSION, entry })
    status = if wrote == fs.Ok && n != HEADER then fs.Damaged else wrote
  }
  if status != fs.Ok then {
    let _ = fs.close s w.file fs.DISCARD ({ })
    return status, Record { }
  }
  let saved = fs.close s w.file fs.SYNC id
  if saved.status != fs.Ok then return saved.status, Record { }
  fs.Ok, Record { fs.FileRef { saved.info.filesystem, saved.info.file }, saved.info.revision, entry, 0 }
}

-- Resolve the name once. The launcher can now select the pinned program
-- and give the owner an ordinary session rooted at target.file.
fn open s ref std.fs.Session, path str -> std.fs.Status, Record = {
  use std.fs
  let r = fs.open s path fs.READ (fs.any ())
  if r.status != fs.Ok then return r.status, Record { }
  let status, record = inspect s r
  let closed = fs.close s r.file 0 { }
  if status != fs.Ok then return status, Record { }
  closed.status, record
}

fn inspect s ref std.fs.Session, r std.fs.Result -> std.fs.Status, Record = {
  use std.fs std.ap
  let size = load int r.info.descriptor 8
  if !ap.equal r.info.kind KIND || size < HEADER || size > HEADER + drawing.LIMIT * SEGMENT || (size - HEADER) % SEGMENT != 0 then return fs.Invalid, Record { }
  var bytes = arr HEADER byte
  let status, n = fs.read s r.file 0 bytes
  if status != fs.Ok then return status, Record { }
  if n != HEADER then return fs.Damaged, Record { }
  let h = try decode Header bytes
  if h.version != VERSION || ap.equal h.entry (arr 32 byte) then return fs.Invalid, Record { }
  fs.Ok, Record { fs.FileRef { r.info.filesystem, r.info.file }, r.info.revision, h.entry, (size - HEADER) / SEGMENT }
}

-- Recheck the selected identity and revision after the launcher's handoff.
fn restore s ref std.fs.Session, r std.fs.Result, selected Record, paper ref buffer drawing.Stroke -> std.fs.Status = {
  use std.fs std.ap
  if !ap.equal selected.target.filesystem r.info.filesystem then return fs.CrossFilesystem
  if selected.target.file != r.info.file || !fs.same selected.revision r.info.revision then return fs.Conflict
  let status, actual = inspect s r
  if status != fs.Ok then return status
  if actual.count != selected.count || !ap.equal actual.entry selected.entry then return fs.Conflict
  if actual.count == 0 then return fs.Ok
  let size = actual.count * SEGMENT
  var range = fs.maprange s r.file HEADER size
  if range.status != fs.Ok then return range.status
  if range.count != size then return fs.Damaged
  if let memory = range.memory then {
    let bytes = map slice byte memory
    if bytes.len < size then return fs.Full
    for i in 0..actual.count {
      let stroke = try decode drawing.Stroke bytes[i * SEGMENT..(i + 1) * SEGMENT]
      if !drawing.valid stroke then return fs.Invalid
      push paper stroke
    }
    return fs.Ok
  }
  fs.Damaged
}

type Report = rec status std.fs.Status, saved Record, live int
type Check = rec reconnect std.fs.Session, reply wchan Report
type Owner = rec book drawing.Book, checks wchan Check, service opt cell

fn start grant std.fs.Session, selected Record -> std.fs.Status, opt Owner = {
  use std.fs
  let edit, edits = channel drawing.Edit
  let join, joins = channel drawing.Join
  let check, checks = channel Check
  let ready, result = channel fs.Status
  if let child = spawn cell keep grant selected edits joins checks ready then {
    if let status = recv result then {
      if status == fs.Ok then return status, Some Owner { drawing.Book { edit, join }, check, Some child }
      return status, None
    }
    return fs.Offline, None
  }
  fs.Full, None
}

-- Wait for pending saves. A fresh session retries a failed publication,
-- including on a full sheet. Leave the current gesture in progress.
fn check owner ref Owner, reconnect opt std.fs.Session -> Report = {
  let reply, result = channel Report 1
  let session = if let fresh = reconnect then fresh else std.fs.Session { }
  if send owner.checks Check { session, reply } then if let report = recv result then return report
  Report { status = std.fs.Offline }
}

type State = rec
  saved Record,
  status std.fs.Status,
  wanted int,
  pending std.fs.RequestId,
  attempted int

fn keep grant std.fs.Session, selected Record, edits rchan drawing.Edit, joins rchan drawing.Join, checks rchan Check, ready wchan std.fs.Status = {
  use std.fs
  var s = grant
  var paper = buffer drawing.Stroke
  let r = fs.lookup s selected.target.file
  var status = r.status
  if status == fs.Ok then {
    status = restore (ref s) r selected (ref paper)
    let closed = fs.close s r.file 0 { }
    if status == fs.Ok then status = closed.status
  }
  if !send ready status || status != fs.Ok then return
  var state = State { saved = selected, wanted = selected.count }
  drawing.serve edits joins paper.len (Some checks) { lo hi =>
    copy paper[lo..hi]
  } { line =>
    push paper line
  } { query =>
    if let msg = query then {
      var q = msg
      if q.reconnect.tx then {
        s = fs.Session { q.reconnect.tx, q.reconnect.rx, false }
        state.status = save (ref s) (ref state) paper
      }
      let _ = send q.reply Report { state.status, state.saved, paper.len }
    } else {
      state.wanted = paper.len
      state.status = save (ref s) (ref state) paper
      if state.status != fs.Ok then print "sketch: unsaved strokes, status " (u32 state.status) "\n"
    }
    state.saved.count == paper.len
  }
}

-- A lost CLOSE reply can leave a committed prefix. Recover its receipt
-- before using that revision as the base for any subsequent gesture.
fn save s ref std.fs.Session, state ref State, paper slice drawing.Stroke -> std.fs.Status = {
  use std.fs
  if state.pending.client != 0 then {
    let prior = fs.recover s state.pending
    if prior.status == fs.Ok then {
      if prior.info.file != state.saved.target.file || !std.ap.equal prior.info.filesystem state.saved.target.filesystem then return fs.Conflict
      state.saved.revision = prior.info.revision
      state.saved.count = state.attempted
    } else if prior.status != fs.Missing then return prior.status
    state.pending = fs.RequestId { }
  }
  if state.saved.count == state.wanted then return fs.Ok
  let id = request ()
  if id.client == 0 then return fs.Unavailable
  let size = HEADER + SEGMENT * state.wanted
  if let memory = memcreate ((size + 4095) / 4096 * 4096) then if let bytes = map memory then {
    store bytes 0 Header { VERSION, state.saved.entry }
    for i in 0..state.wanted { store bytes (HEADER + i * SEGMENT) paper[i] }
    let w = fs.replace s state.saved.target state.saved.revision
    if w.status != fs.Ok then return w.status
    let wrote, n = fs.writememory s w.file 0 (clone memory) size
    if wrote != fs.Ok || n != size then {
      let _ = fs.close s w.file fs.DISCARD ({ })
      return if wrote == fs.Ok then fs.Damaged else wrote
    }
    let result = fs.close s w.file fs.SYNC id
    if result.status == fs.Ok then {
      state.saved.count = state.wanted
      state.saved.revision = result.info.revision
    } else if result.status == fs.Offline then {
      state.attempted = state.wanted
      state.pending = id
    }
    return result.status
  }
  fs.Full
}

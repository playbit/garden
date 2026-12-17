-- The private drawing starts with its own version. Each ordered segment
-- has four little-endian u16 coordinates, radius and ink.
const VERSION byte = 1

const HEADER int = std.session.SIZE + 1
const SEGMENT int = 10

type Header = rec prefix std.session.Prefix, version byte

-- Recheck the selection on the file grant before decoding any drawing.
fn restore s ref std.fs.Session, r std.fs.Result, selected std.session.Record, paper ref buffer drawing.Stroke -> std.fs.Status = {
  use std.fs std.session std.ap
  if !ap.equal selected.target.filesystem r.info.filesystem then return fs.CrossFilesystem
  if selected.target.file != r.info.file || !fs.same selected.revision r.info.revision then return fs.Conflict
  let status, actual = session.inspect s r
  if status != fs.Ok then return status
  if !ap.equal actual.entry selected.entry then return fs.Conflict
  let size = load int r.info.descriptor 8
  if size == session.SIZE then return fs.Ok
  if size < HEADER || size > HEADER + drawing.LIMIT * SEGMENT || (size - HEADER) % SEGMENT != 0 then return fs.Invalid
  var range = fs.maprange s r.file session.SIZE (size - session.SIZE)
  if range.status != fs.Ok then return range.status
  if range.count != size - session.SIZE then return fs.Damaged
  if let memory = range.memory then {
    let bytes = map slice byte memory
    if bytes.len < range.count then return fs.Full
    if bytes[0] != VERSION then return fs.Invalid
    for i in 0..(size - HEADER) / SEGMENT {
      let start = 1 + i * SEGMENT
      let stroke = try decode drawing.Stroke bytes[start..start + SEGMENT]
      if !drawing.valid stroke then return fs.Invalid
      push paper stroke
    }
    return fs.Ok
  }
  fs.Damaged
}

type Saved = rec revision std.fs.Token, count int
type Report = rec status std.fs.Status, saved Saved, live int
type Check = rec reconnect std.fs.Session, reply wchan Report
type Owner = rec book drawing.Book, checks wchan Check, service opt cell

fn start grant std.fs.Session, selected std.session.Record -> std.fs.Status, opt Owner = {
  use std.fs
  let ready, result = channel Ready
  if let child = spawn cell open_file OpenFile { grant, selected, ready } then {
    if let response = recv result then {
      var reply = response
      if reply.status != fs.Ok then return reply.status, None
      if !std.ap.equal (encode reply.view) (encode (prog named)) then return fs.Unavailable, None
      let edit = reply.edit
      let join = reply.join
      let checks = reply.checks
      return fs.Ok, Some Owner { drawing.Book { try edit, try join }, try checks, Some child }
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
  target std.fs.FileRef,
  entry arr 32 byte,
  saved Saved,
  status std.fs.Status,
  wanted int,
  pending std.fs.RequestId,
  attempted int

type Ready = rec
  status std.fs.Status,
  edit opt wchan drawing.Edit,
  join opt wchan drawing.Join,
  checks opt wchan Check,
  view prog View

fn keep grant std.fs.Session, selected std.session.Record, strokes buffer drawing.Stroke, edits rchan drawing.Edit, joins rchan drawing.Join, checks rchan Check = {
  var s = grant
  var paper = strokes
  var state = State { target = selected.target, entry = selected.entry, saved = Saved { selected.revision, paper.len }, wanted = paper.len }
  drawing.serve edits joins paper.len (Some checks) { lo hi =>
    copy paper[lo..hi]
  } { line =>
    push paper line
  } { query =>
    if let msg = query then {
      var q = msg
      if q.reconnect.tx then {
        s = std.fs.Session { q.reconnect.tx, q.reconnect.rx, false }
        state.status = save (ref s) (ref state) paper
      }
      let _ = send q.reply Report { state.status, state.saved, paper.len }
    } else {
      state.wanted = paper.len
      state.status = save (ref s) (ref state) paper
      if state.status != std.fs.Ok then print "sketch: unsaved strokes, status " (u32 state.status) "\n"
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
      if prior.info.file != state.target.file || !std.ap.equal prior.info.filesystem state.target.filesystem then return fs.Conflict
      state.saved.revision = prior.info.revision
      state.saved.count = state.attempted
    } else if prior.status != fs.Missing then return prior.status
    state.pending = fs.RequestId { }
  }
  if state.saved.count == state.wanted then return fs.Ok
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  let size = HEADER + SEGMENT * state.wanted
  if let memory = memcreate ((size + 4095) / 4096 * 4096) then if let bytes = map memory then {
    store bytes 0 Header { std.session.Prefix { std.session.VERSION, state.entry }, VERSION }
    for i in 0..state.wanted { store bytes (HEADER + i * SEGMENT) paper[i] }
    let w = fs.replace s state.target state.saved.revision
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

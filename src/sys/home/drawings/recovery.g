-- Save a recovery copy under a fresh identity before resolving the
-- original. A failed second close must leave both heads recoverable.
fn publish s ref std.fs.Session, row files.Entry, separate bool, memory cap Memory, size int -> std.fs.Status = {
  use std.fs
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  let writer = if separate then fs.open s (path false (files.recovered row)) (fs.WRITE + fs.EXCLUSIVE) (fs.any ()) else fs.replace s fs.FileRef { disk.id, row.id } row.revision
  if writer.status != fs.Ok then return writer.status
  var status = fs.Ok
  if separate then {
    var kind = buffer 255 byte
    for b in std.session.KIND { push kind b }
    status = (fs.setinfo s writer.file fs.Kind { kind }).status
  }
  if status == fs.Ok then {
    let wrote, n = fs.writememory s writer.file 0 (clone memory) size
    status = if wrote == fs.Ok && n != size then fs.Damaged else wrote
  }
  if status != fs.Ok then {
    let _ = fs.close s writer.file fs.DISCARD ({ })
    return status
  }
  return (fs.close s writer.file fs.SYNC id).status
}

fn session bytes str -> bool = bytes.len >= std.session.SIZE && bytes[0] == std.session.VERSION && !std.ap.equal bytes[1..std.session.SIZE] (arr 32 byte)

-- Both automatic and manual recovery use the same suspending path.
-- Run it once as a coroutine instead of inlining all file operations
-- into each caller. The file worker waits and takes back its session.
type Result = rec status std.fs.Status, session std.fs.Session

fn reconcile s ref std.fs.Session, row files.Entry, action files.Action -> std.fs.Status = {
  let work = spawn coro recover std.fs.Session { s.tx, s.rx, s.busy } row action
  var result = try await work
  s.tx = result.session.tx
  s.rx = result.session.rx
  s.busy = result.session.busy
  result.status
}

fn recover session std.fs.Session, row files.Entry, action files.Action -> Result = {
  var s = session
  let status = resolve (ref s) row action
  Result { status, s }
}

-- Never resolve against a live owner's back. Browse tries only the
-- provable case. Review is read-only. Keep Both repeats the lookup
-- with the revision the person actually saw.
fn resolve s ref std.fs.Session, row files.Entry, action files.Action -> std.fs.Status = {
  use std.fs
  if files.attached (files.personal row.id) >= 0 then return fs.Busy
  let reply, answer = channel volume.Versions 1
  select {
    send history volume.Request { row.id, row.revision, action == files.Browse, reply } ok => if !ok then return fs.Offline
  }
  var result = if let r = recv answer then r else return fs.Offline
  if result.status != fs.Ok then return result.status
  if let memory = result.memory then if let bytes = map memory then {
    use sketch.reconcile
    let a = result.sizes[0]
    let b = a + result.sizes[1]
    if b + result.sizes[2] > bytes.len then return fs.Damaged
    let left = bytes[0..a]
    let right = bytes[a..b]
    let base = bytes[b..b + result.sizes[2]]
    if !session left || !session right then return fs.Invalid
    let sketch = reconcile.valid left files.source && reconcile.valid right files.source
    if action == files.Review then {
      files.preview.memory = None
      if sketch then files.preview.memory = reconcile.preview left right
      files.preview.supported = sketch
      files.entries[0] = try decode fs.Digest left[1..std.session.SIZE]
      files.entries[1] = try decode fs.Digest right[1..std.session.SIZE]
      return fs.Ok
    }
    let both = action == files.Keep
    if both && files.catalog.len == files.LIMIT then return fs.Full
    if !both && !sketch then return fs.Conflict
    let merged = if both then buffer byte else reconcile.combine base left right files.source
    if !both && merged.len == 0 then return fs.Conflict
    for i in 0..(if both then 2 else 1) {
      let separate = both && i == 0
      let content, size = copybody separate both left right merged
      let data = if let m = content then m else return fs.Full
      let status = publish s row separate data size
      if status != fs.Ok then return status
    }
    return fs.Ok
  }
  fs.Full
}

fn copybody separate bool, both bool, left str, right str, merged str -> opt cap Memory, int = {
  let body = if !both then merged else if files.keepsecond == separate then left else right
  if let memory = memcreate ((body.len + 4095) / 4096 * 4096) then if let bytes = map memory then {
    std.blit bytes[0..body.len] body
    return Some (clone memory), body.len
  }
  None, 0
}

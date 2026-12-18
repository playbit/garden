-- Save a recovery copy under a fresh identity before resolving the
-- original. A failed second close must leave both heads recoverable.
fn publish s ref std.fs.Session, row files.Entry, body str, separate bool -> std.fs.Status = {
  use std.fs
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  if let memory = memcreate ((body.len + 4095) / 4096 * 4096) then if let bytes = map memory then {
    std.blit bytes[0..body.len] body
    let writer = if separate then fs.open s (path false (files.recovered row)) (fs.WRITE + fs.EXCLUSIVE) (fs.any ()) else fs.replace s fs.FileRef { disk.id, row.id } row.revision
    if writer.status != fs.Ok then return writer.status
    var status = fs.Ok
    if separate then {
      var kind = buffer 255 byte
      for b in std.session.KIND { push kind b }
      status = (fs.setinfo s writer.file fs.Kind { kind }).status
    }
    if status == fs.Ok then {
      let wrote, n = fs.writememory s writer.file 0 (clone memory) body.len
      status = if wrote == fs.Ok && n != body.len then fs.Damaged else wrote
    }
    if status != fs.Ok then {
      let _ = fs.close s writer.file fs.DISCARD ({ })
      return status
    }
    return (fs.close s writer.file fs.SYNC id).status
  }
  fs.Full
}

fn session bytes str -> bool = bytes.len >= std.session.SIZE && bytes[0] == std.session.VERSION && !std.ap.equal bytes[1..std.session.SIZE] (arr 32 byte)

-- Never resolve against a live owner's back. Browse tries only the
-- provable case. Review is read-only. Keep Both repeats the lookup
-- with the revision the person actually saw.
fn reconcile s ref std.fs.Session, row files.Entry, action files.Action -> std.fs.Status = {
  use std.fs
  if files.attached row.id >= 0 then return fs.Busy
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
    if action == files.Keep then {
      if files.catalog.len == files.LIMIT then return fs.Full
      let copied = publish s row (if files.keepsecond then left else right) true
      if copied != fs.Ok then return copied
      return publish s row (if files.keepsecond then right else left) false
    }
    let sketch = reconcile.valid left files.source && reconcile.valid right files.source
    if action == files.Review then {
      files.preview.memory = None
      if sketch then files.preview.memory = reconcile.preview left right
      files.entries[0] = try decode fs.Digest left[1..std.session.SIZE]
      files.entries[1] = try decode fs.Digest right[1..std.session.SIZE]
      return fs.Ok
    }
    if std.ap.equal left right then return publish s row left false
    if !sketch then return fs.Conflict
    let merged = reconcile.combine base left right files.source
    if merged.len == 0 then return fs.Conflict
    return publish s row merged false
  }
  fs.Full
}

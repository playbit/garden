-- The local operator binds this session to one authored epoch and subtree.
-- The bridge sees immutable records through these two directions only.
type Grant = rec
  author std.fs.Epoch,
  scope int,
  first int,
  last int,
  pulling int

type Boot = rec
  mount Mount,
  grants arr 2 Grant,
  rx opt rchan Frame,
  tx opt wchan Frame

const PART int = 1024
const MAX int = group_wire.HEADER + GENERATIONS * 24 + tree.NODES * (8 + copy_wire.ROW_MAX) + 255

-- Start(direction), List(index), Read(index, offset), Begin(serial, digest, size),
-- Append(offset, bytes), Finish. One response per local request.
type Frame = rec
  op int,
  index int,
  offset int,
  size int,
  digest std.fs.Digest,
  data arr PART byte

fn allowed g Grant, entry ref Saved -> bool = entry.grant == g.scope && entry.stamp.epoch[0] == g.author[0] && entry.stamp.epoch[1] == g.author[1]

fn description slot int, g Grant -> Frame = {
  if slot < 0 || slot >= history.len || !allowed g (ref history[slot]) then return Frame { op = -1 }
  let k = key (slot + 1)
  var header = arr 8 byte
  let size = recordread k 0 header
  if size > MAX || !compact.valid header size then return Frame { op = -1 }
  var item = Frame { index = int history[slot].stamp.serial, offset = slot, size = size }
  let n, hash = recordhash k 0 size
  if n != size then return Frame { op = -1 }
  item.digest = hash
  item
}

-- Admission can intern external alias domains while interpreting a record.
fn publish g Grant, start ref Frame, bytes str -> std.fs.Status = {
  use std.fs
  if membership.journal.current.pinned || epoch_archive.active () then return fs.Denied
  if bytes.len < 8 || bytes.len > MAX || bytes.len != start.size || !compact.valid bytes[0..8] bytes.len || !blobs.same (sha256 bytes) start.digest then return fs.Damaged
  if g.pulling != 1 || !blobs.same bytes[24..40] filesystem || load u64 bytes 40 != g.author[0] || load u64 bytes 48 != g.author[1] || load int bytes 56 != start.index || load int bytes 64 != g.scope then return fs.Denied
  for i in 0..history.len {
    if fs.same history[i].stamp fs.Token { g.author, u64 start.index } then {
      let old = description i g
      return if old.size == bytes.len && blobs.same old.digest start.digest then fs.Ok else fs.Conflict
    }
  }
  if history.len >= GENERATIONS then return fs.Full
  if blobs.same bytes[0..8] "GRDNFIL8" then return group_wire.admit "" bytes.len g bytes
  let stage = cache.stage bytes.len
  if stage < 0 then return status (blobs.failure stage)
  let wrote = cache.write 0 bytes
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let before = publication.domains
  let result = group_wire.admit "" bytes.len g ""
  if result != fs.Ok then publication.domains = before
  result
}

type Stage = rec start Frame, bytes buffer byte

fn request g Grant, q Frame, stage ref Stage, limit int -> Frame = {
  var r = Frame { }
  match q.op {
    0 => {
      var wire = arr 48 byte
      store wire 0 (load u64 "GRDNFSI1" 0)
      store wire 8 filesystem
      store wire 24 g.author
      store wire 40 g.scope
      r.digest = sha256 wire
      store r.data 0 epoch
    }
    1 => {
      if q.index < 0 || q.index > limit then return Frame { op = -1 }
      var i = q.index
      while i < limit && !allowed g (ref history[i]) { i = i + 1 }
      if i == limit then r.index = -1 else r = description i g
    }
    2 => {
      if g.pulling != 0 || q.index < 0 || q.index >= limit || !allowed g (ref history[q.index]) then return Frame { op = -1 }
      let k = key (q.index + 1)
      let size = recordread k 0 r.data[0..0]
      if q.offset < 0 || q.offset >= size then return Frame { op = -1 }
      r.size = if size - q.offset < PART then size - q.offset else PART
      if recordread k q.offset r.data[0..r.size] != size then return Frame { op = -1 }
    }
    3 => {
      if g.pulling != 1 || q.index < 1 || q.index > GENERATIONS || q.size < compact.HEADER || q.size > MAX || stage.start.size != 0 then return Frame { op = -1 }
      stage.start = q
      stage.bytes = buffer byte
    }
    4 => {
      if stage.start.size == 0 || q.offset != stage.bytes.len || q.size < 1 || q.size > PART || q.size > stage.start.size - stage.bytes.len then return Frame { op = -1 }
      for c in q.data[0..q.size] { push stage.bytes c }
    }
    5 => {
      if stage.start.size == 0 then return Frame { op = -1 }
      let result = publish g (ref stage.start) stage.bytes
      if result != std.fs.Ok then {
        print "fspeer: refused group " stage.start.index "\n"
        r.op = -1
      }
      stage.start = Frame { }
      trim stage.bytes
    }
    _ => return Frame { op = -1 }
  }
  r
}

fn serve grants arr 2 Grant, rx rchan Frame, tx wchan Frame -> int = {
  var stage = Stage { }
  var pass = 0
  var limit = history.len
  for q in rx {
    if q.op == 0 then {
      if q.index < 0 || q.index >= grants.len || grants[q.index].scope <= 0 then break
      pass = q.index
      limit = history.len
      stage = Stage { }
    }
    let reply = request grants[pass] q (ref stage) limit
    if !send tx reply || reply.op != 0 then break
  }
  0
}

-- Take both endpoints so that a failed mount promptly closes the peer port.
fn start b ref Boot, mounted std.fs.Status -> opt task int = {
  let rx = b.rx
  let tx = b.tx
  if mounted == std.fs.Ok && !membership.journal.current.pinned && !epoch_archive.active () then Some (spawn coro serve b.grants (try rx) (try tx)) else None
}

fn main boot rchan Boot = {
  var b = try recv boot
  let m = ref b.mount
  let mounted = mount m
  let worker = start (ref b) mounted
  sessions m mounted
  drop worker
}

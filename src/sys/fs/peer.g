-- The local operator names each author, subtree, birth range and direction
-- that this link can carry. The bridge sees no other record. A zero author is
-- the mount that writes that direction: this one when sending, and the mount
-- that the other end announces when pulling. An earlier mount or a third
-- author must be named exactly.
type Grant = rec
  author std.fs.Epoch,
  scope int,
  first int,
  last int,
  pulling int

type Boot = rec
  mount Mount,
  grants arr GRANTS Grant,
  rx opt rchan Frame,
  tx opt wchan Frame

-- Two directions with three more authors each fit init's boot message.
const GRANTS int = 8

const PART int = 1024
const MAX int = group_wire.HEADER + GENERATIONS * 24 + tree.NODES * (8 + copy_wire.ROW_MAX) + 255

-- Start(pass) resets the staged group. List(slot) finds the next record of
-- that pass. Read(slot, offset), Begin(serial, digest, size), Append(offset,
-- bytes) and Finish move one record. Announce names the other end's mount.
-- One response per local request. CHANGED comes by itself, in the live pass.
type Frame = rec
  op int,
  index int,
  offset int,
  size int,
  digest std.fs.Digest,
  data arr PART byte

const PULL int = 0
const SERVE int = 1
const LIVE int = 2
const CHANGED int = 1
const WITHHELD int = 2
const REFUSED int = 3

-- Every mount the other end has announced since this one started. A writer
-- that restarts still has to deliver what it saved before.
global announced buffer 16 std.fs.Epoch

fn sameepoch a std.fs.Epoch, b std.fs.Epoch -> bool = a[0] == b[0] && a[1] == b[1]

fn granted grants ref arr GRANTS Grant, pulling int, author std.fs.Epoch, scope int -> int = {
  for i in 0..GRANTS {
    let g = ref grants[i]
    if g.scope != scope || g.pulling != pulling then continue
    if g.author[0] | g.author[1] != 0 then {
      if sameepoch g.author author then return i
    } else if pulling == 0 then {
      if sameepoch epoch author then return i
    } else for known in announced {
      if sameepoch known author then return i
    }
  }
  -1
}

fn allowed grants ref arr GRANTS Grant, pulling int, slot int -> bool = granted grants pulling history[slot].stamp.epoch history[slot].grant >= 0

fn announce author std.fs.Epoch -> bool = {
  if author[0] | author[1] == 0 || sameepoch author epoch then return false
  for known in announced { if sameepoch known author then return true }
  if announced.len == 16 then return false
  push announced author
  true
}

fn description slot int -> Frame = {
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
fn publish grants ref arr GRANTS Grant, start ref Frame, bytes str, slot ref int -> std.fs.Status = {
  use std.fs
  if membership.journal.current.pinned || epoch_archive.active () then return fs.Denied
  if bytes.len < 8 || bytes.len > MAX || bytes.len != start.size || !compact.valid bytes[0..8] bytes.len || !blobs.same (sha256 bytes) start.digest then return fs.Damaged
  if !blobs.same bytes[24..40] filesystem || load int bytes 56 != start.index then return fs.Denied
  let author = try decode fs.Epoch bytes[40..56]
  let chosen = granted grants 1 author (load int bytes 64)
  if chosen < 0 then return fs.Denied
  var g = grants[chosen]
  g.author = author
  for i in 0..history.len {
    if fs.same history[i].stamp fs.Token { g.author, u64 start.index } then {
      let old = description i
      slot = i
      return if old.size == bytes.len && blobs.same old.digest start.digest then fs.Ok else fs.Conflict
    }
  }
  if history.len >= GENERATIONS then return fs.Full
  slot = history.len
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

-- A record leaves this disk only once it is durable here. Otherwise a cut
-- could forget an edit that the peer keeps, and its repeat would collide.
fn request grants ref arr GRANTS Grant, pass int, q Frame, stage ref Stage -> Frame = {
  var r = Frame { }
  match q.op {
    0 => {
      var wire = arr 24 byte
      store wire 0 (load u64 "GRDNFSI2" 0)
      store wire 8 filesystem
      r.digest = sha256 wire
      store r.data 0 epoch
      store r.data 16 filesystem
    }
    1 => {
      if q.index < 0 || q.index > history.len then return Frame { op = -1 }
      if pass != PULL then cache.settle ()
      var i = q.index
      while i < history.len && !allowed grants (if pass == PULL then 1 else 0) i { i = i + 1 }
      if i == history.len then r.index = -1 else r = description i
    }
    2 => {
      if q.index < 0 || q.index >= history.len || !allowed grants 0 q.index then return Frame { op = -1 }
      let k = key (q.index + 1)
      let size = recordread k 0 r.data[0..0]
      if q.offset < 0 || q.offset >= size then return Frame { op = -1 }
      r.size = if size - q.offset < PART then size - q.offset else PART
      if recordread k q.offset r.data[0..r.size] != size then return Frame { op = -1 }
    }
    3 => {
      if q.index < 1 || q.index > GENERATIONS || q.size < compact.HEADER || q.size > MAX || stage.start.size != 0 then return Frame { op = -1 }
      stage.start = q
      stage.bytes = buffer byte
    }
    4 => {
      if stage.start.size == 0 || q.offset != stage.bytes.len || q.size < 1 || q.size > PART || q.size > stage.start.size - stage.bytes.len then return Frame { op = -1 }
      for c in q.data[0..q.size] { push stage.bytes c }
    }
    5 => {
      if stage.start.size == 0 then return Frame { op = -1 }
      var slot = -1
      let result = publish grants (ref stage.start) stage.bytes slot
      r.index = slot
      if result == std.fs.Missing then {
        print "fspeer: group " stage.start.index " waits for an ancestor\n"
        r.op = WITHHELD
      } else if result != std.fs.Ok then {
        print "fspeer: refused group " stage.start.index "\n"
        r.op = REFUSED
      }
      stage.start = Frame { }
      trim stage.bytes
    }
    6 => if !announce (try decode std.fs.Epoch q.data[0..16]) then return Frame { op = -1 }
    _ => return Frame { op = -1 }
  }
  r
}

-- An operator names a mount by this word in a later link's grants.
fn introduce = {
  var name = buffer 32 byte
  for word in epoch {
    for i in 0..16 { push name "0123456789abcdef"[int (word >> u64 (60 - 4 * i) & 15)] }
  }
  print "fspeer: this mount writes as " name "\n"
}

-- In the live pass a sleeping bridge hears of each new generation once. A
-- record it just delivered counts as heard, since its reply names the slot.
fn serve grants arr GRANTS Grant, rx rchan Frame, tx wchan Frame -> int = {
  introduce ()
  var known = grants
  var stage = Stage { }
  var pass = PULL
  var heard = 0
  loop {
    if pass == LIVE && history.len != heard then {
      heard = history.len
      if !send tx Frame { op = CHANGED } then break
    }
    let next = nextchange (ref turn)
    var asked = Frame { op = -1 }
    var woken = false
    select {
      recv next _ => woken = true
      recv rx message => if let q = message then asked = q
    }
    if woken then continue
    if asked.op < 0 then break
    if asked.op == 0 then {
      if asked.index < PULL || asked.index > LIVE then break
      pass = asked.index
      stage = Stage { }
    }
    let before = history.len
    let reply = request known pass asked (ref stage)
    if asked.op == 5 && heard == before then heard = history.len
    if !send tx reply || reply.op < 0 then break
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

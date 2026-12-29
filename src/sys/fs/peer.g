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
const MAX int = group_wire.HEADER + GENERATIONS * 24 + tree.FILES * (8 + copy_wire.ROW_MAX) + 255

-- Start(pass) resets the staged group. List(slot) finds the next record of
-- that pass. Read(slot, offset), Begin(serial, digest, size), Append(offset,
-- bytes) and Finish move one record. Announce names the other end's mount.
-- Open(slot, blob) and Load(offset) read contents that the record in that
-- slot, or a save it builds on, brought. Expect(descriptor), Add(offset, bytes)
-- and Keep store the contents that Finish found lacking, or Without says that
-- nobody has them, and the same record can Finish again. One response per
-- local request. CHANGED comes by itself in the live pass, and DURABLE once
-- every record finished so far is on this disk.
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
const BLOCKED int = 4
const LACKING int = 5
const DURABLE int = 6
const GONE int = 7

-- The latest mounts the other end has announced since this one started. A
-- writer that restarts still has to deliver what it saved before.
global announced buffer 16 std.fs.Epoch

fn sameepoch a std.fs.Epoch, b std.fs.Epoch -> bool = a[0] == b[0] && a[1] == b[1]

-- The person shared this whole filesystem, whoever wrote in it and through
-- whichever folder. Home is another writer at each start, so no list of
-- authors stays complete, and a disk that was lost gets its own old saves
-- back. The other end can then add saves in any writer's name but this
-- mount's (publish).
global whole bool

fn granted grants ref arr GRANTS Grant, pulling int, author std.fs.Epoch, scope int -> opt Grant = {
  if whole then return Some Grant { author, scope, 1, 9223372036854775807, pulling }
  for i in 0..GRANTS {
    var g = grants[i]
    if g.scope != scope || g.pulling != pulling then continue
    var named = false
    if g.author[0] | g.author[1] != 0 then named = sameepoch g.author author else if pulling == 0 then named = sameepoch epoch author else for known in announced {
      if sameepoch known author then named = true
    }
    if named then {
      g.author = author
      return Some g
    }
  }
  None
}

fn allowed grants ref arr GRANTS Grant, pulling int, slot int -> bool = {
  if let _ = granted grants pulling history[slot].stamp.epoch history[slot].grant then true else false
}

fn announce author std.fs.Epoch = {
  for known in announced { if sameepoch known author then return }
  if announced.len < 16 then push announced author else {
    for i in 1..16 { announced[i - 1] = announced[i] }
    announced[15] = author
  }
}

-- A record is stored as its author wrote it, whoever that was. This mark
-- beside the records says that a mount was another device's. A request ID
-- belongs to the device that made the request, which looks for its receipt
-- after a restart too, as another mount.
fn markof author std.fs.Epoch -> arr 24 byte = {
  var bytes = arr 24 byte
  store bytes 0 (load u64 "GRDNFAR1" 0)
  store bytes 8 author
  bytes
}

-- The marked mounts, read once as the journal is replayed.
global others buffer GENERATIONS std.fs.Epoch

fn elsewhere author std.fs.Epoch -> bool = {
  for other in others { if sameepoch other author then return true }
  false
}

fn marked author std.fs.Epoch -> std.fs.Status = {
  let expected = markof author
  var bytes = arr 24 byte
  let n = recordread (sha256 expected) 0 bytes
  if n == -66 then return std.fs.Missing
  if n < 0 then return status (blobs.failure n)
  if n == bytes.len && blobs.same bytes expected then std.fs.Ok else std.fs.Damaged
}

-- Look for the author's mark when the last record replayed is its first here.
-- One that can't be read fails the mount, as a record does. The receipts of
-- that author would be wrong either way.
fn recall author std.fs.Epoch -> std.fs.Status = {
  use std.fs
  for i in 0..history.len - 1 { if sameepoch history[i].stamp.epoch author then return fs.Ok }
  let known = marked author
  if known == fs.Missing then return fs.Ok
  if known == fs.Ok then push others author
  known
}

-- Mark the author of a received record before the first one is written. What
-- this device wrote on an earlier mount can come back to it, and one with
-- records here already is not marked. The mark is queued before the record,
-- so a power cut can't leave the record alone.
fn mark author std.fs.Epoch -> std.fs.Status = {
  use std.fs
  if sameepoch author epoch || elsewhere author then return fs.Ok
  for past in history { if sameepoch past.stamp.epoch author then return fs.Ok }
  if others.len == GENERATIONS then return fs.Full
  let known = marked author
  if known != fs.Ok then {
    if known != fs.Missing then return known
    let bytes = markof author
    let staged = cache.stage bytes.len
    if staged < 0 then return status (blobs.failure staged)
    let wrote = cache.write 0 bytes
    if wrote < 0 then {
      assert recordfinish "" == 0
      return status (blobs.failure wrote)
    }
    let commit = cache.publish (sha256 bytes)
    if commit < 0 then return status (blobs.failure commit)
  }
  push others author
  fs.Ok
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
  var form = arr 4 byte
  if blobs.same header "GRDNFIL9" && recordread k (size - 4) form != size then return Frame { op = -1 }
  if !blobs.same header "GRDNFIL8" && load u32 form 0 != 8 then item.data[0] = 1
  item
}

-- Admission can intern external alias domains while interpreting a record.
fn publish grants ref arr GRANTS Grant, start ref Frame, bytes str, slot ref int -> std.fs.Status = {
  use std.fs
  if membership.journal.current.pinned || epoch_archive.active () then return fs.Denied
  if bytes.len < 8 || bytes.len > MAX || bytes.len != start.size || !compact.valid bytes[0..8] bytes.len || !blobs.same (sha256 bytes) start.digest then return fs.Damaged
  if !blobs.same bytes[24..40] filesystem || load int bytes 56 != start.index then return fs.Denied
  let author = try decode fs.Epoch bytes[40..56]
  let g = if let known = granted grants 1 author (load int bytes 64) then known else return fs.Denied
  for i in 0..history.len {
    if fs.same history[i].stamp fs.Token { g.author, u64 start.index } then {
      let old = description i
      slot = i
      return if old.size == bytes.len && blobs.same old.digest start.digest then fs.Ok else fs.Conflict
    }
  }
  if sameepoch author epoch then return fs.Denied
  if forgone && !collection.active then return fs.Damaged
  if history.len >= GENERATIONS then return fs.Full
  slot = history.len
  group_wire.receive g bytes
}

-- Contents travel only for a record that brought them, or that builds on a save
-- that did. The receiver takes only those its last Finish asked for, and keeps
-- no more than one of them open. It keeps none that would take the room for
-- closing a branch.
--
-- Everything this record needs that is not here, each once. One admission
-- finds all of it, as admitting a large record is slow. A new branch can need
-- what many imports brought.
global needs buffer std.fs.Digest

-- The peer has answered this many of them. It sent them, or gave them up with a
-- closed branch. Later saves follow the record, so it is taken without those,
-- as it is there. The next one is the only one it may send.
global answered int

-- The peer gave up some of them.
global forgone bool

global unstored bool
global incoming blobs.Pin
global received int
global outgoing opt blobs.Pin

-- A sweep must not take what is going out or what a record waits for.
fn using id std.fs.Digest -> bool = {
  if let open = outgoing then if blobs.same open.id id then return true
  retention.listed needs id
}

-- A damaged copy here cannot be replaced by a good one.
fn missing id std.fs.Digest -> bool = {
  let status = (blobs.descriptor id id).status
  if status == blobs.Ok then return false
  if status != blobs.Unavailable then unstored = true
  true
}

-- Does the record still have to wait for these contents? Then ask for them.
fn needed id std.fs.Digest -> bool = {
  if retention.listed needs[0..answered] id || !missing id then return false
  if !retention.listed needs[answered..needs.len] id then push needs id
  true
}

-- Are some files' contents not here? A save becomes visible only when all of
-- it can be read.
fn lacking c ref publication.Command -> bool = {
  if sameepoch c.stamp.epoch epoch then return false
  if let _ = c.inlinebody then return false
  var short = false
  for row in copies.rows { if std.fs.hasblob row.info && needed row.info.blob then short = true }
  short
}

-- Does a branch show earlier saves whose contents this device gave up?
fn incomplete shown ref views.Groups -> bool = {
  var short = false
  let _ = retention.gap shown { id =>
    if needed id then short = true
    true
  }
  short
}

-- Who wrote the record that brought this group.
fn authorof i int -> std.fs.Token = {
  let g = ref publication.groups[i]
  var author = publication.token g.edit.stamp
  if collection.catalogued g.edit.stamp then author.serial = author.serial ^ collection.CATALOG
  author
}

-- May the peer have the contents that this group brought?
fn given grants ref arr GRANTS Grant, i int -> bool = {
  let author = authorof i
  for slot in 0..history.len {
    if std.fs.same history[slot].stamp author then return allowed grants 0 slot
  }
  false
}

-- The descriptor of these contents, if the record in this slot brought them
-- or builds on a save that did, for a branch to be complete. The peer needs
-- that save before this record, and a grant for it too. A rename or a new
-- type repeats a descriptor that another save brought, and gives nothing. A
-- peer asks for empty contents too. The record's own are the likely question.
fn named grants ref arr GRANTS Grant, slot int, id std.fs.Digest -> opt std.fs.BlobInfo = {
  var needs = views.Groups { }
  for i in 0..publication.groups.len {
    if !std.fs.same (authorof i) history[slot].stamp then continue
    let g = ref publication.groups[i]
    let listing = collection.catalogued g.edit.stamp
    if !listing && collection.active then retention.keep needs i else retention.set needs i true
    if listing then {
      for k in g.start..g.start + g.count {
        if let tips = revision.named publication.facts[k].fields.body then retention.hold tips needs
      }
    }
  }
  for i in 0..publication.groups.len {
    let j = publication.groups.len - 1 - i
    if !retention.has (ref needs) j then continue
    let g = ref publication.groups[j]
    for k in g.start..g.start + g.count {
      let f = ref publication.facts[k]
      let bytes = f.fields.body.bytes
      if bytes.len == blobs.HEADER && resolver.same f.fields.body.stamp g.edit.stamp && blobs.same (sha256 bytes) id && given grants j then return decode std.fs.BlobInfo bytes
    }
  }
  None
}

-- Only a closed branch loses contents. Any other loss is damage.
fn givenup d std.fs.BlobInfo -> bool = {
  if !collection.active then return false
  var kept = retention.selected ()
  !retention.named d kept
}

-- Verify all of a file before the first part goes out: a damaged one refuses
-- this record and not the link.
fn openbody grants ref arr GRANTS Grant, slot int, id std.fs.Digest, r ref Frame = {
  outgoing = None
  r.op = REFUSED
  if slot < 0 || slot >= history.len || !allowed grants 0 slot then return
  let d = if let known = named grants slot id then known else return
  let found = blobs.openlive id { true }
  if found.status == blobs.Unavailable && givenup d then r.op = GONE
  if found.status != blobs.Ok then return
  r.op = 0
  r.size = load int found.pin.descriptor 8
  std.blit r.data[0..64] found.pin.descriptor
  outgoing = Some found.pin
}

fn expect d std.fs.BlobInfo -> bool = {
  let id = sha256 d
  if answered == needs.len || !blobs.same id needs[answered] || !blobs.same d[0..8] "GRDNBLB1" then return false
  incoming = blobs.Pin { id, d, false }
  received = 0
  unstored = cache.adopt transfer.FETCH_SLOT 0 < 0 || collection.active && retention.reserve () < 0
  true
}

-- Give the space of an unfinished draft back at once.
fn abandon = {
  unstored = true
  let _ = cache.adopt transfer.FETCH_SLOT 0
}

fn add offset int, bytes str -> bool = {
  if offset != received || bytes.len > load int incoming.descriptor 8 - received then return false
  if !unstored && cache.edit transfer.FETCH_SLOT (blobs.HEADER + offset) bytes < 0 then abandon ()
  received = received + bytes.len
  true
}

-- Hashing yields, so a large file does not stop this end's own programs.
fn seal size int, created int, modified int -> bool = {
  if size == 0 then {
    if blobs.begin 0 != blobs.Ok then return false
    return (blobs.finishchecked created modified false incoming.id).status == blobs.Ok
  }
  let checked, retained = blobs.preparestored transfer.FETCH_SLOT size created modified false {
    true
  }
  if checked.status != blobs.Ok || !blobs.same checked.pin.id incoming.id then return false
  if retained then return cache.adopt transfer.FETCH_SLOT 0 >= 0
  if blobs.adopt transfer.FETCH_SLOT size != blobs.Ok then return false
  (blobs.install checked.pin false).status == blobs.Ok
}

-- The barrier after the record's own commit covers these bytes. If they
-- cannot be kept, the record's next offer finds no room. A close can have
-- spent the reserve while the parts came.
fn keep -> bool = {
  let d = incoming.descriptor
  let size = load int d 8
  if received != size then return false
  if !unstored && (collection.active && retention.reserve () < 0 || !seal size (load int d 16) (load int d 24)) then abandon ()
  if !unstored then {
    answered = answered + 1
    retention.returned d
  }
  incoming = blobs.Pin { }
  received = 0
  true
}

-- Ask for the next of them that is still not here, if it can be kept. One of
-- this end's own programs can have saved it meanwhile.
fn asks r ref Frame -> bool = {
  while answered < needs.len && !missing needs[answered] { answered = answered + 1 }
  if answered == needs.len || unstored then return false
  r.op = LACKING
  r.digest = needs[answered]
  true
}

-- The next record needs something else.
fn settled = {
  trim needs
  answered = 0
  forgone = false
  unstored = false
}

type Stage = rec start Frame, bytes buffer byte

-- A record leaves this disk only once it is durable here. Otherwise a cut
-- could forget an edit that the peer keeps, and its repeat would collide.
fn request grants ref arr GRANTS Grant, pass int, q Frame, stage ref Stage -> Frame = {
  use std.fs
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
      var i = q.index
      while i < history.len && !allowed grants (if pass == PULL then 1 else 0) i { i = i + 1 }
      if i == history.len then r.index = -1 else {
        if pass != PULL then cache.settle ()
        r = description i
      }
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
      if q.index < 1 || q.index > GENERATIONS || q.size < compact.HEADER || q.size > MAX || stage.bytes.len < stage.start.size then return Frame { op = -1 }
      stage.start = q
      stage.bytes = buffer byte
      settled ()
    }
    4 => {
      if stage.start.size == 0 || q.offset != stage.bytes.len || q.size < 1 || q.size > PART || q.size > stage.start.size - stage.bytes.len then return Frame { op = -1 }
      for c in q.data[0..q.size] { push stage.bytes c }
    }
    5 => {
      if stage.start.size == 0 then return Frame { op = -1 }
      var slot = -1
      if asks (ref r) then return r
      let result = publish grants (ref stage.start) stage.bytes slot
      r.index = slot
      if result == fs.Ok && !cache.settled then r.data[0] = 1
      if result == fs.Missing then {
        print "fspeer: group " stage.start.index " waits for an ancestor\n"
        r.op = WITHHELD
      } else if result == fs.Unavailable && asks (ref r) then return r else if result == fs.Full || result == fs.Busy || result == fs.Unavailable then {
        print "fspeer: no room yet for group " stage.start.index "\n"
        r.op = BLOCKED
      } else if result != fs.Ok then {
        print "fspeer: refused group " stage.start.index "\n"
        r.op = REFUSED
      }
      stage.start = Frame { }
      trim stage.bytes
      settled ()
    }
    7 => openbody grants q.index q.digest r
    8 => if let open = outgoing then {
      var pin = open
      let size = load int pin.descriptor 8
      if q.offset < 0 || q.offset >= size then return Frame { op = -1 }
      r.size = if size - q.offset < PART then size - q.offset else PART
      if blobs.read pin q.offset r.data[0..r.size] != blobs.Ok then return Frame { op = -1 }
      if q.offset + r.size == size then outgoing = None
    } else return Frame { op = -1 }
    9 => if stage.start.size == 0 || !expect (try decode fs.BlobInfo q.data[0..64]) then r.op = REFUSED
    10 => if q.size < 1 || q.size > PART || !add q.offset q.data[0..q.size] then return Frame { op = -1 }
    11 => if !keep () then return Frame { op = -1 }
    12 => if stage.start.size == 0 || answered == needs.len then r.op = REFUSED else {
      print "fspeer: group " stage.start.index " comes without contents that were given up\n"
      answered = answered + 1
      forgone = true
    }
    6 => announce (try decode fs.Epoch q.data[0..16])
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

-- A received record is published without waiting for the disk, so programs
-- here can read it at once. Bedrock starts its own flush within 10 ms, and
-- the drive takes about as long again. Then the barrier returns at once.
const SETTLE Duration = 25ms

-- When to wait for the received records that are not durable yet.
global due opt MonoTime

-- In the live pass a sleeping bridge hears of each new generation once. A
-- record it just delivered counts as heard, since its reply names the slot.
fn serve grants arr GRANTS Grant, rx rchan Frame, tx wchan Frame -> int = {
  introduce ()
  var known = grants
  var stage = Stage { }
  var pass = PULL
  var heard = 0
  loop {
    if let _ = due then if cache.settled then {
      due = None
      if !send tx Frame { op = DURABLE } then break
    }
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
      until due => {
        cache.settle ()
        woken = true
      }
    }
    if woken then continue
    if asked.op < 0 then break
    if asked.op == 0 then {
      if asked.index < PULL || asked.index > LIVE then break
      pass = asked.index
      cache.settle ()
      due = None
      stage = Stage { }
      settled ()
      outgoing = None
      abandon ()
      unstored = false
    }
    let before = history.len
    let reply = request known pass asked (ref stage)
    if asked.op == 5 && heard == before then heard = history.len
    if reply.op == 0 && asked.op == 5 && !cache.settled then if let _ = due then { } else due = Some (monotime () + SETTLE)
    if !send tx reply || reply.op < 0 then break
  }
  0
}

-- A program that mounts a project itself has byte channels to its transport.
type Ends = rec asks rchan arr byte, answers wchan arr byte

fn frames input rchan arr byte, output wchan Frame = {
  for bytes in input { if let q = decode Frame bytes then if !send output q then return }
}

fn packets input rchan Frame, output wchan arr byte = {
  for f in input { if !send output (encode f) then return }
}

fn attend grants arr GRANTS Grant, ends Ends = {
  let ask, asked = channel Frame 1
  let answer, answered = channel Frame 1
  let _ = spawn coro frames (clone ends.asks) ask
  let _ = spawn coro packets answered (clone ends.answers)
  let _ = serve grants asked answer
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

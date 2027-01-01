-- A tree from the host in a project of Home's own filesystem program, then
-- what one pinned revision of it costs to read a path at a time and whole.
--   python3 -B tests/pinned-scale.py
-- The host sends a command, and the answer is one line of text.
type Input = rec rx rchan arr byte, pos int, pending arr byte

const PACK u32 = 1
const KEEP u32 = 2
const ASK u32 = 3
const CAPTURE u32 = 4
const EDIT u32 = 5
const HOLD u32 = 6
const QUIT u32 = 7
const PREPARE u32 = 8
const FRAMED u32 = 9
const LOSE u32 = 10
const FIND u32 = 11

global service opt cell

-- Home keeps a session on the branch that a person has open.
global open_branch opt std.fs.Session

-- The port can split a record or join several in one message.
fn read p ref Input, dst view byte = {
  var n = 0
  while n < dst.len {
    if p.pos == p.pending.len then {
      p.pending = try recv p.rx
      p.pos = 0
    }
    var take = p.pending.len - p.pos
    if take > dst.len - n then take = dst.len - n
    std.blit dst[n..n + take] p.pending[p.pos..p.pos + take]
    p.pos = p.pos + take
    n = n + take
  }
}

fn us ticks int -> int = ticks * 1000000 / cpuHz ()

fn mounted boot int -> std.fs.Root = {
  use sys.home.drawings.volume std.fs
  var id = arr 16 byte
  std.blit id "pinned-at-scale."
  var epoch = arr 16 byte
  store epoch 0 (boot + 1)
  let tx, rx = channel fs.Attach 1
  let _, requests = channel volume.Request 1
  let _, links = channel sys.fs.peer.Ends 1
  service = spawn prog volume.main "project-1" volume.Start { rx, id, 2 + boot * sys.fs.tree.FILES, try decode fs.Epoch epoch, true, requests, links }
  fs.Root { tx }
}

fn say tx wchan arr byte, text str = {
  var line = buffer byte
  for b in text { push line b }
  push line 10
  try send tx (copy line[0..line.len])
}

fn number out ref buffer byte, name str, n int = {
  if out.len > 0 then push out 32
  for b in name { push out b }
  push out 61
  compiler.constants.number out n
}

fn digest out ref buffer byte, name str, d std.fs.Digest = {
  if out.len > 0 then push out 32
  for b in name { push out b }
  push out 61
  for b in sys.fs.shared.hex d { push out b }
}

-- One save of a folder with all under it, or of one file.
fn pack s ref std.fs.Session, data str, n u64, out ref buffer byte = {
  use std.fs
  let size = int (load u32 data 0)
  let count = int (load u32 data 4)
  var pos = 8 + size
  let path = data[8..pos]
  var p = std.fs.pack.Pack { }
  fs.pack.begin (ref p)
  for _ in 0..count {
    let parent = int (load u32 data pos) - 1
    let kind = load u32 data (pos + 4)
    let name = pos + 16
    let body = name + int (load u32 data (pos + 8))
    let end = body + int (load u32 data (pos + 12))
    let _ = if kind == 0 then fs.pack.folder (ref p) parent data[name..body] else fs.pack.file (ref p) parent data[name..body] data[body..end]
    pos = end
  }
  let started = cpuTicks ()
  let top = fs.lookup s 1
  let r = fs.pack.send s (ref p) top path (fs_client.id n)
  let _ = fs.close s top.file 0 { }
  number out "status" (int (u32 r.status))
  number out "us" (us (cpuTicks () - started))
  number out "bytes" p.bytes.len
}

fn asked revision std.fs.Digest, data str, out ref buffer byte = {
  let folder = int (load u32 data 4)
  let count = int (load u32 data 8)
  var pos = 12 + int (load u32 data 0)
  let started = cpuTicks ()
  let status, s = pinned_reads.grant (ref pinned_rules.root) revision data[pos..pos + folder]
  let granted = cpuTicks ()
  number out "pin" (int (u32 status))
  number out "pin_us" (us (granted - started))
  if status != std.fs.Ok then return
  pos = pos + folder
  var l = pinned_rules.link (try s)
  var seen = pinned_rules.Seen { }
  var codes = buffer byte
  for _ in 0..count {
    let want = load u32 data pos
    let end = pos + 8 + int (load u32 data (pos + 4))
    let path = data[pos + 8..end]
    pos = end
    var offset = 0
    loop {
      var a = pinned_rules.ask (ref l) (if want == 0 then pinned_reads.Look else if want == 1 then pinned_reads.Read else pinned_reads.List) path offset
      pinned_rules.note (ref seen) (ref a)
      if offset == 0 then push codes (byte (97 + int (u32 a.status)))
      offset = offset + a.count
      if a.status != std.fs.Ok || want == 0 || a.count == 0 || want == 1 && offset >= a.size then break
    }
  }
  let c = pinned_rules.finish l
  number out "us" (us (cpuTicks () - granted))
  number out "looks" c.looks
  number out "absent" c.absent
  number out "reads" c.reads
  number out "bytes" c.bytes
  number out "lists" c.lists
  number out "entries" c.entries
  number out "trips" c.trips
  digest out "chain" seen.chain
  push out 32
  for b in "codes=" { push out b }
  for b in codes { push out b }
}

-- What a named run of the project reads today (sys.home.versions.worker).
type Captured = rec pin std.fs.Status, status std.fs.Status, pin_us int, us int, size int, id std.fs.Digest, files int, entries int, at_ buffer 1024 byte

fn whole port wchan std.fs.Attach, revision std.fs.Digest, reply wchan Captured = {
  var root = std.fs.Root { port }
  let started = cpuTicks ()
  let status, grant = std.fs.exact (ref root) revision
  let granted = cpuTicks ()
  var c = Captured { pin = status, pin_us = us (granted - started) }
  if status == std.fs.Ok then {
    var s = try grant
    var out = buffer byte
    c.status = sys.review.project.inputs (ref s) true (ref out)
    c.us = us (cpuTicks () - granted)
    c.size = out.len
    c.id = sha256 out
    c.files = sys.review.project.order.len
    c.entries = sys.review.project.entries.len
    for b in sys.review.project.stopped { push c.at_ b }
  }
  let _ = send reply c
}

fn captured revision std.fs.Digest, out ref buffer byte = {
  let reply, answers = channel Captured 1
  let worker = try spawn cell whole (clone pinned_rules.root.tx) revision reply
  let c = try recv answers
  let _ = await worker
  number out "pin" (int (u32 c.pin))
  number out "pin_us" c.pin_us
  number out "status" (int (u32 c.status))
  number out "us" c.us
  number out "size" c.size
  number out "files" c.files
  number out "entries" c.entries
  digest out "id" c.id
  if c.at_.len > 0 then {
    for b in " at=" { push out b }
    for b in c.at_ { push out b }
  }
}

type Job = rec port wchan std.fs.Attach, revision std.fs.Digest, folder buffer 64 byte, program buffer 128 byte

-- A program's records from a pinned folder. This and the next have a cell
-- each, since together they would need more growable values than one has.
fn prepared jobs rchan Job, reply wchan Prepared = {
  let job = try recv jobs
  var root = std.fs.Root { clone job.port }
  var p = Prepared { }
  let started = cpuTicks ()
  let status, grant = pinned_reads.grant (ref root) job.revision job.folder
  p.pin = status
  p.read_us = us (cpuTicks () - started)
  if status == std.fs.Ok then p.out = pinned_prepare.pinned (try grant) job.program
  p.us = us (cpuTicks () - started) - p.read_us
  let _ = send reply p
}

-- The same from the whole capture that a run reads today.
fn framed jobs rchan Job, reply wchan Prepared = {
  let job = try recv jobs
  var root = std.fs.Root { clone job.port }
  var p = Prepared { }
  let started = cpuTicks ()
  let status, grant = std.fs.exact (ref root) job.revision
  p.pin = status
  if status == std.fs.Ok then {
    var s = try grant
    var files = buffer byte
    p.out.status = sys.review.project.inputs (ref s) true (ref files)
    p.read_us = us (cpuTicks () - started)
    if p.out.status == std.fs.Ok then p.out = pinned_prepare.framed files job.program
  }
  p.us = us (cpuTicks () - started) - p.read_us
  let _ = send reply p
}

-- read_us is the capture, or the pin alone. us is what follows.
type Prepared = rec pin std.fs.Status, read_us int, us int, out pinned_prepare.Outcome

fn prepare revision std.fs.Digest, data str, capture bool, out ref buffer byte = {
  let reply, answers = channel Prepared 1
  let first = 8 + int (load u32 data 0)
  let second = first + int (load u32 data 4)
  var folder = buffer 64 byte
  for b in data[first..second] { push folder b }
  var program = buffer 128 byte
  for b in data[second..data.len] { push program b }
  let send_job, jobs = channel Job 1
  try send send_job Job { clone pinned_rules.root.tx, revision, folder, program }
  let worker = if capture then try spawn cell framed jobs reply else try spawn cell prepared jobs reply
  var got = Prepared { }
  if let p = recv answers then got = p else got.out.status = std.fs.Damaged
  let _ = await worker
  let o = ref got.out
  number out "pin" (int (u32 got.pin))
  number out "status" (int (u32 o.status))
  number out "ok" (if o.ok then 1 else 0)
  number out (if capture then "capture_us" else "pin_us") got.read_us
  number out "us" got.us
  number out "size" o.size
  number out "listed" o.listed
  number out "reads" o.files
  number out "bytes" o.bytes
  number out "tokens" o.tokens
  number out "assets" o.assets
  number out "trips" o.trips
  number out "calls" o.calls
  number out "steps" o.steps
  number out "guesses" o.guesses
  number out "passed" o.passed
  digest out "root" o.root
  digest out "inputs" o.inputs
  if o.why.len > 0 then {
    for b in " why=" { push out b }
    for b in o.why { push out (if b <= 32 then 95 else b) }
  }
}

-- Whether the folder has a file with a Blob ID, by asking about every entry,
-- as today's capture does. No bytes are read.
global todo buffer 4096 int

fn find revision std.fs.Digest, id str, out ref buffer byte = {
  use std.fs
  let started = cpuTicks ()
  let status, grant = pinned_reads.grant (ref pinned_rules.root) revision "src"
  assert status == fs.Ok
  var s = try grant
  trim todo
  push todo 0
  var at_ = 0
  var seen = 0
  var found = 0
  while at_ < todo.len {
    var dir = fs.any ()
    if at_ > 0 then {
      let held = fs.lookup (ref s) todo[at_]
      assert held.status == fs.Ok
      dir = held.file
    }
    let list = fs.list (ref s) dir
    assert list.status == fs.Ok
    loop {
      let row = fs.next (ref s) list.file
      if row.status == fs.End then break
      assert row.status == fs.Ok
      seen = seen + 1
      if fs.hasblob row.info then {
        let own = sha256 (fs.blobinfo (load int row.info.descriptor 8) 0 0 (try decode fs.Digest row.info.descriptor[32..64]))
        if std.ap.equal (std.base58.encode own) id then found = found + 1
      } else push todo row.info.file
      let _ = fs.close (ref s) row.file 0 { }
    }
    let _ = fs.close (ref s) list.file 0 { }
    if at_ > 0 then {
      let _ = fs.close (ref s) dir 0 { }
    }
    at_ = at_ + 1
  }
  number out "us" (us (cpuTicks () - started))
  number out "seen" seen
  number out "found" found
}

-- The filesystem's cell ends between two questions. Nothing is absent then.
fn lose revision std.fs.Digest, data str, out ref buffer byte = {
  let status, s = pinned_reads.grant (ref pinned_rules.root) revision "src"
  assert status == std.fs.Ok
  let again, other = pinned_reads.grant (ref pinned_rules.root) revision "src"
  assert again == std.fs.Ok
  var l = pinned_rules.link (try s)
  let before = pinned_rules.ask (ref l) pinned_reads.Look data 0
  -- A preparation loses it too, after its first listing.
  let cut = pinned_prepare.watched (try other) "tests.greeting.main" { n => if n == 2 then service = None }
  number out "cut" (int (u32 cut.status))
  number out "calls" cut.calls
  let after = pinned_rules.ask (ref l) pinned_reads.Look data 0
  let absent = pinned_rules.ask (ref l) pinned_reads.Look "no_such_file.g" 0
  let listed = pinned_rules.ask (ref l) pinned_reads.List "" 0
  number out "before" (int (u32 before.status))
  number out "after" (int (u32 after.status))
  number out "absent" (int (u32 absent.status))
  number out "listed" (int (u32 listed.status))
}

fn perform s ref std.fs.Session, op u32, n u64, data str, out ref buffer byte = {
  use std.fs
  let started = cpuTicks ()
  match op {
    PACK | EDIT | KEEP => {
      let status, trunk = fs.branch (ref pinned_rules.root) fs.MAIN
      assert status == fs.Ok
      var t = try trunk
      number out "branch_us" (us (cpuTicks () - started))
      if op == PACK then pack (ref t) data n out else if op == KEEP then digest out "revision" (pinned_rules.keep s data (ref t) n) else {
        let size = int (load u32 data 0)
        let path = data[4..4 + size]
        let before = fs.open (ref t) path fs.READ (fs.any ())
        assert before.status == fs.Ok && (fs.close (ref t) before.file 0 { }).status == fs.Ok
        let after = sys.review.project.saved (ref t) path before.info.revision data[4 + size..data.len]
        number out "status" (int (u32 after.status))
        number out "us" (us (cpuTicks () - started))
      }
    }
    ASK => asked (pinned_rules.kept s data[12..12 + int (load u32 data 0)]) data out
    PREPARE => prepare (pinned_rules.kept s data[8..8 + int (load u32 data 0)]) data false out
    FRAMED => prepare (pinned_rules.kept s data[8..8 + int (load u32 data 0)]) data true out
    LOSE => lose (pinned_rules.kept s "One") data out
    FIND => find (pinned_rules.kept s "One") data out
    CAPTURE => captured (pinned_rules.kept s data) out
    HOLD => {
      open_branch = None
      if data.len > 0 then {
        let status, trunk = fs.branch (ref pinned_rules.root) fs.MAIN
        number out "status" (int (u32 status))
        open_branch = trunk
      }
      number out "us" (us (cpuTicks () - started))
    }
    _ => panic "pinned: unknown command"
  }
}

fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = Input { rx = rx }
  say (clone tx) "ready"
  var header = arr 12 byte
  read (ref stream) header
  let started = cpuTicks ()
  pinned_rules.root = mounted (int (load u32 header 4))
  fs_project_branches.root = std.fs.Root { clone pinned_rules.root.tx }
  var s = fs_client.connected (ref pinned_rules.root)
  var line = buffer byte
  number (ref line) "mount_us" (us (cpuTicks () - started))
  say (clone tx) line
  loop {
    read (ref stream) header
    let op = load u32 header 0
    if op == QUIT then break
    let size = int (load u32 header 8)
    let memory = try memcreate ((size + 4096) / 4096 * 4096)
    let bytes = try map memory
    read (ref stream) bytes[0..size]
    trim line
    perform (ref s) op (u64 (load u32 header 4)) bytes[0..size] (ref line)
    say (clone tx) line
  }
  print "pinned: scale done\n"
}

-- One device of the replica explorer (docs/sim.md, "Replicas"): the
-- production filesystem service over a journal of its own, and clients in
-- the same cell that do what tests/sim/replicas.c says. A command is a
-- record read under a reserved key, which waits until there is one. What is
-- printed until the next read is the answer: a status, then details.
type Command = rec
  op int,
  a int,
  b int,
  c int,
  number int,
  len int,
  data arr 208 byte

const COMMAND int = 256

const NAMES int = 5

global root std.fs.Root

-- What a person keeps open while other things happen.
global held arr 2 std.fs.Session

-- The file that a person has open for writing in each.
global edits arr 2 std.fs.Token

-- The place that a copy from another project has been promised in each.
global places arr 2 std.fs.Token

fn reserved tag byte -> arr 32 byte = {
  var key = arr 32 byte
  for i in 0..32 { key[i] = tag }
  key
}

fn name i int -> str = match i % NAMES {
  0 => "Main"
  1 => "Anna"
  2 => "Ben"
  3 => "Cleo"
  _ => "Dee"
}

fn path i int -> str = match i {
  0 => "a"
  1 => "b"
  2 => "c"
  3 => "d/a"
  4 => "d/b"
  5 => "e/a"
  6 => "d"
  _ => "e"
}

fn id c ref Command -> std.fs.RequestId = std.fs.RequestId { 17, u64 c.number }

fn done r std.fs.Result = { print (int (u32 r.status)) " " r.info.file "\n" }
fn failed s std.fs.Status = { print (int (u32 s)) " 0\n" }

fn token t std.fs.Token = {
  if t.serial & sys.fs.collection.CATALOG != 0 then print "c"
  print t.epoch[0] "." t.epoch[1] "." (t.serial & 0xFFFFFFFF)
}

fn revision bytes str = {
  if bytes.len == 0 then print "-"
  for b in bytes {
    let digits = "0123456789abcdef"
    print digits[int b / 16..int b / 16 + 1] digits[int b % 16..int b % 16 + 1]
  }
}

fn starts a str, b str -> bool = a.len >= b.len && sys.fs.blobs.same a[0..b.len] b

fn catalogue -> std.fs.Status, opt std.fs.Session = {
  let status, s = std.fs.session (ref root)
  return status, s
}

-- Names from NAMES on are for the branches that two devices named alike.
fn entry s ref std.fs.Session, which int -> std.fs.Result = {
  use std.fs
  let wanted = name which
  if which < NAMES then return fs.open s wanted fs.READ (fs.any ())
  let l = fs.list s (fs.any ())
  if l.status != fs.Ok then return l
  loop {
    let r = fs.next s l.file
    if r.status != fs.Ok then {
      let _ = fs.close s l.file 0 { }
      return fs.Result { status = fs.Missing }
    }
    if r.count > wanted.len && starts r.data[0..r.count] wanted then {
      let _ = fs.close s l.file 0 { }
      return fs.Result { fs.Ok, r.file, r.info }
    }
    let _ = fs.close s r.file 0 { }
  }
  l
}

-- A filesystem without branches has one tree, at its root. It is Main here.
fn view which int -> std.fs.Status, opt std.fs.Session = {
  use std.fs
  if !sys.fs.collection.active then {
    if which != 0 then return fs.Missing, None
    let mounted, whole = catalogue ()
    return mounted, whole
  }
  let status, port = catalogue ()
  if status != fs.Ok then return status, None
  var s = try port
  let e = entry (ref s) which
  if e.status != fs.Ok then return e.status, None
  let opened, shown = fs.branch (ref root) e.info.file
  return opened, shown
}

-- A body tells which save wrote it. An odd one is too long for its record.
fn body value int -> buffer 256 byte = {
  var bytes = buffer 256 byte
  push bytes 118
  var digits = buffer 20 byte
  var n = value
  loop {
    push digits (byte (48 + n % 10))
    n = n / 10
    if n == 0 then break
  }
  for i in 0..digits.len { push bytes digits[digits.len - 1 - i] }
  if value % 2 == 1 then while bytes.len < 200 { push bytes 46 }
  bytes
}

fn write s ref std.fs.Session, f std.fs.Token, bytes str -> std.fs.Status = {
  var off = 0
  while off < bytes.len {
    let n = if bytes.len - off < std.fs.CHUNK then bytes.len - off else std.fs.CHUNK
    let status, _ = std.fs.write s f off bytes[off..off + n]
    if status != std.fs.Ok then return status
    off = off + n
  }
  std.fs.Ok
}

-- All of a saved file is what was written there.
fn written bytes str = {
  var value = 0
  for b in bytes[1..bytes.len] {
    if b < 48 || b > 57 then break
    value = value * 10 + int b - 48
  }
  if !sys.fs.blobs.same bytes (body value) then panic "a file has other contents than were saved"
}

fn put s ref std.fs.Session, w std.fs.Result, bytes str, request std.fs.RequestId -> std.fs.Result = {
  use std.fs
  if w.status != fs.Ok then return w
  let wrote = write s w.file bytes
  if wrote != fs.Ok then {
    let _ = fs.close s w.file fs.DISCARD ({ })
    return fs.Result { status = wrote }
  }
  fs.close s w.file fs.SYNC request
}

fn save s ref std.fs.Session, c ref Command = {
  use std.fs
  let w = fs.open s (path c.b) fs.WRITE (fs.any ())
  done (put s w (body c.c) (id c))
}

-- A file is open for writing until it is saved, or its session ends.
fn edit c ref Command = {
  use std.fs
  let s = ref held[c.a]
  if !fs.same edits[c.a] (fs.any ()) then { let _ = fs.close s edits[c.a] fs.DISCARD ({ }) }
  let w = fs.open s (path c.b) (if c.op == 27 then fs.WRITE + fs.EXCLUSIVE else fs.WRITE) (fs.any ())
  edits[c.a] = w.file
  done w
}

fn finished c ref Command = {
  use std.fs
  let s = ref held[c.a]
  let r = put s (fs.Result { file = edits[c.a] }) (body c.c) (id c)
  if r.status != fs.Ok then { let _ = fs.close s edits[c.a] fs.DISCARD ({ }) }
  edits[c.a] = fs.any ()
  done r
}

fn change s ref std.fs.Session, c ref Command = {
  use std.fs
  let source = fs.open s (path c.b) fs.READ (fs.any ())
  if source.status != fs.Ok then return failed source.status
  if c.op == 6 then return done (fs.delete s source.file (id c))
  if c.op == 9 then {
    let f = fs.open s (path c.b) fs.EDIT_INFO (fs.any ())
    if f.status != fs.Ok then return failed f.status
    var kind = buffer 255 byte
    for b in body (2 * c.c) { push kind b }
    let r = fs.setinfo s f.file (fs.Kind { kind })
    if r.status != fs.Ok then return failed r.status
    return done (fs.close s f.file fs.SYNC (id c))
  }
  let top = fs.lookup s 1
  if top.status != fs.Ok then return failed top.status
  done (if c.op == 7 then fs.move s source top (path c.c) 0 (id c) else fs.copyat s source top (path c.c) 0 (id c))
}

-- A file or folder goes from one branch to the same place in another.
fn bring c ref Command = {
  use std.fs
  let shown, a = view c.a
  if shown != fs.Ok then return failed shown
  let opened, b = view c.c
  if opened != fs.Ok then return failed opened
  var left = try a
  var right = try b
  let source = fs.open (ref left) (path c.b) fs.READ (fs.any ())
  if source.status != fs.Ok then return failed source.status
  let top = fs.lookup (ref right) 1
  if top.status != fs.Ok then return failed top.status
  done (fs.copybetween (ref left) source (ref right) top (path c.b) 0 (id c))
}

-- std.fs.copybetween in its three steps, since the other project is in another
-- process. Other things happen here while a copy is on its way.
fn place c ref Command = {
  use std.fs
  let s = ref held[c.a]
  if !fs.same places[c.a] (fs.any ()) then { let _ = fs.close s places[c.a] fs.DISCARD ({ }) }
  places[c.a] = fs.any ()
  let top = fs.lookup s 1
  if top.status != fs.Ok then return failed top.status
  let r = fs.call s { op = fs.COPY_PREPARE, destination = top.file, filesystem = top.info.filesystem, request = id c, path = path c.b }
  let _ = fs.close s top.file 0 { }
  if r.status == fs.Ok then places[c.a] = r.file
  print (int (u32 r.status)) " " r.info.file " "
  revision (encode r.file)
  print "\n"
}

fn packet c ref Command = {
  use std.fs
  let shown, a = view 0
  if shown != fs.Ok then return failed shown
  var s = try a
  let source = fs.open (ref s) (path c.b) fs.READ (fs.any ())
  if source.status != fs.Ok then return failed source.status
  var r = fs.call (ref s) { op = fs.COPY_EXPORT, file = source.file, filesystem = source.info.filesystem, expected = try decode fs.Token c.data[0..24] }
  print (int (u32 r.status)) " 0 "
  if let m = r.memory then if let bytes = map m then revision bytes[0..r.count]
  print "\n"
}

fn arrived c ref Command = {
  use std.fs
  let bytes = far c.b
  let gift = try memcreate 65536
  {
    let there = try map gift
    std.blit there[0..bytes.len] bytes
  }
  let r = fs.call (ref held[c.a]) { op = fs.COPY_IMPORT, file = places[c.a], request = id c, memory = Some gift, count = bytes.len }
  places[c.a] = fs.any ()
  print (int (u32 r.status)) " " r.info.file "\n"
}

fn catalogued c ref Command = {
  use std.fs
  let status, port = catalogue ()
  if status != fs.Ok then return failed status
  var s = try port
  if c.op == 2 then {
    let w = fs.open (ref s) (name c.a) (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    return done (put (ref s) w c.data[0..c.len] (id c))
  }
  let e = entry (ref s) c.a
  if e.status != fs.Ok then return failed e.status
  match c.op {
    3 => done (fs.publish (ref s) (fs.FileRef { e.info.filesystem, e.info.file }) (try decode fs.Digest c.data[0..32]) c.data[32..c.len] (id c))
    4 => done (fs.delete (ref s) e.file (id c))
    5 => {
      let shelf = fs.lookup (ref s) 1
      done (fs.move (ref s) e shelf (name c.b) fs.EXCLUSIVE (id c))
    }
    10 => {
      let shown, bytes = fs.selected (ref s) e.info.file
      print (int (u32 shown)) " " e.info.file " "
      revision bytes
      print "\n"
    }
    _ => panic "no such catalogue command"
  }
}

-- Both ends of a paired link, one frame at a time (sys.fs.peer). The bytes
-- of a far record or file wait under a reserved key.
fn far size int -> buffer byte = {
  var bytes = buffer byte
  for _ in 0..size { push bytes 0 }
  assert recordread (reserved 0xFE) 0 bytes == size
  bytes
}

fn parts op int, bytes str, grants ref arr sys.fs.peer.GRANTS sys.fs.peer.Grant, taking ref sys.fs.peer.Stage = {
  use sys.fs.peer
  var off = 0
  while off < bytes.len {
    var q = peer.Frame { op = op, offset = off, size = if bytes.len - off < peer.PART then bytes.len - off else peer.PART }
    std.blit q.data[0..q.size] bytes[off..off + q.size]
    assert (peer.request grants peer.LIVE q taking).op == 0
    off = off + q.size
  }
}

-- What the pair of the record's author and this device would hold.
fn pulls c ref Command -> arr sys.fs.peer.GRANTS sys.fs.peer.Grant = {
  sys.fs.peer.whole = c.len == 0
  var grants = arr sys.fs.peer.GRANTS sys.fs.peer.Grant
  grants[0] = sys.fs.peer.Grant { try decode std.fs.Epoch c.data[0..16], c.number, c.b, c.c, 1 }
  grants
}

fn finish grants ref arr sys.fs.peer.GRANTS sys.fs.peer.Grant, taking ref sys.fs.peer.Stage = {
  let r = sys.fs.peer.request grants sys.fs.peer.LIVE ({ op = 5 }) taking
  print r.op " "
  if r.op == sys.fs.peer.LACKING then {
    print "0 "
    revision r.digest
  } else room ()
  print "\n"
}

fn deliver c ref Command, taking ref sys.fs.peer.Stage = {
  use sys.fs.peer
  let bytes = far c.a
  var grants = pulls c
  taking = peer.Stage { }
  let begun = peer.request grants peer.LIVE ({ op = 3, index = load int bytes 56, size = c.a, digest = sha256 bytes }) taking
  -- The link ends there. To the sender that is a refusal.
  if begun.op != 0 then {
    print sys.fs.peer.REFUSED " 0\n"
    return
  }
  parts 4 bytes grants taking
  finish grants taking
}

-- The contents that the last finish lacked: a descriptor, then the file.
fn supply c ref Command, taking ref sys.fs.peer.Stage = {
  use sys.fs.peer
  let bytes = far c.a
  var grants = pulls c
  var q = peer.Frame { op = 9 }
  std.blit q.data[0..64] bytes[0..64]
  assert (peer.request grants peer.LIVE q taking).op == 0
  parts 10 bytes[64..bytes.len] grants taking
  assert (peer.request grants peer.LIVE ({ op = 11 }) taking).op == 0
  finish grants taking
}

-- The peer gave those contents up, so the record comes without them.
fn without c ref Command, taking ref sys.fs.peer.Stage = {
  use sys.fs.peer
  var grants = pulls c
  assert (peer.request grants peer.LIVE ({ op = 12 }) taking).op == 0
  finish grants taking
}

-- The other end: offer the record in a slot, or open contents it names.
fn offer c ref Command = {
  use sys.fs.peer
  peer.whole = c.b != 0
  var grants = arr peer.GRANTS peer.Grant
  grants[0] = peer.Grant { sys.fs.history[c.a].stamp.epoch, sys.fs.history[c.a].grant, 0, 0, 0 }
  var stage = peer.Stage { }
  if c.op == 18 then {
    let r = peer.request grants peer.LIVE ({ op = 1, index = c.a }) (ref stage)
    print r.op " " r.offset "\n"
    return
  }
  let ask = peer.Frame { op = 7, index = c.a, digest = try decode std.fs.Digest c.data[0..32] }
  var r = peer.request grants peer.LIVE ask (ref stage)
  -- An earlier save can have brought them. The operator names every writer.
  for i in 0..sys.fs.history.len {
    if r.op != peer.REFUSED then break
    grants[1] = peer.Grant { sys.fs.history[i].stamp.epoch, sys.fs.history[i].grant, 0, 0, 0 }
    r = peer.request grants peer.LIVE ask (ref stage)
  }
  print r.op " 0 "
  if r.op == 0 then {
    revision r.data[0..64]
    let size = r.size
    var off = 0
    while off < size {
      r = peer.request grants peer.LIVE ({ op = 8, index = c.a, offset = off }) (ref stage)
      assert r.op == 0
      revision r.data[0..r.size]
      off = off + r.size
    }
  }
  print "\n"
}

fn hold c ref Command = {
  held[c.a] = std.fs.Session { }
  edits[c.a] = std.fs.any ()
  places[c.a] = std.fs.any ()
  let status, s = if c.op == 11 then view c.b else std.fs.exact (ref root) (sha256 c.data[0..c.len])
  if let opened = s then held[c.a] = opened
  failed status
}

-- One directory after another, each entry under its parent's File ID.
fn walk s ref std.fs.Session = {
  use std.fs
  var folders = buffer 128 int
  push folders 1
  var at_folder = 0
  while at_folder < folders.len {
    let top = fs.lookup s folders[at_folder]
    var l = top
    if top.status == fs.Ok then l = fs.list s top.file
    if l.status != fs.Ok then print " list " (int (u32 l.status)) "\n"
    while l.status == fs.Ok {
      var r = fs.next s l.file
      if r.status != fs.Ok then {
        if r.status != fs.End then print " next " (int (u32 r.status)) "\n"
        break
      }
      print " " folders[at_folder] "/"
      text r.data[0..r.count]
      print "#" r.info.file " "
      item s (ref r)
      push folders r.info.file
      let _ = fs.close s r.file 0 { }
    }
    let _ = fs.close s l.file 0 { }
    let _ = fs.close s top.file 0 { }
    at_folder = at_folder + 1
  }
}

-- A name from elsewhere can have the # that ends it here, or a line feed.
fn text s str = {
  for i in 0..s.len {
    if s[i] == 35 || s[i] == 37 || s[i] < 32 then {
      print "%"
      revision s[i..i + 1]
    } else print s[i..i + 1]
  }
}

fn item s ref std.fs.Session, r ref std.fs.Reply = {
  use std.fs
  token r.info.revision
  if fs.hasblob r.info then {
    var bytes = arr 256 byte
    let status, n = fs.read s r.file 0 bytes
    if status == fs.Ok then {
      if bytes[0] == 118 then written bytes[0..n]
      var shown = 0
      while shown < n && shown < 16 && bytes[shown] > 32 { shown = shown + 1 }
      print " " bytes[0..shown]
      if starts bytes "GRDNREV2" then {
        print " "
        revision r.info.descriptor[32..64]
      }
    } else print " unread " (int (u32 status))
  }
  var i = 0
  loop {
    let status, h = fs.head s r.file i
    if status != fs.Ok then break
    print (if i == 0 then " <" else " ")
    token h.assignment
    i = i + 1
  }
  if i != 0 then print ">"
  if r.info.kind.len != 0 then {
    print " kind "
    text r.info.kind
  }
  print "\n"
}

-- Every save that a revision holds.
fn covers bytes str = {
  use sys.fs
  var ready = fs.views.pending fs.publication.groups.len
  if fs.revision.include bytes ready != std.fs.Ok then return
  print "covers"
  for i in 0..ready.len {
    if ready[i] == fs.resolver.Ready then {
      print " "
      token (fs.publication.token fs.publication.groups[i].edit.stamp)
    }
  }
  print "\n"
}

-- Which saves these files come from. Nobody can ask a filesystem without
-- branches, so there this names them as a branch with all of them would.
fn selected s ref std.fs.Session -> std.fs.Status, buffer byte = {
  use sys.fs
  var bytes = buffer byte
  if fs.collection.active then {
    let status, given = std.fs.revision s
    for b in given { push bytes b }
    return status, bytes
  }
  var ready = fs.views.mounted fs.publication.groups.len
  let status, tips = fs.revision.reduce (fs.compact.parents (fs.collection.contextof ready))
  if status == std.fs.Ok then for b in fs.revision.encode tips { push bytes b }
  return status, bytes
}

fn contents s ref std.fs.Session = {
  let status, bytes = selected s
  print "revision " (int (u32 status)) " "
  revision bytes
  print "\n"
  covers bytes
  walk s
}

-- How many more files and folders the open views can have, and how many more
-- changes of files the journal.
fn room = {
  use sys.fs
  let nodes, _ = fs.tree.spare 1
  print nodes " " (fs.projection.WITNESSES - fs.projection.witnesses.len)
}

-- Everything that a person could see, one branch after another, by File ID.
fn show = {
  use sys.fs
  print (if fs.projection.check () then "0 " else "7 ") fs.history.len " "
  room ()
  print "\n"
  let status, port = catalogue ()
  if status != std.fs.Ok then return failed status
  var s = try port
  print "@catalogue\n"
  if !fs.collection.active then {
    print " 1/Main#" std.fs.MAIN " 0.0.0\n@" std.fs.MAIN "\n"
    return contents (ref s)
  }
  walk (ref s)
  var last = 1
  loop {
    var next = 0
    for r in fs.publication.rows { if r.file.id > last && (next == 0 || r.file.id < next) then next = r.file.id }
    if next == 0 then break
    last = next
    print "@" next "\n"
    let opened, shown = std.fs.branch (ref root) next
    if opened != std.fs.Ok then print "view " (int (u32 opened)) "\n" else {
      var v = try shown
      contents (ref v)
    }
  }
  var after = 0
  loop {
    let found, file, bytes = std.fs.late (ref s) after
    if found == std.fs.Missing then break
    print "@late " file "\nrevision " (int (u32 found)) " "
    revision bytes
    print "\n"
    if found != std.fs.Ok then break
    covers bytes
    after = file
  }
}

fn run c ref Command, taking ref sys.fs.peer.Stage = {
  use sys.fs
  match c.op {
    1 => {
      let status, s = view c.a
      if status != std.fs.Ok then return failed status
      var v = try s
      save (ref v) c
    }
    6 | 7 | 8 | 9 => {
      let status, s = view c.a
      if status != std.fs.Ok then return failed status
      var v = try s
      change (ref v) c
    }
    11 | 12 => hold c
    13 => save (ref held[c.a]) c
    14 => contents (ref held[c.a])
    26 | 27 => edit c
    28 => finished c
    29 => bring c
    30 => place c
    31 => packet c
    32 => arrived c
    15 => {
      held[c.a] = std.fs.Session { }
      edits[c.a] = std.fs.any ()
      places[c.a] = std.fs.any ()
      failed std.fs.Ok
    }
    16 => {
      let status, s = if c.a < 0 then catalogue () else view c.a
      if status != std.fs.Ok then return failed status
      var v = try s
      done (std.fs.recover (ref v) (id c))
    }
    17 => {
      var cursor = 0
      for _ in 0..64 { if !fs.retention.reclaim cursor then break }
      failed std.fs.Ok
    }
    18 | 22 => offer c
    23 => deliver c taking
    24 => supply c taking
    25 => without c taking
    19 => show ()
    20 => {
      let status, port = catalogue ()
      if status != std.fs.Ok then return failed status
      var s = try port
      let found, file, bytes = std.fs.late (ref s) 0
      print (int (u32 found)) " " file " "
      revision bytes
      print "\n"
    }
    21 => {
      let status, s = std.fs.exact (ref root) (try decode std.fs.Digest c.data[0..32])
      if status != std.fs.Ok then return failed status
      var v = try s
      contents (ref v)
    }
    _ => catalogued c
  }
}

fn service supplied sys.fs.Mount, mounted std.fs.Status -> int = {
  var m = supplied
  sys.fs.sessions m mounted
  0
}

fn next -> Command = {
  var bytes = arr COMMAND byte
  assert recordread (reserved 0xFF) 0 bytes == bytes.len
  try decode Command bytes
}

-- The first command is the boot: device, start, the first File ID and what is
-- mounted, a project or a filesystem without branches.
fn main = {
  use sys.fs
  let boot = next ()
  let tx, rx = channel std.fs.Attach 1
  let project = if boot.a == 3 then "another project." else "replica explorer"
  var m = fs.Mount { root = rx, filesystem = try decode arr 16 byte project, error = boot.c, first = boot.b, last = boot.b + 99 }
  m.epoch[0] = u64 (boot.a + 1)
  m.epoch[1] = u64 boot.number
  m.copydomain = sha256 "replicas"
  let mounted = fs.restore m std.fs.Ok
  root = std.fs.Root { tx }
  let worker = spawn coro service m mounted
  print (int (u32 mounted)) " " fs.history.len " " fs.GENERATIONS " " fs.tree.FILES " " fs.tree.POOL "\n"
  var taking = fs.peer.Stage { }
  loop {
    var c = next ()
    run c taking
    yield ()
  }
  drop worker
}

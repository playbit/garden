-- Answers about one retained revision of a project's source folder, a path at
-- a time. It knows files, folders, absence, conflicts and refusals. What a
-- path means to G, and where else to look when one is absent, is the asker's.
--
-- Only Missing says that a path is absent. Every other status but Ok stops a
-- preparation: a name that is there and cannot be read is not free for an
-- outer one to take.
type Want = enum#u32 Look#0 | Read#1 | List#2

-- A path is relative to the granted folder, with slashes, and empty for the
-- folder itself. Offset is a byte of a Read and an entry of a List.
type Ask = rec want Want, offset int, path buffer 1024 byte

-- Look gives file, size and digest, the SHA-256 of the bytes. Read adds count
-- bytes in memory. List puts a page of entries in names: a byte that says
-- what it is, the length of the name and the name. Count is how many there are
-- in it, and zero after the last.
type Answer = rec
  status std.fs.Status,
  file bool,
  size int,
  digest std.fs.Digest,
  count int,
  memory opt cap Memory,
  names buffer PAGE byte

-- What an entry is. An alias is neither file nor folder here, and asking for
-- it gives why it cannot be read. A BARE folder has nothing at any depth that
-- a G name could reach.
const FOLDER byte = 0
const FILE byte = 1
const ALIAS byte = 2
const BARE byte = 3

-- What the asker cost. Trips are requests to the filesystem.
type Counts = rec
  looks int,
  absent int,
  reads int,
  bytes int,
  lists int,
  entries int,
  trips int

-- The bytes of one answer. A message holds 4,000.
const PAGE int = 3000

-- One Read answers with at most this, and a filesystem window is as long.
const WINDOW int = std.fs.WINDOW

-- A folder that was met on the way to a path, by its place in names. A
-- revision does not change, so what was learned about one stays true.
type Folder = rec start int, end int, status std.fs.Status

-- One reader has one revision, and a cell one reader.
type Reader = rec
  s std.fs.Session,
  counts Counts,
  listed buffer 1024 byte,
  list std.fs.Token,
  at_ int

-- Nothing here grows: a growable global takes one of a cell's 64 data stacks
-- in every cell of the program.
global folders buffer 1024 Folder

global names buffer 65536 byte

-- Paths that a listing showed two branches to have made. One of the files
-- keeps the name, and the filesystem says so nowhere but in the other's.
global rivals buffer 256 Folder

-- A session on one folder of one revision. It takes the project's root, so
-- only who may choose a revision can call it. What it returns reaches neither
-- another revision nor anything beside the folder. So this is the last place
-- where it shows that two branches made the folder, or one on the way to it.
fn grant root ref std.fs.Root, revision std.fs.Digest, folder str -> std.fs.Status, opt std.fs.Session = {
  use std.fs
  let status, all = fs.exact root revision
  if status != fs.Ok then return status, None
  var whole = try all
  var start = 0
  for i in 0..folder.len + 1 {
    if i < folder.len && folder[i] != 47 || folder.len == 0 then continue
    let only = alone (ref whole) folder[0..(if start == 0 then 0 else start - 1)] folder[start..i]
    if only != fs.Ok then return only, None
    start = i + 1
  }
  let top = if folder.len == 0 then fs.lookup (ref whole) 1 else fs.open (ref whole) folder fs.READ (fs.any ())
  if top.status != fs.Ok then return top.status, None
  if let _ = top.info.alias then return fs.Invalid, None
  let narrowed, s = fs.connect root fs.ReadOnly revision top.info.file
  return narrowed, s
}

-- Ok unless another branch made this name in the folder too.
fn alone s ref std.fs.Session, folder str, name str -> std.fs.Status = {
  use std.fs
  var parent = fs.any ()
  if folder.len > 0 then {
    let held = fs.open s folder fs.READ (fs.any ())
    if held.status != fs.Ok then return held.status
    if let _ = held.info.alias then return fs.Invalid
    parent = held.file
  }
  let rows = fs.call s { op = fs.LIST, file = parent }
  if rows.status != fs.Ok then return rows.status
  var status = fs.Ok
  while status == fs.Ok {
    let row = fs.call s { op = fs.NEXT, file = rows.file }
    if row.status == fs.End then break
    status = row.status
    if status != fs.Ok then break
    let word = row.data[0..row.count]
    let at_, rest = marked word
    if at_ < word.len && at_ + word.len - rest == name.len && std.ap.equal name[0..at_] word[0..at_] && std.ap.equal name[at_..name.len] word[rest..word.len] then status = fs.Conflict
    let _ = fs.call s { op = fs.CLOSE, file = row.file }
  }
  let _ = fs.call s { op = fs.CLOSE, file = rows.file }
  if !fs.same parent (fs.any ()) then { let _ = fs.call s { op = fs.CLOSE, file = parent } }
  status
}

fn reader s std.fs.Session -> Reader = {
  trim folders
  trim names
  trim rivals
  Reader { s = s }
}

fn call r ref Reader, q std.fs.Request -> std.fs.Reply = {
  r.counts.trips = r.counts.trips + 1
  std.fs.call (ref r.s) q
}

fn release r ref Reader, file std.fs.Token = { let _ = call r { op = std.fs.CLOSE, file = file } }

-- Each folder on the way is an ordinary one. Opening a path would follow an
-- alias in the middle of it without a word.
fn way r ref Reader, path str -> std.fs.Status = {
  use std.fs
  for i in 0..path.len {
    if path[i] != 47 then continue
    var known = -1
    for k in 0..folders.len {
      let f = folders[k]
      if std.ap.equal names[f.start..f.end] path[0..i] then known = k
    }
    if known < 0 then {
      let held = call r { op = fs.OPEN, mode = fs.READ, path = path[0..i] }
      var status = held.status
      if status == fs.Ok then {
        if let _ = held.info.alias then status = fs.Invalid
        release r held.file
      }
      if folders.len == 1024 || i > 65536 - names.len then return if status == fs.Ok then fs.Full else status
      let start = names.len
      for b in path[0..i] { push names b }
      known = folders.len
      push folders Folder { start, names.len, status }
    }
    if folders[known].status != fs.Ok then return folders[known].status
  }
  fs.Ok
}

-- What the filesystem puts in the name of a file that lost it
-- (sys.fs.resolver.names.conflict).
const MARK str = " [conflict: "

-- Where that stands in a name, and where the name goes on. Both are the
-- name's end when it has none.
fn marked name str -> int, int = {
  var at_ = 0
  while at_ + MARK.len < name.len && !std.ap.equal name[at_..at_ + MARK.len] MARK { at_ = at_ + 1 }
  var end = name.len
  while end > 0 && name[end - 1] != 93 { end = end - 1 }
  if at_ + MARK.len >= name.len || end < at_ + MARK.len then return name.len, name.len
  at_, end
}

-- Note the path whose name this entry of the folder lost to another.
fn rival folder str, name str -> bool = {
  let at_, end = marked name
  if at_ == name.len then return true
  if rivals.len == 256 || folder.len + 1 + name.len > 65536 - names.len then return false
  let start = names.len
  for b in folder { push names b }
  if folder.len > 0 then push names 47
  for b in name[0..at_] { push names b }
  for b in name[end..name.len] { push names b }
  push rivals Folder { start, names.len, std.fs.Conflict }
  true
}

-- A path is contested with everything beneath it.
fn contested path str -> bool = {
  for c in rivals {
    let n = c.end - c.start
    if n <= path.len && std.ap.equal names[c.start..c.end] path[0..n] && (n == path.len || path[n] == 47) then return true
  }
  false
}

-- Saves that nobody merged leave a file several bodies. An ordinary read shows
-- the last one. Equal bytes are no conflict.
fn settled r ref Reader, file std.fs.Token, digest std.fs.Digest -> std.fs.Status = {
  use std.fs
  var other = 1
  loop {
    let h = call r { op = fs.HEAD, file = file, offset = other }
    if h.status == fs.End then return fs.Ok
    if h.status != fs.Ok then return h.status
    -- The first one is only asked for when there is a second.
    if other == 1 then {
      let first = call r { op = fs.HEAD, file = file }
      if first.status != fs.Ok then return first.status
      if !std.ap.equal first.info.descriptor[32..64] digest then return fs.Conflict
    }
    if !std.ap.equal h.info.descriptor[32..64] digest then return fs.Conflict
    other = other + 1
  }
  fs.Damaged
}

fn answer r ref Reader, q ref Ask -> Answer = {
  use std.fs
  if q.want == List then return list r q
  let along = if contested q.path then fs.Conflict else way r q.path
  if q.want == Look then r.counts.looks = r.counts.looks + 1 else r.counts.reads = r.counts.reads + 1
  if along != fs.Ok then {
    if along == fs.Missing then r.counts.absent = r.counts.absent + 1
    return Answer { status = along }
  }
  let held = call r { op = fs.OPEN, mode = fs.READ, path = q.path }
  if held.status != fs.Ok then {
    if held.status == fs.Missing then r.counts.absent = r.counts.absent + 1
    return Answer { status = held.status }
  }
  var a = Answer { file = fs.hasblob held.info }
  if let _ = held.info.alias then a.status = fs.Invalid else if a.file then {
    a.size = load int held.info.descriptor 8
    std.blit a.digest held.info.descriptor[32..64]
    a.status = settled r held.file a.digest
    if a.status == fs.Ok && q.want == Read && q.offset < a.size then {
      let count = if a.size - q.offset < WINDOW then a.size - q.offset else WINDOW
      var window = call r { op = fs.MAP, file = held.file, offset = q.offset, count = count }
      a.status = if window.status == fs.Ok && window.count != count then fs.Damaged else window.status
      if a.status == fs.Ok then {
        a.count = count
        a.memory = window.memory
        r.counts.bytes = r.counts.bytes + count
      }
    }
  } else if q.want == Read then a.status = fs.Missing
  release r held.file
  a
}

fn asked r ref Reader, q Ask -> Answer = {
  var question = q
  answer r (ref question)
}

-- Folders that are still to be looked into, by ID. No view has more.
global beneath buffer 16384 int

-- Whether a G name can have this as one of its words (docs/lang.md).
fn spelled word str -> bool = {
  if word.len == 0 || word.len > 64 || word[0] < 97 || word[0] > 122 then return false
  for c in word { if !(c >= 97 && c <= 122 || c >= 48 && c <= 57 || c == 95) then return false }
  true
}

-- Whether a folder has a G file, at any depth and under a path that a G name
-- can spell, with up to eight words. An alias in such a place counts as one,
-- since what it leads to is not known. This looks no further than the first,
-- but it visits all of a folder that has none. Only this knows anything of G.
fn sourced r ref Reader, folder std.fs.Token, depth int -> std.fs.Status, bool = {
  use std.fs
  trim beneath
  var words = depth
  var level = 0
  var at_ = 0
  var dir = folder
  loop {
    let rows = call r { op = fs.LIST, file = dir }
    if at_ > 0 then release r dir
    if rows.status != fs.Ok then return rows.status, false
    var status = fs.Ok
    var found = false
    while status == fs.Ok && !found {
      let row = call r { op = fs.NEXT, file = rows.file }
      if row.status == fs.End then break
      status = row.status
      if status != fs.Ok then break
      let name = row.data[0..row.count]
      let alias = if let _ = row.info.alias then true else false
      let body = fs.hasblob row.info || alias
      let at_mark, _ = marked name
      let source = body && name.len > 2 && std.ap.equal name[name.len - 2..name.len] ".g"
      if words < 8 && spelled name[0..(if source && at_mark == name.len then name.len - 2 else at_mark)] then {
        if source || alias then found = true else {
          if beneath.len == 16384 then status = fs.Full else push beneath row.info.file
        }
      }
      release r row.file
    }
    release r rows.file
    if status != fs.Ok || found || at_ == beneath.len then return status, found
    if at_ == level then {
      words = words + 1
      level = beneath.len
    }
    let held = call r { op = fs.LOOKUP, offset = beneath[at_] }
    if held.status != fs.Ok then return held.status, false
    dir = held.file
    at_ = at_ + 1
  }
  fs.Damaged, false
}

-- A page of a folder. The next page goes on where this one ended.
fn list r ref Reader, q ref Ask -> Answer = {
  use std.fs
  var page = buffer PAGE byte
  if q.offset == 0 then {
    if !fs.same r.list (fs.any ()) then release r r.list
    r.list = fs.any ()
    r.at_ = 0
    trim r.listed
    if q.path.len > 1024 then return Answer { status = fs.Invalid }
    for b in q.path { push r.listed b }
    let along = if contested q.path then fs.Conflict else way r q.path
    if along != fs.Ok then return Answer { status = along }
    var parent = fs.any ()
    if q.path.len > 0 then {
      let held = call r { op = fs.OPEN, mode = fs.READ, path = q.path }
      if held.status != fs.Ok then return Answer { status = held.status }
      parent = held.file
      if let _ = held.info.alias then {
        release r parent
        return Answer { status = fs.Invalid }
      }
    }
    let opened = call r { op = fs.LIST, file = parent }
    if !fs.same parent (fs.any ()) then release r parent
    if opened.status != fs.Ok then return Answer { status = opened.status }
    r.list = opened.file
    r.counts.lists = r.counts.lists + 1
  } else if q.offset != r.at_ || fs.same r.list (fs.any ()) || !std.ap.equal r.listed q.path then return Answer { status = fs.Stale }
  var words = if q.path.len == 0 then 1 else 2
  for b in q.path { if b == 47 then words = words + 1 }
  var n = 0
  while page.len + 257 <= PAGE {
    let row = call r { op = fs.NEXT, file = r.list }
    if row.status == fs.End then break
    if row.status != fs.Ok then return Answer { status = row.status }
    var what = FILE
    if let _ = row.info.alias then what = ALIAS else if !fs.hasblob row.info then {
      let status, found = sourced r row.file words
      if status != fs.Ok then {
        release r row.file
        return Answer { status = status }
      }
      what = if found then FOLDER else BARE
    }
    push page what
    push page (byte row.count)
    for b in row.data[0..row.count] { push page b }
    release r row.file
    if !rival r.listed row.data[0..row.count] then return Answer { status = fs.Full }
    n = n + 1
  }
  r.at_ = r.at_ + n
  r.counts.entries = r.counts.entries + n
  if n == 0 then {
    release r r.list
    r.list = fs.any ()
  }
  Answer { count = n, names = page }
}

-- Answer until the asker goes. Its session ends with this, and with it what
-- keeps the revision here.
fn serve s std.fs.Session, asks rchan Ask, answers wchan Answer, done wchan Counts = {
  var r = reader s
  for var q in asks { if !send answers (answer (ref r) (ref q)) then break }
  let _ = send done r.counts
}

fn question want Want, offset int, path str -> Ask = {
  assert path.len <= 1024
  var q = Ask { want = want, offset = offset }
  for b in path { push q.path b }
  q
}

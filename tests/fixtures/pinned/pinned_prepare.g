-- A program's records from one pinned revision. The preparer says which
-- namespaces to list or read next (sys.compiler.prepare.unread), and this
-- does it on a session that reaches the source folder of that revision and
-- nothing else. What the G source names beside G is pinned with it.
type Outcome = rec
  status std.fs.Status,
  ok bool,
  size int,
  root std.fs.Digest,
  inputs std.fs.Digest,
  listed int,
  files int,
  bytes int,
  tokens int,
  assets int,
  trips int,
  calls int,
  steps int,
  guesses int,
  passed int,
  why buffer 1024 byte,
  missed std.fs.Status,
  lost buffer 1024 byte

fn put out ref buffer byte, text str = { for b in text { push out b } }

-- Growable values are few: a cell has 64, and the preparer needs most.
fn name out ref buffer 1040 byte, text str = { for b in text { push out b } }

fn clip out ref buffer 1024 byte, text str = { for b in text { if out.len < 1024 then push out b } }

-- The directory path of a namespace.
fn folder t ref sys.compiler.prepare.Tree -> buffer 600 byte = {
  let ns = t.snapshot.spaces[t.wanted]
  var path = buffer 600 byte
  if ns.end > ns.start then {
    for b in t.text[ns.start..ns.end - 1] { push path (if b == 46 then 47 else b) }
  }
  path
}

-- Folders that were listed, with a newline after each. Only a listing shows
-- that two branches made a file, so an asset's folder is listed before it.
global shown buffer 65536 byte

fn listed path str -> bool = {
  var start = 0
  for i in 0..shown.len {
    if shown[i] != 10 then continue
    if std.ap.equal shown[start..i] path then return true
    start = i + 1
  }
  false
}

fn show path str = {
  if listed path || path.len + 1 > 65536 - shown.len then return
  for b in path { push shown b }
  push shown 10
}

-- Every folder on the way to a file, as a conflict on any of them shows only
-- in the one above it.
fn beside r ref pinned_reads.Reader, path str -> std.fs.Status = {
  use std.fs
  let top = shows r ""
  if top != fs.Ok then return top
  for i in 0..path.len {
    if path[i] != 47 then continue
    let status = shows r path[0..i]
    if status != fs.Ok then return status
  }
  fs.Ok
}

fn shows r ref pinned_reads.Reader, folder str -> std.fs.Status = {
  use std.fs
  if listed folder then return fs.Ok
  var n = 0
  loop {
    let a = pinned_reads.asked r (pinned_reads.question pinned_reads.List n folder)
    if a.status != fs.Ok then return a.status
    if a.count == 0 then break
    n = n + a.count
  }
  show folder
  fs.Ok
}

-- What the preparer wants, in order. It is certain of the first alone, and a
-- failure there ends the preparation. What it guesses may be nothing that
-- the program consults. So a guess that fails is passed over, whatever the
-- failure is, and counts only if it is wanted first at a later call.
fn supply t ref sys.compiler.prepare.Tree, r ref pinned_reads.Reader, out ref Outcome, step (fn int) -> bool = {
  use sys.compiler.prepare
  while t.wanted != 0 {
    out.steps = out.steps + 1
    step out.steps
    if t.guess then out.guesses = out.guesses + 1
    if (prepare.listing t && !list t r out) || (prepare.reading t && !read t r out) then {
      if !t.guess then return false
      out.passed = out.passed + 1
      out.status = std.fs.Ok
      trim out.why
    }
    prepare.next t
  }
  true
}

fn list t ref sys.compiler.prepare.Tree, r ref pinned_reads.Reader, out ref Outcome -> bool = {
  use sys.compiler.prepare std.fs
  let above = folder t
  var n = 0
  loop {
    let a = pinned_reads.asked r (pinned_reads.question pinned_reads.List n above)
    if a.status != fs.Ok then return refuse out a.status above
    if a.count == 0 then break
    n = n + a.count
    var pos = 0
    while pos < a.names.len {
      let end = pos + 2 + int a.names[pos + 1]
      var path = buffer 1040 byte
      name (ref path) above
      if above.len > 0 then push path 47
      -- A folder without a G file is no namespace (docs/lang.md). What is
      -- there and cannot be read is entered by its own name, an alias and
      -- both sides of a contested name. Who consults it is then refused,
      -- and nothing further out takes the name.
      let word = a.names[pos + 2..end]
      let at_, rest = pinned_reads.marked word
      name (ref path) word[0..at_]
      name (ref path) word[rest..word.len]
      let what = a.names[pos]
      let source = path.len > 2 && std.ap.equal path[path.len - 2..path.len] ".g"
      let folder = what == pinned_reads.FOLDER || what == pinned_reads.ALIAS && !source
      if folder then name (ref path) ".g"
      if what != pinned_reads.BARE && !prepare.enter t path folder then return refuse out fs.Full path
      pos = end
    }
  }
  prepare.listed t
  show above
  true
}

fn read t ref sys.compiler.prepare.Tree, r ref pinned_reads.Reader, out ref Outcome -> bool = {
  use sys.compiler.prepare std.fs
  let above = folder t
  let lost = out.lost.len
  var path = buffer 1040 byte
  name (ref path) (if t.wanted == 1 then "prelude" else above)
  name (ref path) ".g"
  var body = buffer byte
  let status = whole r path (ref body)
  if status != fs.Ok then return refuse out status path
  let text = named body out { file =>
    let along = beside r file
    if along != fs.Ok then return Found { status = along }
    let a = pinned_reads.asked r (pinned_reads.question pinned_reads.Look 0 file)
    Found { (if a.status == fs.Ok && !a.file then fs.Missing else a.status), a.size, a.digest }
  }
  if t.guess && out.lost.len > lost then {
    trim out.lost
    return false
  }
  prepare.give t path text
  true
}

fn refuse out ref Outcome, status std.fs.Status, path str -> bool = {
  out.status = status
  clip (ref out.why) path
  false
}

-- Each file is read once, a window at a time.
fn whole r ref pinned_reads.Reader, path str, out ref buffer byte -> std.fs.Status = {
  use std.fs
  loop {
    var a = pinned_reads.asked r (pinned_reads.question pinned_reads.Read out.len path)
    if a.status != fs.Ok then return a.status
    if let m = a.memory then if let bytes = map m then put out bytes[0..a.count]
    if out.len >= a.size then return fs.Ok
    if a.count == 0 then return fs.Damaged
  }
  fs.Damaged
}

-- A constant names a file by its path, after ./, or by its Blob ID. The C
-- parser gets each path's ID from a table of all files. This writes the ID of
-- this revision's file in the path's place, as the stored form of a
-- definition has it. An ID is never taken for a path. A file that is not
-- there stays as written, and every program that consults the source file is
-- refused, as from a capture.
fn named body str, out ref Outcome, look (fn str -> Found) -> buffer byte = {
  var text = buffer byte
  var i = 0
  var done = 0
  while i < body.len {
    if body[i] == 45 && i + 1 < body.len && body[i + 1] == 45 then {
      while i < body.len && body[i] != 10 { i = i + 1 }
      continue
    }
    if body[i] != 34 then {
      i = i + 1
      continue
    }
    let start = i + 1
    i = start
    while i < body.len && body[i] != 34 && body[i] != 10 { i = i + (if body[i] == 92 then 2 else 1) }
    let end = if i < body.len then i else body.len
    i = end + 1
    if end - start < 3 || end - start > 1000 || body[start] != 46 || body[start + 1] != 47 || !constant body[done..start - 1] then continue
    let path = body[start + 2..end]
    let a = look path
    if a.status != std.fs.Ok then {
      if out.lost.len == 0 then {
        out.missed = a.status
        clip (ref out.lost) path
      }
      continue
    }
    put (ref text) body[done..start]
    put (ref text) (std.base58.encode (sha256 (std.fs.blobinfo a.size 0 0 a.bytes)))
    done = end
    out.assets = out.assets + 1
  }
  put (ref text) body[done..body.len]
  text
}

type Found = rec status std.fs.Status, size int, bytes std.fs.Digest

-- Whether the word blob after an equals sign ends this.
fn constant text str -> bool = {
  var end = text.len
  while end > 0 && text[end - 1] <= 32 { end = end - 1 }
  if end < 5 || !std.ap.equal text[end - 4..end] "blob" then return false
  end = end - 4
  while end > 0 && text[end - 1] <= 32 { end = end - 1 }
  end > 0 && text[end - 1] == 61
}

fn pinned s std.fs.Session, root str -> Outcome = watched s root { _ => }

-- step runs before each listing or file, with the count. A program that finds
-- no room is prepared again with no file read on a guess.
fn watched s std.fs.Session, root str, step (fn int) -> Outcome = {
  use sys.compiler.prepare
  trim shown
  var out = Outcome { }
  var r = pinned_reads.reader s
  var errors = buffer byte
  var ok = false
  var careful = false
  loop {
    var full = false
    trim errors
    ok = prepare.unread "" errors { t =>
      t.careful = careful
      loop {
        out.calls = out.calls + 1
        out.size = prepare.closure t root errors
        if out.size != 0 || t.wanted == 0 then break
        let more = supply t (ref r) (ref out) { n => step n }
        if !more then break
      }
      full = t.full
      finish t (ref out)
      var chain = arr 64 byte
      store chain 0 out.root
      if out.size != 0 then {
        let names = pinned_reads.asked (ref r) (pinned_reads.question pinned_reads.Look 0 "bindings")
        if names.status == std.fs.Ok then store chain 32 names.digest
        out.ok = names.status == std.fs.Ok || names.status == std.fs.Missing
        if !out.ok then { let _ = refuse (ref out) names.status "bindings" }
        out.inputs = sha256 chain
      }
    }
    if out.size != 0 || out.status != std.fs.Ok || !full || careful then break
    careful = true
  }
  if out.status == std.fs.Ok && out.size == 0 && out.lost.len > 0 && errors.len > 4 && std.ap.equal errors[0..4] "E010" then {
    out.status = out.missed
    out.why = out.lost
  }
  if out.status == std.fs.Ok && (!ok || out.size == 0) then clip (ref out.why) errors
  out.trips = r.counts.trips
  out
}

fn finish t ref sys.compiler.prepare.Tree, out ref Outcome = {
  out.listed = t.counts.listed
  out.files = t.counts.files
  out.bytes = t.counts.bytes
  out.tokens = t.unit.tokens.len
  if out.size != 0 then out.root = t.objects[int t.order[0] - 1].hash
}

fn captured files str, path str -> Found = {
  var pos = 0
  while pos < files.len {
    let f = try sys.review.file files pos
    if std.ap.equal files[f.path.start..f.path.end] path then {
      let bytes = files[f.bytes.start..f.bytes.end]
      return Found { std.fs.Ok, bytes.len, sha256 bytes }
    }
    pos = f.next
  }
  Found { status = std.fs.Missing }
}

-- The hash that the pinned bindings give a name outside the project. The
-- definitions behind it are in Source, which checks them against the hash.
fn external r ref pinned_reads.Reader, name str -> std.fs.Status, buffer 64 byte = {
  var hash = buffer 64 byte
  var names = buffer byte
  let status = whole r "bindings" (ref names)
  if status != std.fs.Ok then return status, hash
  var start = 0
  for i in 0..names.len {
    if names[i] != 10 then continue
    let line = names[start..i]
    start = i + 1
    if line.len != name.len + 65 || line[name.len] != 32 || !std.ap.equal line[0..name.len] name then continue
    for b in line[name.len + 1..line.len] { push hash b }
    return std.fs.Ok, hash
  }
  std.fs.Missing, hash
}

-- The same program from a whole capture, as a control.
fn framed files str, root str -> Outcome = {
  use sys.compiler.prepare
  var out = Outcome { }
  var source = buffer byte
  var pos = 0
  while pos < files.len {
    let f = try sys.review.file files pos
    let path = files[f.path.start..f.path.end]
    if path.len > 2 && std.ap.equal path[path.len - 2..path.len] ".g" then {
      let text = named files[f.bytes.start..f.bytes.end] (ref out) { name => captured files name }
      sys.review.add (ref source) path text
    }
    pos = f.next
  }
  var errors = buffer byte
  let ok = prepare.directory source "" errors { t =>
    out.calls = 1
    out.size = prepare.closure t root errors
    out.ok = out.size != 0
    finish t (ref out)
  }
  if !ok || out.size == 0 then clip (ref out.why) errors
  out
}

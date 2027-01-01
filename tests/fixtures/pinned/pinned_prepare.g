-- A program's records from one pinned revision. The preparer says which
-- namespace to list or read next (sys.compiler.prepare.unread), and this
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
  why buffer 1024 byte,
  missed std.fs.Status,
  lost buffer 1024 byte

fn put out ref buffer byte, text str = { for b in text { push out b } }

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

-- One listing or one file. Any failure ends the preparation.
fn supply t ref sys.compiler.prepare.Tree, r ref pinned_reads.Reader, out ref Outcome -> bool = {
  use sys.compiler.prepare std.fs
  let above = folder t
  if prepare.listing t then {
    var n = 0
    loop {
      let a = pinned_reads.asked r pinned_reads.Ask { want = pinned_reads.List, offset = n, path = above }
      if a.status != fs.Ok then return refuse out a.status above
      if a.count == 0 then break
      n = n + a.count
      var pos = 0
      while pos < a.names.len {
        let end = pos + 2 + int a.names[pos + 1]
        var path = buffer byte
        put (ref path) above
        if above.len > 0 then push path 47
        put (ref path) a.names[pos + 2..end]
        if a.names[pos] == 0 then put (ref path) ".g"
        if !prepare.enter t path (a.names[pos] == 0) then return refuse out fs.Full path
        pos = end
      }
    }
    prepare.listed t
    return true
  }
  var path = buffer byte
  put (ref path) (if t.wanted == 1 then "prelude" else above)
  put (ref path) ".g"
  var body = buffer byte
  let status = whole r path (ref body)
  if status != fs.Ok then return refuse out status path
  prepare.give t t.wanted path (named body r out)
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
    var a = pinned_reads.asked r pinned_reads.Ask { want = pinned_reads.Read, offset = out.len, path = path }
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
-- there stays as written, and only a program that reaches it is refused.
fn named body str, r ref pinned_reads.Reader, out ref Outcome -> buffer byte = {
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
    if end - start < 3 || body[start] != 46 || body[start + 1] != 47 || !constant body[done..start - 1] then continue
    let path = body[start + 2..end]
    let a = pinned_reads.asked r pinned_reads.Ask { want = pinned_reads.Look, path = path }
    if a.status != std.fs.Ok || !a.file then {
      if out.lost.len == 0 then {
        out.missed = if a.status == std.fs.Ok then std.fs.Missing else a.status
        clip (ref out.lost) path
      }
      continue
    }
    put (ref text) body[done..start]
    put (ref text) (std.base58.encode (sha256 (std.fs.blobinfo a.size 0 0 a.digest)))
    done = end
    out.assets = out.assets + 1
  }
  put (ref text) body[done..body.len]
  text
}

-- Whether the word blob after an equals sign ends this.
fn constant text str -> bool = {
  var end = text.len
  while end > 0 && text[end - 1] <= 32 { end = end - 1 }
  if end < 5 || !std.ap.equal text[end - 4..end] "blob" then return false
  end = end - 4
  while end > 0 && text[end - 1] <= 32 { end = end - 1 }
  end > 0 && text[end - 1] == 61
}

fn pinned s std.fs.Session, root str -> Outcome = {
  use sys.compiler.prepare
  var out = Outcome { }
  var r = pinned_reads.reader s
  var errors = buffer byte
  let ok = prepare.unread "" errors { t =>
    loop {
      out.calls = out.calls + 1
      out.size = prepare.closure t root errors
      if out.size != 0 || t.wanted == 0 then break
      if !supply t (ref r) (ref out) then break
    }
    finish t (ref out)
    var chain = buffer byte
    put (ref chain) out.root
    if out.size != 0 then {
      let names = pinned_reads.asked (ref r) pinned_reads.Ask { want = pinned_reads.Look, path = "bindings" }
      if names.status == std.fs.Ok then put (ref chain) names.digest
      out.ok = names.status == std.fs.Ok || names.status == std.fs.Missing
      if !out.ok then { let _ = refuse (ref out) names.status "bindings" }
      out.inputs = sha256 chain
    }
  }
  if out.status == std.fs.Ok && out.size == 0 && out.lost.len > 0 then {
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

-- The same program from a whole capture, as a control.
fn framed files str, root str -> Outcome = {
  use sys.compiler.prepare
  var source = buffer byte
  var pos = 0
  while pos < files.len {
    let f = try sys.review.file files pos
    let path = files[f.path.start..f.path.end]
    if path.len > 2 && std.ap.equal path[path.len - 2..path.len] ".g" then put (ref source) files[pos..f.next]
    pos = f.next
  }
  var out = Outcome { }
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

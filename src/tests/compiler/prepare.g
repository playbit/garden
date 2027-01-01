-- Prepare source records from a directory and send them to
-- tests/compiler/prepare.py, which compares them with the C graph's.
fn put tx wchan arr byte, status u32, bytes str = {
  var header = arr 4 byte
  store header 0 status
  try send tx (copy header[0..4])
  sendbytes tx bytes
}

-- A request is how to answer, a base for paths, a directory and root names.
-- All but the first have their length before them. A tree that is refused
-- has one answer.
const HASHES byte = 1

-- Nothing of the directory is known, and this gives a listing or a file at a
-- time, as one who reads from a filesystem does.
const UNREAD byte = 2

-- No guess can be read then.
const CERTAIN byte = 4

fn answer data str, tx wchan arr byte = {
  use sys.compiler.prepare
  let hashes = data[0] & HASHES != 0
  let base = 5 + int (load u32 data 1)
  let first = base + 4
  let end = first + int (load u32 data base)
  var errors = buffer byte
  let started = monotime ()
  let files = data[first..end]
  let ok = prepare.opened (if data[0] & UNREAD != 0 then "" else files) (data[0] & UNREAD == 0) data[5..base] errors { tree =>
    let opened = monotime ()
    var pos = end
    var total = 0
    while pos < data.len {
      let n = int (load u32 data pos)
      let root = data[pos + 4..pos + 4 + n]
      pos = pos + 4 + n
      var why = buffer byte
      var size = 0
      loop {
        size = prepare.closure tree root why
        if tree.wanted == 0 then break
        while tree.wanted != 0 {
          if !tree.guess || data[0] & CERTAIN == 0 then supply tree files
          prepare.next tree
        }
      }
      total = total + size
      if !tree.framed && tree.snapshot.spaces[1].flags & sys.compiler.snapshot.REFUSED != 0 then {
        put (clone tx) 2 why[0..why.len]
        break
      }
      if size == 0 then put (clone tx) 1 why[0..why.len] else {
        let records = try memcreate ((size + 4095) / 4096 * 4096)
        let dst = try map records
        prepare.write tree dst
        put (clone tx) 0 dst[0..(if hashes then 32 else size)]
      }
    }
    print "counts listed " tree.counts.listed " files " tree.counts.files " bytes " tree.counts.bytes " tokens " tree.unit.tokens.len " nodes " tree.parser.nodes.len " definitions " tree.nodes.len " walks " tree.counts.tries " retries " tree.counts.retries "\n"
    print "prepare us open " (int ((opened - started) / 1us)) " roots " (int ((monotime () - opened) / 1us)) " bytes " total "\n"
  }
  if !ok then put tx 2 errors[0..errors.len]
}

-- The path of the wanted namespace in the directory.
fn folder t ref sys.compiler.prepare.Tree -> buffer 600 byte = {
  let ns = t.snapshot.spaces[t.wanted]
  var path = buffer 600 byte
  for i in ns.start..ns.end { push path (if t.text[i] == 46 then 47 else t.text[i]) }
  path
}

fn supply t ref sys.compiler.prepare.Tree, files str = {
  use sys.compiler.prepare sys.compiler sys.compiler.lex
  let above = folder t
  let list = prepare.listing t
  var last = buffer 1100 byte
  var pos = 0
  while list && pos < files.len {
    let start = pos + prepare.FRAME
    let stop = start + int (load u32 files pos)
    let path = files[start..stop]
    pos = (stop + int (load u32 files (pos + 4)) + 7) / 8 * 8
    if path.len <= above.len || !lex.same path[0..above.len] above then continue
    var spelled = buffer byte
    if !lex.same path "prelude.g" && !prepare.namespace path spelled then continue
    var end = above.len
    while end < path.len && path[end] != 47 { end = end + 1 }
    if end == path.len then {
      assert prepare.enter t path false
      continue
    }
    if lex.same last path[0..end] then continue
    trim last
    for b in path[0..end] { push last b }
    var name = buffer 1100 byte
    for b in last { push name b }
    push name 46
    push name 103
    assert prepare.enter t name true
  }
  if list then prepare.listed t
  if !prepare.reading t then return
  var file = buffer 610 byte
  for b in above[0..(if above.len == 0 then 0 else above.len - 1)] { push file b }
  if t.wanted == 1 then { for b in "prelude" { push file b } }
  push file 46
  push file 103
  pos = 0
  while pos < files.len {
    let start = pos + prepare.FRAME
    let stop = start + int (load u32 files pos)
    let end = stop + int (load u32 files (pos + 4))
    if lex.same files[start..stop] file then {
      prepare.give t files[start..stop] files[stop..end]
      return
    }
    pos = (end + 7) / 8 * 8
  }
  panic "no such file"
}

fn main port cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 32 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let dst = try map mem
      direct_link.read stream dst[0..n]
    }
    let frozen = clone mem
    drop mem
    let bytes = map slice byte frozen
    answer bytes[0..n] (clone tx)
  }
  print "compiler: done\n"
}

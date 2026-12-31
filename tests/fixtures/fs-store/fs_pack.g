-- A project of the size of Garden's own tree, made with packs, then opened
-- again. Each boot prints how long its parts took.
--   python3 -B tests/fs-pack.py
const TOPS int = 10
const FOLDERS int = 28
const FILES int = 13
const BYTES int = 9500

fn us ticks int -> int = ticks * 1000000 / cpuHz ()

fn name letter int, i int -> buffer 8 byte = {
  var out = buffer 8 byte
  push out (byte letter)
  push out (byte (48 + i / 10))
  push out (byte (48 + i % 10))
  out
}

-- Bytes that no other file has.
fn fill out ref buffer byte, seed int, size int = {
  trim out
  var x = u64 seed << 32 | 0x9E3779B9
  while out.len < size {
    x = x ^ (x << 13)
    x = x ^ (x >> 7)
    x = x ^ (x << 17)
    push out (byte (x & 255))
  }
}

fn body top int, folder int, file int, out ref buffer byte = fill out (1 + top * 10000 + folder * 100 + file) BYTES

-- A pack that is wrong anywhere leaves nothing behind, not even its good files.
fn refuses s ref std.fs.Session = {
  use std.fs std.fs.pack
  for fault in 0..5 {
    var p = std.fs.pack.Pack { }
    pack.begin (ref p)
    let top = pack.folder (ref p) (-1) ""
    let _ = pack.file (ref p) top "good" "good"
    let row = p.bytes.len
    let _ = pack.file (ref p) (if fault == 1 then 7 else top) (if fault == 2 then "good" else if fault == 3 then ".." else "bad") "bad"
    if fault == 0 then p.bytes[p.bytes.len - 1] = 0
    if fault == 4 then store p.bytes (row + 32) 1
    let base = fs.lookup s 1
    let r = pack.send s (ref p) base "refused" (fs_client.id 90)
    assert r.status == (if fault == 0 then fs.Damaged else if fault == 4 then fs.Denied else fs.Invalid)
    assert (fs.close s base.file 0 { }).status == fs.Ok
    assert (fs.open s "refused" fs.READ (fs.any ())).status == fs.Missing
    assert (fs.recover s (fs_client.id 90)).status == fs.Missing
  }
  print "fs_pack: five wrong packs left nothing\n"
}

-- The path is taken after make, and the same request gives its first answer.
fn repeats s ref std.fs.Session = {
  use std.fs std.fs.pack
  var p = std.fs.pack.Pack { }
  pack.begin (ref p)
  let _ = pack.file (ref p) (-1) "" "one file"
  let base = fs.lookup s 1
  assert (pack.send s (ref p) base "t00" (fs_client.id 91)).status == fs.Occupied
  let first = pack.send s (ref p) base "alone" (fs_client.id 92)
  let again = pack.send s (ref p) base "alone" (fs_client.id 92)
  assert first.status == fs.Ok && again.status == fs.Ok && first.info.file == again.info.file
  assert load int first.info.descriptor 16 == p.time && load int first.info.descriptor 24 == p.time && p.time > 0
  assert (fs.close s base.file 0 { }).status == fs.Ok
  fs_client.body s "alone" "one file"
}

fn make s ref std.fs.Session = {
  use std.fs std.fs.pack
  var p = std.fs.pack.Pack { }
  var bytes = buffer byte
  let start = cpuTicks ()
  for t in 0..TOPS {
    let built = cpuTicks ()
    pack.begin (ref p)
    let top = pack.folder (ref p) (-1) ""
    for d in 0..FOLDERS {
      let folder = pack.folder (ref p) top (name 100 d)
      for f in 0..FILES {
        body t d f (ref bytes)
        let _ = pack.file (ref p) folder (name 102 f) bytes
      }
    }
    let sent = cpuTicks ()
    let base = fs.lookup s 1
    let r = pack.send s (ref p) base (name 116 t) (fs_client.id (u64 (t + 1)))
    if r.status != fs.Ok then print "fs_pack: top " t " failed\n"
    assert r.status == fs.Ok
    assert (fs.close s base.file 0 { }).status == fs.Ok
    print "fs_pack: pack " t " of " p.count " entries, " p.bytes.len " bytes, built in " (us (sent - built)) " us, saved in " (us (cpuTicks () - sent)) " us\n"
  }
  print "fs_pack: made in " (us (cpuTicks () - start)) " us\n"
}

fn check s ref std.fs.Session = {
  use std.fs
  var bytes = buffer byte
  let start = cpuTicks ()
  var n = 0
  for t in 0..TOPS {
    for d in 0..FOLDERS {
      var path = buffer 32 byte
      for b in name 116 t { push path b }
      push path 47
      for b in name 100 d { push path b }
      push path 47
      for b in name 102 (d % FILES) { push path b }
      let r = fs.open s path fs.READ (fs.any ())
      assert r.status == fs.Ok
      body t d (d % FILES) (ref bytes)
      assert sys.fs.blobs.same r.info.descriptor[32..64] (sha256 bytes)
      assert (fs.close s r.file 0 { }).status == fs.Ok
      n = n + 1
    }
  }
  print "fs_pack: opened " n " files in " (us (cpuTicks () - start)) " us\n"
}

fn main tx wchan std.fs.Attach = {
  let start = cpuTicks ()
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  print "fs_pack: mounted in " (us (cpuTicks () - start)) " us\n"
  if (std.fs.recover (ref s) (fs_client.id 1)).status != std.fs.Ok then {
    refuses (ref s)
    make (ref s)
    repeats (ref s)
  }
  check (ref s)
  var next = u64 100
  while (std.fs.recover (ref s) (fs_client.id next)).status == std.fs.Ok { next = next + 1 }
  let save = cpuTicks ()
  let _ = fs_client.save (ref s) "t05/d05/f06" "changed" next
  print "fs_pack: saved one file in " (us (cpuTicks () - save)) " us\n"
  print "fs_pack: done\n"
}

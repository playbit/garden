-- A project a little larger than Garden's own tree, with as many versions
-- open at once as the filesystem has sessions for beside its catalogue. Each
-- shows its own files and takes a save while the others are open.
const TOPS int = 12
const FOLDERS int = 28
const FILES int = 13

-- With its root.
const SIZE int = 1 + TOPS * (1 + FOLDERS * (1 + FILES))
const OPEN int = sys.fs.SESSIONS - 1
const CHANGED str = "t05/d05/f06"

fn us ticks int -> int = ticks * 1000000 / cpuHz ()

-- A file holds the names of its top folder and its own.
fn make s ref std.fs.Session = {
  use std.fs.pack fs_pack
  var p = std.fs.pack.Pack { }
  for t in 0..TOPS {
    pack.begin (ref p)
    let top = pack.folder (ref p) (-1) ""
    for d in 0..FOLDERS {
      let folder = pack.folder (ref p) top (fs_pack.name 100 d)
      for f in 0..FILES {
        var body = buffer 8 byte
        for b in fs_pack.name 116 t { push body b }
        for b in fs_pack.name 102 f { push body b }
        let _ = pack.file (ref p) folder (fs_pack.name 102 f) body
      }
    }
    let base = std.fs.lookup s 1
    assert (pack.send s (ref p) base (fs_pack.name 116 t) (fs_client.id (u64 (t + 1)))).status == std.fs.Ok
    assert (std.fs.close s base.file 0 { }).status == std.fs.Ok
  }
}

-- Main and the branches that were made from it, in the order of their names.
fn version i int -> buffer 8 byte = fs_pack.name 98 i

fn made = {
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view std.fs.MAIN
  make (ref trunk)
  let start = fs_project_branches.selected trunk
  for i in 1..OPEN { fs_project_branches.fork s (version i) start (u64 (100 + i)) }
}

fn opened = {
  var s = fs_project_branches.catalogue ()
  var open = arr OPEN std.fs.Session
  for i in 0..OPEN {
    let file = if i == 0 then std.fs.MAIN else (fs_project_branches.entry s (version i)).file
    let start = cpuTicks ()
    open[i] = fs_project_branches.view file
    print "fs_views: version " i " opened in " (us (cpuTicks () - start)) " us\n"
  }
  for turn in 0..2 {
    let start = cpuTicks ()
    for i in 0..OPEN {
      let own = ref open[i]
      let n = u64 (200 + i)
      if (std.fs.recover own (fs_client.id n)).status == std.fs.Missing then { fs_client.save own CHANGED (version i) n }
      fs_client.body own CHANGED (version i)
      fs_client.body own "t11/d27/f12" "t11f12"
    }
    print "fs_views: " (if turn == 0 then "a save" else "a read") " in each version in " (us (cpuTicks () - start)) " us\n"
  }
  print "fs_views: " OPEN " versions of " SIZE " files and folders are open\n"
}

fn main = {
  let stage = fs_project_branches.next 1
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-is-large") sys.fs.MOUNT_COLLECTION stage 20000
  if stage == 0 then made () else opened ()
  fs_project_branches.done stage 1
  drop worker
}

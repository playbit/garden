-- The first ID's final digit selects a power-cut boundary for this disk.
-- Only the issuing mount's public API creates the fixture and reads it back.
fn boundary cut int, point int = {
  if cut == point then {
    print "fs: mutation power cut " point "\n"
    blobs.stop ()
  }
}

fn exercise root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let work = fs_client.save s "work" "scope" 1
  let drafts = fs_client.save s "work/Drafts" "folder" 2
  let report = fs_client.save s "work/Drafts/report" "report" 3
  let notes = fs_client.save s "work/Drafts/notes" "notes" 4
  let cut = work.file % 10
  var grant = fs_namespace.delegated root work.file
  let file = fs_moves.reader (ref grant) "Drafts/report"
  let dest = fs.lookup grant work.file
  assert dest.status == fs.Ok
  boundary cut 0
  if let tx = grant.tx then {
    try send tx fs.Request { op = fs.MOVE, file = file.file, destination = dest.file, filesystem = work.filesystem, path = "report", request = fs_client.id 5 }
  } else panic "missing move session"
  drop grant
  loop {
    let moved = fs.open s "work/report" fs.READ (fs.any ())
    if moved.status == fs.Ok then {
      assert fs_moves.samebody moved.info report
      fs_namespace.release s moved.file
      break
    }
    assert moved.status == fs.Missing
  }
  boundary cut 1
  var second = fs_namespace.delegated root work.file
  let folder = fs_moves.reader (ref second) "Drafts"
  boundary cut 2
  if let tx = second.tx then {
    try send tx fs.Request { op = fs.DELETE, file = folder.file, request = fs_client.id 6 }
  } else panic "missing delete session"
  drop second
  loop {
    let observed = fs.lookup s notes.file
    if observed.status == fs.Missing then break
    assert observed.status == fs.Ok
    fs_namespace.release s observed.file
  }
  boundary cut 3
  var again = fs_namespace.delegated root work.file
  let newfolder = fs_client.save (ref again) "Drafts" "new folder" 7
  let newfile = fs_client.save (ref again) "Drafts/report" "new report" 8
  assert newfolder.file != drafts.file && newfile.file != report.file
  boundary cut 4
}

fn saved s ref std.fs.Session, n u64 -> std.fs.FileInfo = {
  let r = std.fs.recover s (fs_client.id n)
  assert r.status == std.fs.Ok
  r.info
}

fn leaf s ref std.fs.Session, iter std.fs.Token, name str, info std.fs.FileInfo, body str = {
  let child = fs_namespace.entry s iter name
  assert fs_moves.samebody child.info info && std.fs.same child.info.revision info.revision
  fs_client.reads s child.file body
  let children = fs_moves.listing s child.file
  fs_moves.end s children
  fs_namespace.release s child.file
}

-- Retry both uncertain requests against the reused names. Each must
-- return its historical reply, without applying to these new IDs.
fn verify root ref std.fs.Root, s ref std.fs.Session, work std.fs.FileInfo = {
  use std.fs
  let cut = work.file % 10
  let drafts = saved s 2
  let report = saved s 3
  let notes = saved s 4
  let top = fs_moves.listing s (fs.any ())
  fs_moves.listed s top "work" work
  fs_moves.end s top
  fs_moves.check s "work" work "scope"
  var grant = fs_namespace.delegated root work.file
  for n in 1..9 {
    let own = fs.recover s (fs_client.id (u64 n))
    let sub = fs.recover grant (fs_client.id (u64 n))
    assert own.status == (if n <= 4 then fs.Ok else fs.Missing)
    let present = n == 5 && cut >= 1 || n == 6 && cut >= 3 || n >= 7 && cut == 4
    assert sub.status == (if present then fs.Ok else fs.Missing)
  }
  var moved = report
  if cut >= 1 then {
    moved.revision = fs.Token { report.revision.epoch, 5 }
    let receipt = saved (ref grant) 5
    assert fs_moves.samebody receipt moved && fs.same receipt.revision moved.revision
  }
  if cut >= 3 then {
    let receipt = saved (ref grant) 6
    assert fs_moves.samebody receipt drafts && fs.same receipt.revision drafts.revision
    assert (fs.lookup grant drafts.file).status == fs.Missing && (fs.lookup grant notes.file).status == fs.Missing
  }
  if cut == 4 then {
    let parent = fs.lookup grant work.file
    let newfolder = fs_moves.reader (ref grant) "Drafts"
    let newfile = fs_moves.reader (ref grant) "Drafts/report"
    let replay = fs.move grant newfile parent "report" 0 (fs_client.id 5)
    let removed = fs.delete grant newfolder.file (fs_client.id 6)
    assert replay.status == fs.Ok && fs_moves.samebody replay.info moved && fs.same replay.info.revision moved.revision
    assert removed.status == fs.Ok && fs_moves.samebody removed.info drafts && fs.same removed.info.revision drafts.revision
    fs_namespace.release (ref grant) parent.file
    fs_namespace.release (ref grant) newfolder.file
    fs_namespace.release (ref grant) newfile.file
  }
  let items = fs_moves.listing (ref grant) (fs.any ())
  if cut != 3 then {
    let want = if cut == 4 then saved (ref grant) 7 else drafts
    let bytes = if cut == 4 then "new folder" else "folder"
    fs_moves.check (ref grant) "Drafts" want bytes
    let folder = fs_namespace.entry (ref grant) items "Drafts"
    assert fs_moves.samebody folder.info want && fs.same folder.info.revision want.revision
    let children = fs_moves.listing (ref grant) folder.file
    if cut < 3 then leaf (ref grant) children "notes" notes "notes"
    if cut == 0 then leaf (ref grant) children "report" report "report"
    if cut == 4 then {
      let fresh = saved (ref grant) 8
      leaf (ref grant) children "report" fresh "new report"
    }
    fs_moves.end (ref grant) children
    fs_namespace.release (ref grant) folder.file
  }
  if cut >= 1 then leaf (ref grant) items "report" moved "report"
  fs_moves.end (ref grant) items
  print "fs: complete tree and receipts after cut " cut "\n"
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let work = fs.recover s (fs_client.id 1)
  if work.status == fs.Missing then exercise (ref root) (ref s) else {
    assert work.status == fs.Ok
    verify (ref root) (ref s) work.info
  }
}

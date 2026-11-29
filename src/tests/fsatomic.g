-- The first ID's final digit selects a power-cut boundary for this disk.
-- Only the issuing mount's public API creates the fixture and reads it back.
fn boundary cut int, point int = {
  if cut == point then {
    print "fs: mutation power cut " point "\n"
    blobs.stop ()
  }
}

fn exercise root ref std.fs.Root, s ref std.fs.Session = {
  let work = fsclient.save s "work" "scope" 1
  let drafts = fsclient.save s "work/Drafts" "folder" 2
  let report = fsclient.save s "work/Drafts/report" "report" 3
  let notes = fsclient.save s "work/Drafts/notes" "notes" 4
  let cut = work.file % 10
  var grant = fsnamespace.delegated root work.file
  let file = fsmoves.reader (ref grant) "Drafts/report"
  let dest = std.fs.lookup grant work.file
  assert dest.status == std.fs.Ok
  boundary cut 0
  if let tx = grant.tx then {
    try send tx std.fs.Request { op = std.fs.MOVE, file = file.file, destination = dest.file, filesystem = work.filesystem, path = "report", request = fsclient.id 5 }
  } else panic "missing move session"
  drop grant
  loop {
    let moved = std.fs.open s "work/report" std.fs.READ (std.fs.any ())
    if moved.status == std.fs.Ok then {
      assert fsmoves.samebody moved.info report
      fsnamespace.release s moved.file
      break
    }
    assert moved.status == std.fs.Missing
  }
  boundary cut 1
  var second = fsnamespace.delegated root work.file
  let folder = fsmoves.reader (ref second) "Drafts"
  boundary cut 2
  if let tx = second.tx then {
    try send tx std.fs.Request { op = std.fs.DELETE, file = folder.file, request = fsclient.id 6 }
  } else panic "missing delete session"
  drop second
  loop {
    let observed = std.fs.lookup s notes.file
    if observed.status == std.fs.Missing then break
    assert observed.status == std.fs.Ok
    fsnamespace.release s observed.file
  }
  boundary cut 3
  var again = fsnamespace.delegated root work.file
  let newfolder = fsclient.save (ref again) "Drafts" "new folder" 7
  let newfile = fsclient.save (ref again) "Drafts/report" "new report" 8
  assert newfolder.file != drafts.file && newfile.file != report.file
  boundary cut 4
}

fn saved s ref std.fs.Session, n u64 -> std.fs.FileInfo = {
  let r = std.fs.recover s (fsclient.id n)
  assert r.status == std.fs.Ok
  r.info
}

fn leaf s ref std.fs.Session, iter std.fs.Token, name str, info std.fs.FileInfo, body str = {
  let child = fsnamespace.entry s iter name
  assert fsmoves.samebody child.info info && std.fs.same child.info.revision info.revision
  fsclient.reads s child.file body
  let children = fsmoves.listing s child.file
  fsmoves.end s children
  fsnamespace.release s child.file
}

-- Retry both uncertain requests against the reused names. Each must
-- return its historical reply, without applying to these new IDs.
fn verify root ref std.fs.Root, s ref std.fs.Session, work std.fs.FileInfo = {
  let cut = work.file % 10
  let drafts = saved s 2
  let report = saved s 3
  let notes = saved s 4
  let top = fsmoves.listing s (std.fs.any ())
  fsmoves.listed s top "work" work
  fsmoves.end s top
  fsmoves.check s "work" work "scope"
  var grant = fsnamespace.delegated root work.file
  for n in 1..9 {
    let own = std.fs.recover s (fsclient.id (u64 n))
    let sub = std.fs.recover grant (fsclient.id (u64 n))
    assert own.status == (if n <= 4 then std.fs.Ok else std.fs.Missing)
    let present = n == 5 && cut >= 1 || n == 6 && cut >= 3 || n >= 7 && cut == 4
    assert sub.status == (if present then std.fs.Ok else std.fs.Missing)
  }
  var moved = report
  if cut >= 1 then {
    moved.revision = std.fs.Token { report.revision.epoch, 5 }
    let receipt = saved (ref grant) 5
    assert fsmoves.samebody receipt moved && std.fs.same receipt.revision moved.revision
  }
  if cut >= 3 then {
    let receipt = saved (ref grant) 6
    assert fsmoves.samebody receipt drafts && std.fs.same receipt.revision drafts.revision
    assert (std.fs.lookup grant drafts.file).status == std.fs.Missing && (std.fs.lookup grant notes.file).status == std.fs.Missing
  }
  if cut == 4 then {
    let parent = std.fs.lookup grant work.file
    let newfolder = fsmoves.reader (ref grant) "Drafts"
    let newfile = fsmoves.reader (ref grant) "Drafts/report"
    let replay = std.fs.move grant newfile parent "report" 0 (fsclient.id 5)
    let removed = std.fs.delete grant newfolder.file (fsclient.id 6)
    assert replay.status == std.fs.Ok && fsmoves.samebody replay.info moved && std.fs.same replay.info.revision moved.revision
    assert removed.status == std.fs.Ok && fsmoves.samebody removed.info drafts && std.fs.same removed.info.revision drafts.revision
    fsnamespace.release (ref grant) parent.file
    fsnamespace.release (ref grant) newfolder.file
    fsnamespace.release (ref grant) newfile.file
  }
  let items = fsmoves.listing (ref grant) (std.fs.any ())
  if cut != 3 then {
    let want = if cut == 4 then saved (ref grant) 7 else drafts
    let bytes = if cut == 4 then "new folder" else "folder"
    fsmoves.check (ref grant) "Drafts" want bytes
    let folder = fsnamespace.entry (ref grant) items "Drafts"
    assert fsmoves.samebody folder.info want && std.fs.same folder.info.revision want.revision
    let children = fsmoves.listing (ref grant) folder.file
    if cut < 3 then leaf (ref grant) children "notes" notes "notes"
    if cut == 0 then leaf (ref grant) children "report" report "report"
    if cut == 4 then {
      let fresh = saved (ref grant) 8
      leaf (ref grant) children "report" fresh "new report"
    }
    fsmoves.end (ref grant) children
    fsnamespace.release (ref grant) folder.file
  }
  if cut >= 1 then leaf (ref grant) items "report" moved "report"
  fsmoves.end (ref grant) items
  print "fs: complete tree and receipts after cut " cut "\n"
}

fn main = {
  let tx, unused = endpoint std.fs.Attach
  var root = std.fs.Root { tx }
  var s = fsclient.connected (ref root)
  let work = std.fs.recover s (fsclient.id 1)
  if work.status == std.fs.Missing then exercise (ref root) (ref s) else {
    assert work.status == std.fs.Ok
    verify (ref root) (ref s) work.info
  }
}

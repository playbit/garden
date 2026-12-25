-- Wait on the pulling mount while another writer's groups merge into it.
-- The left partition replaced the body. It also deleted the folder that the
-- right one replaced, which changes nothing a reader of that folder sees.
fn waiting grant std.fs.Session, info std.fs.FileInfo, woke wchan std.fs.Status = {
  var s = grant
  let _ = send woke (std.fs.wait s (fs_aliases.reference info) info.revision)
}

-- The pair moves metadata alone, so the new revision has no bytes here.
-- The reply still names it, and the pinned reader keeps the old ones.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_namespace.delegated (ref root) 100
  let body = fs_moves.reader (ref s) "body"
  let folder = fs_moves.reader (ref s) "Other"
  fs_client.reads (ref s) body.file "right body"
  let quiet, wakes = channel fs.Status 1
  let _ = spawn coro waiting (fs_wait.reading (ref root) folder.info.file) folder.info quiet
  print "fspeer: waiting for a merge\n"
  assert fs.wait s (fs_aliases.reference body.info) body.info.revision == fs.Ok
  let merged = fs.lookup s body.info.file
  assert merged.status == fs.Unavailable && merged.info.file == body.info.file
  assert !fs.same merged.info.revision body.info.revision
  fs_client.reads (ref s) body.file "right body"
  select {
    recv wakes _ => panic "a merge that kept the folder woke its reader"
    default => { }
  }
  let r = merged.info.revision
  print "fspeer: merge woke a reader at " r.epoch[0] " " r.epoch[1] " " r.serial "\n"
}

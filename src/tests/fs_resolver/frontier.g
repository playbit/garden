-- One shared birth, two concurrent descendants and an unrelated local birth.
-- Only the first three can be in the author's context.
fn accepts wire str -> bool = {
  use sys.fs
  var saved = fs.Saved { }
  var c = fs.publication.Command { }
  var ctx = buffer fs.resolver.Stamp
  if fs.compact.unpack wire c saved ctx != std.fs.Ok then return false
  assert ctx.len == 3 && saved.small && saved.body[0] == 120
  for i in 0..3 { assert fs.resolver.same ctx[i] log[i].edit.stamp }
  let tips = fs.compact.parents ctx
  assert tips.len == 2 && std.fs.same tips[0] (fs.publication.token ctx[2]) && std.fs.same tips[1] (fs.publication.token ctx[1])
  fs.blobs.same fs.copies.rows[0].info.descriptor (std.fs.blobinfo 1 0 0 (sha256 "x"))
}

fn cases = {
  use sys.fs.publication sys.fs sys.fs.membership.journal
  reset ()
  let base = edit 0 1 ""
  submit base (birth base 2 1 "Weather" "root")
  let left = edit 1 2 ""
  submit left (birth left 3 2 "left" "L")
  let right = edit 1 3 ""
  submit right (birth right 4 2 "right" "R")
  let extra = edit 0 4 ""
  submit extra (birth extra 5 1 "local" "extra")
  publication.groups = log
  var wire = arr 157 byte
  store wire 0 (load u64 "GRDNFIL8" 0)
  store wire 8 std.fs.RequestId { 17, 4 }
  store wire 40 (u64 5)
  store wire 56 (u64 4)
  store wire 64 (int 1)
  store wire 72 (int 2)
  store wire 104 (u16 2)
  wire[107] = 1
  wire[156] = 120
  store wire 108 (publication.token left.stamp)
  store wire 132 (publication.token right.stamp)
  assert !accepts wire
  fs.project = true
  journal.current.pinned = true
  assert !accepts wire
  journal.current.pinned = false
  assert accepts wire && !accepts wire[0..156]
  store wire 108 (publication.token base.stamp)
  assert !accepts wire
  store wire 108 (publication.token right.stamp)
  assert !accepts wire
  store wire 132 (publication.token left.stamp)
  assert !accepts wire
  store wire 108 (u64 99)
  assert !accepts wire
  fs.project = false
}

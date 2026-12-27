-- What a refused command leaves, and one body that two closed branches had.
const BIG int = fs_branch_collect.BODY

const SMALL int = 65536

fn client port wchan std.fs.Attach, step wchan int, cue rchan bool = {
  use std.fs
  fs_project_branches.root = fs.Root { port }
  var s = fs_project_branches.catalogue ()
  var trunk = fs_project_branches.view (fs_project_branches.entry s "Main").file
  let empty = fs_project_branches.selected trunk
  var x = fs_project_branches.view (fs_project_branches.fork s "X" empty 1).file
  var y = fs_project_branches.view (fs_project_branches.fork s "Y" empty 2).file
  assert fs_branch_collect.writes x "map" BIG 2 3 == fs.Ok
  let f = fs.open x "map" fs.READ (fs.any ())
  let top = fs.lookup y 1
  let late = fs.result (fs.call y { op = fs.COPY_PREPARE, destination = top.file, filesystem = top.info.filesystem, path = "late", request = fs_client.id 4 })
  assert late.status == fs.Ok
  var packet = fs.call x { op = fs.COPY_EXPORT, file = f.file, expected = late.file, filesystem = f.info.filesystem }
  assert packet.status == fs.Ok
  assert (fs.copybetween x f y top "map" 0 (fs_client.id 5)).status == fs.Ok
  let copied = fs_project_branches.selected y
  assert fs_branch_collect.shut s "X" 6 == fs.Ok
  assert fs_branch_collect.shut s "Y" 7 == fs.Ok

  -- A copy to a closed branch is refused. It did not bring this body.
  let refused = fs.call y { op = fs.COPY_IMPORT, file = late.file, memory = packet.memory, count = packet.count, request = fs_client.id 4 }
  assert refused.status == fs.Missing
  drop x
  drop y
  let status, view = fs.exact (ref fs_project_branches.root) (sha256 copied)
  assert status == fs.Ok
  drop view
  fs_project_branches.names s "Main "
  try send step 0
  assert try recv cue

  -- The sweep stopped at X, and the body that went was also Y's.
  let again = fs_client.opened s "Again" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  fs_client.put s again 0 copied
  assert (fs.close s again fs.SYNC (fs_client.id 8)).status == fs.Missing
  try send step 1
  assert try recv cue
  assert fs_branch_collect.writes trunk "map" SMALL 3 9 == fs.Full
  try send step 2
  assert try recv cue
}

fn refused = {
  use sys.fs
  let step, steps = channel int 1
  let cue, cues = channel bool 1
  let _ = try spawn cell client (clone fs_project_branches.root.tx) step cues
  assert try recv steps == 0
  trim fs.copies.rows
  var cursor = 0
  while !fs.retention.reclaim cursor {
    -- The service has yet to see that the sessions on the views ended.
    cursor = 0
    yield ()
  }
  assert cursor < fs.publication.groups.len
  try send cue true
  assert try recv steps == 1

  -- A save is refused after its body was stored, and takes it along.
  while fs.projection.witnesses.len < fs.projection.WITNESSES { push fs.projection.witnesses fs.projection.Witness { } }
  try send cue true
  assert try recv steps == 2
  let id = fs.copies.rows[0].info.blob
  assert (fs.blobs.descriptor id id).status == fs.blobs.Unavailable
  try send cue true
}

fn main = {
  let stage = fs_project_branches.next 1
  let worker = fs_project_branches.mount (try decode arr 16 byte "weather-refused!") sys.fs.MOUNT_COLLECTION stage 100
  if stage == 0 then refused ()
  fs_project_branches.done stage 1
  drop worker
}

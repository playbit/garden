-- Start the real opener with a single-file grant. A stale selection
-- must fail even though the caller has the right program and file.
fn launch opener prog std.open_file.OpenFile, root ref std.fs.Root, selected std.session.Record -> std.fs.Status = {
  let status, access = std.fs.subtree root selected.target.file
  assert status == std.fs.Ok
  let views, requests = channel std.open_file.View
  let saves, checks = channel std.open_file.Save
  let ready, answers = channel std.fs.Status
  let args = std.open_file.OpenFile { try access, selected, ready, requests, checks }
  let child = try spawn prog opener args
  let result = try recv answers
  drop views
  drop saves
  assert try await child == 0
  result
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var session = fs_client.connected (ref root)
  let entry = sourceof sketch.window.main
  let status, selected = std.session.create (ref session) "drawing" entry (fs_client.id 1)
  assert status == fs.Ok
  let opener = prog sketch.window.main
  var wrong = selected
  wrong.revision.serial = wrong.revision.serial ^ 1
  assert launch opener (ref root) wrong == fs.Conflict
  assert launch opener (ref root) selected == fs.Ok
  print "open_file: stale selection refused, drawing opened\n"
}

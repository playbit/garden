-- Record magic under k once. A record already there must hold magic.
fn marker k std.fs.Digest, magic str -> std.fs.Status = {
  var value = arr 8 byte
  let existing = recordread k 0 value
  if existing != -66 then {
    if existing < 0 then return status (blobs.failure existing)
    if existing != value.len || !blobs.same value magic then return std.fs.Damaged
    return std.fs.Ok
  }
  let staged = recordstage 8
  if staged < 0 then return status (blobs.failure staged)
  let written = recordwrite 0 magic
  if written < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure written)
  }
  let finished = recordfinish k
  if finished < 0 then return status (blobs.failure finished)
  std.fs.Ok
}

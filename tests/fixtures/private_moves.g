-- The host installs both programs before supplying their source hashes.
fn setup root ref std.fs.Root, s ref std.fs.Session, key std.fs.Digest = {
  use std.fs
  let original = sys.home.look.unhex "ORIGINAL"
  let other = sys.home.look.unhex "OTHER"
  let saved = saved_program.save s "Programs/Game" original 1
  assert recordstage 24 == 0 && recordwrite 0 (encode saved) == 0 && recordfinish key >= 0
  let folder = fs_moves.reader s "Programs"
  let game = fs_moves.reader s "Programs/Game"
  let same = fs.move s game folder "Game" 0 (fs_client.id 2)
  assert same.status == fs.Ok && fs.same same.info.revision game.info.revision
  let refused = fs_client.id 20
  assert (fs.move s game folder "Game" fs.EXCLUSIVE refused).status == fs.Occupied
  assert (fs.move s folder folder "nested" 0 refused).status == fs.Cycle
  var scope = fs_namespace.delegated root folder.info.file
  let top = fs.lookup scope folder.info.file
  assert (fs.move scope top top "hidden" 0 refused).status == fs.Denied
  let local = fs_moves.reader (ref scope) "Game"
  assert (fs.move scope local folder "outside" 0 refused).status == fs.Stale
  var viewonly = saved_program.readonly root folder.info.file
  let read = fs_moves.reader (ref viewonly) "Game"
  assert (fs.move viewonly read read "no" 0 refused).status == fs.Denied
  let editor = fs_client.opened s "Programs/Game" fs.WRITE game.info.revision
  fs_client.put s editor 0 "stale"
  let renamed = fs.move scope local top "Renamed" fs.EXCLUSIVE (fs_client.id 3)
  assert renamed.status == fs.Ok && fs_moves.samebody renamed.info game.info
  assert (fs.recover s (fs_client.id 3)).status == fs.Missing
  assert (fs.close s editor fs.SYNC refused).status == fs.Conflict
  assert (fs.recover s refused).status == fs.Missing
  let decoy = saved_program.save s "Programs/Game" other 4
  let victim = saved_program.save s "Programs/Shelf/Game" other 5
  let shelf = fs_moves.reader (ref scope) "Shelf"
  assert (fs.move scope local top "Shelf" 0 refused).status == fs.Occupied
  let outside = fs.lookup s 1
  let nested = fs_moves.reader s "Programs/Shelf"
  assert (fs.move s nested outside "Shelf" 0 (fs_client.id 9)).status == fs.Ok
  assert (fs.move scope local shelf "outside" 0 refused).status == fs.Denied
  assert (fs.recover scope refused).status == fs.Missing
  assert decoy.file != saved.file && victim.file != saved.file
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let key = sha256 "bookmark"
  var bytes = arr 24 byte
  if recordread key 0 bytes == -66 then setup (ref root) (ref s) key
  assert recordread key 0 bytes == bytes.len
  let saved = try decode fs.FileRef bytes
  let shelf = fs_moves.reader (ref s) "Shelf"
  let decoy = fs_moves.reader (ref s) "Programs/Game"
  let status, other = sys.saved_program.read (ref s) (fs_aliases.reference decoy.info)
  assert status == fs.Ok && std.ap.equal other (sys.home.look.unhex "OTHER")
  let victim = fs.recover s (fs_client.id 5)
  assert victim.status == fs.Ok && decoy.info.file != saved.file
  let id = fs_client.id 6
  let moved = fs.recover s id
  if moved.status == fs.Missing then {
    let source = fs_moves.reader (ref s) "Programs/Renamed"
    let target = fs_moves.reader (ref s) "Shelf/Game"
    assert source.info.file == saved.file && target.info.file == victim.info.file
    assert (fs.move s source shelf "Game" fs.EXCLUSIVE id).status == fs.Occupied
    print "moves: both entries intact before replacement\n"
    let result = fs.move s source shelf "Game" 0 id
    assert result.status == fs.Ok && result.info.file == saved.file
    return
  }
  assert moved.status == fs.Ok && moved.info.file == saved.file
  let retry = fs.move s decoy shelf "wrong" 0 id
  assert retry.status == fs.Ok && fs.same retry.info.revision moved.info.revision
  assert (fs.delete s decoy.file id).status == fs.Conflict
  let same = fs.move s decoy shelf "wrong" 0 (fs_client.id 2)
  let birth = fs.recover s (fs_client.id 1)
  assert same.status == fs.Ok && fs.same same.info.revision birth.info.revision
  fs_moves.missing (ref s) "Shelf/wrong"
  fs_moves.missing (ref s) "Programs/Renamed"
  assert (fs.lookup s victim.info.file).status == fs.Missing
  var viewonly = saved_program.readonly (ref root) shelf.info.file
  saved_program.refused (ref viewonly) (fs_aliases.reference decoy.info) fs.Missing
  let file = fs_moves.reader (ref s) "Shelf/Game"
  let deleted = fs.recover s (fs_client.id 7)
  if deleted.status == fs.Ok then {
    assert deleted.info.file == saved.file && file.info.file != saved.file
    saved_program.refused (ref viewonly) saved fs.Missing
    print "moves: deleted reference stayed missing after path reuse\n"
    return
  }
  assert deleted.status == fs.Missing && fs_moves.samebody file.info birth.info
  assert fs.same file.info.revision moved.info.revision
  -- Only this explicit Run hands a validated hash to the test's CLI starter.
  let opened, hash = sys.saved_program.read (ref viewonly) saved
  assert opened == fs.Ok
  print "moves: run " (sys.fs.shared.hex (try decode fs.Digest hash)) "\n"
  assert (fs.delete s file.file (fs_client.id 7)).status == fs.Ok
  let replacement = saved_program.save (ref s) "Shelf/Game" (sys.home.look.unhex "OTHER") 8
  assert replacement.file != saved.file
  saved_program.refused (ref viewonly) saved fs.Missing
  print "moves: launch record deleted and path reused\n"
}

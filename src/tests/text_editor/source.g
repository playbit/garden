-- Hands an editor one G file, as Home does, and plays the other person on
-- its branch. After the first save here comes another version, and one more
-- a while after the second, when the person has a draft. Theirs are shorter, so
-- no place in the first text still holds.
-- tests/editor-controls.py drives the window.
const NAME str = "reader.g"

const MINE str = "-- A page to read.\n\n-- In points.\nconst FONT_SIZE int = 14 -- try 20\n\nconst LINE_HEIGHT int = FONT_SIZE * 3 / 2\n\nconst MARGIN int = 32\nconst GAP int = other.SPACE\n"
const THEIRS str = "-- In points.\nconst FONT_SIZE int = 18 -- try 20\n\nconst LINE_HEIGHT int = FONT_SIZE * 3 / 2\n\nconst MARGIN int = 40\nconst GAP int = other.SPACE\n"
const LATER str = "-- In points.\nconst FONT_SIZE int = 18 -- try 20\n\nconst LINE_HEIGHT int = FONT_SIZE * 3 / 2\n\nconst MARGIN int = 50\nconst GAP int = other.SPACE\n"

fn contents s ref std.fs.Session, target std.fs.FileRef -> std.fs.Token = {
  use std.fs
  let file = fs.lookup s target.file
  assert file.status == fs.Ok
  var bytes = arr 1024 byte
  let status, n = fs.read s file.file 0 bytes
  assert status == fs.Ok && (fs.close s file.file 0 { }).status == fs.Ok
  print "file:\n" bytes[0..n] "file ends\n"
  file.info.revision
}

fn main startup std.start.Grants = {
  use std.fs
  var grants = startup
  let out = grants.sceneout
  let inbox = grants.scenein
  let attach, requests = channel fs.Attach 1
  let service = try spawn cell saved_program.mount "reader" requests 1 2
  var root = fs.Root { attach }
  var files = fs_client.connected (ref root)
  let file = fs_client.save (ref files) NAME MINE 1
  let grant = fs_namespace.delegated (ref root) file.file
  let status, watch = fs.readonly (ref root) file.file
  assert status == fs.Ok
  let target = fs.FileRef { file.filesystem, file.file }
  var name = buffer 255 byte
  for b in NAME { push name b }
  let close, closing = channel bool 1
  let child = try spawn prog editor.main sys.text_editor.Open { grant, try watch, target, name, try out, try inbox, closing, None, name }
  var seen = file.revision
  for turn in 0..3 {
    assert fs.wait (ref files) target seen == fs.Ok
    seen = contents (ref files) target
    if turn == 0 then seen = (fs_client.save (ref files) NAME THEIRS 2).revision
    if turn == 1 then {
      std.time.sleep 5sec
      seen = (fs_client.save (ref files) NAME LATER 3).revision
    }
  }
  drop close
  drop child
  drop service
}

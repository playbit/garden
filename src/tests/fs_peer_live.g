-- Two people take turns on one file over a live link. Each birth interval
-- tells its program who starts. The second person's saves are queued, so
-- the owner makes them durable before it sends them. One is larger than
-- the link sends without credit.
const TURNS int = 8

const LARGE int = 700000

-- Receipts from both ends meet in one history, so the numbers must differ.
-- A save without an effect is a receipt all the same, and the last to cross.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let mine = fs_client.save (ref s) "turns" "own" (u64 (walltime ()))
  let first = mine.file < 2000
  var seen = fs.any ()
  for turn in 0..TURNS {
    if turn % 2 == 0 == first then {
      let edit = fs.open (ref s) "team/body" fs.WRITE seen
      assert edit.status == fs.Ok
      fs_client.put (ref s) edit.file 0 "abcdefgh"[turn..turn + 1]
      if turn == 3 then fs_client.put (ref s) edit.file (LARGE - 1) "!"
      fs_client.closeok (ref s) edit.file (if first then fs.SYNC else 0) (u64 (901 + turn))
    }
    loop {
      let now = fs.open (ref s) "team/body" fs.READ (fs.any ())
      if now.status != fs.Ok then print "fspeer: turn " turn " read gave " (int (u32 now.status)) "\n"
      assert now.status == fs.Ok
      var bytes = arr 64 byte
      let read, n = fs.read (ref s) now.file 0 bytes
      let size = load int now.info.descriptor 8
      if size == LARGE then {
        let tail, one = fs.read (ref s) now.file (LARGE - 1) bytes[1..64]
        assert tail == fs.Ok && one == 1 && bytes[1] == byte 33
      } else assert size == n
      assert read == fs.Ok && (fs.close (ref s) now.file 0 (fs_client.noid ())).status == fs.Ok
      seen = now.info.revision
      if bytes[0] == "abcdefgh"[turn] then break
      let woke = fs.wait (ref s) fs.FileRef { now.info.filesystem, now.info.file } seen
      if woke != fs.Ok then print "fspeer: turn " turn " wait gave " (int (u32 woke)) "\n"
      assert woke == fs.Ok
    }
  }
  if first then fs_aliases.metadata (ref s) "team/body" fs.EDIT_INFO (fs_aliases.kind "") 950
  print "fspeer: took turns\n"
}

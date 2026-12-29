-- run: scene_late: what a client did not take waited for it in order, up to a bound of its own; a new size, a move and a scroll took the place of one that waited; nothing of a client that went reached the next in its slot
-- What waits for a client whose Channel is full (std.scene.host.post,
-- docs/m5.md 4), with no display: two clients of the host, whose
-- Channels this program holds the other ends of.
-- The first takes nothing. Its Channel holds 16 keys and its line
-- INPUTS more; the next key is lost. The line has places left for what
-- input must not crowd out: two frames, a size, which goes when a newer
-- one comes to the end, and four ends, and after another frame none.
-- The second client meanwhile hears each key at once. Then the first
-- takes them all, in the order they were sent.
-- A move over a node takes the place of the move over it that waits last,
-- and so does a group's offset. The oldest that waits is its sender's,
-- so a move or a size there is taken as it was.
-- A client that goes takes what waited with it, its Channel closes, and
-- the next in its slot hears only its own. One that closed its Channel is
-- sent no more.
fn main = {
  use std.scene.host std.scene
  let fwdtx, _ = channel host.Fwd
  var peers = host.PeerCaps { fwdtx = fwdtx }
  let first, slow = channel scene.Msg 16
  let second, quick = channel scene.Msg 16
  attach peers 1 first
  attach peers 2 second
  for i in 0..16 + host.INPUTS {
    assert host.post peers 0 (key i)
    assert host.post peers 1 (key i)
    assert code (try recv quick) == i
  }
  assert !host.post peers 0 (key 999)
  assert host.post peers 0 (frame 1) && host.post peers 0 (size 100)
  assert host.post peers 0 (frame 2) && host.post peers 0 (size 200)
  for id in 1..5 {
    assert host.post peers 0 (encode scene.Ended { kind = scene.MsgEnded, node = u32 id })
  }
  assert host.post peers 0 (frame 3) && !host.post peers 0 (frame 4) && !host.post peers 0 (key 999)
  assert host.post peers 0 (size 300)
  for i in 0..16 + host.INPUTS { assert code (try recv slow) == i }
  assert (try decode scene.Frame (try recv slow)).frame == 1
  assert (try decode scene.Frame (try recv slow)).frame == 2
  for id in 1..5 { assert (try decode scene.Ended (try recv slow)).node == u32 id }
  assert (try decode scene.Frame (try recv slow)).frame == 3
  assert (try decode scene.Info (try recv slow)).w == 300
  assert empty (clone slow)
  for i in 0..17 { assert host.post peers 0 (key i) }
  for x in 0..5 { assert host.post peers 0 (point 7 scene.PointerMove x) }
  assert host.post peers 0 (point 8 scene.PointerMove 5)
  assert host.post peers 0 (point 8 scene.PointerDown 6)
  for x in 7..9 { assert host.post peers 0 (point 8 scene.PointerMove x) }
  for y in 0..3 { assert host.post peers 0 (offset 3 y) }
  assert host.post peers 0 (offset 4 3)
  for i in 0..17 { assert code (try recv slow) == i }
  for x in 4..7 { assert place (try recv slow) == x }
  assert place (try recv slow) == 8
  for y in 2..4 { assert int (try decode scene.Scrolled (try recv slow)).scrolly == y }
  assert empty (clone slow)
  for i in 0..16 { assert host.post peers 0 (key i) }
  for x in 0..3 {
    assert host.post peers 0 (point 7 scene.PointerMove x)
    yield ()
  }
  for i in 0..16 { assert code (try recv slow) == i }
  assert place (try recv slow) == 0 && place (try recv slow) == 2 && empty (clone slow)
  for i in 0..16 { assert host.post peers 0 (key i) }
  for w in 1..4 {
    assert host.post peers 0 (size w)
    yield ()
  }
  for i in 0..16 { assert code (try recv slow) == i }
  assert (try decode scene.Info (try recv slow)).w == 1
  assert (try decode scene.Info (try recv slow)).w == 3 && empty (clone slow)
  for i in 0..40 { assert host.post peers 0 (key i) }
  host.gone peers 0
  assert !host.post peers 0 (key 999)
  let third, next = channel scene.Msg 16
  attach peers 3 third
  for i in 100..140 { assert host.post peers 0 (key i) }
  for i in 100..140 { assert code (try recv next) == i }
  assert empty (clone next)
  for i in 0..16 { assert code (try recv slow) == i }
  if let _ = recv slow then panic "scene_late: FAILED: a client that went was sent more\n"
  for i in 0..40 { assert host.post peers 1 (key i) }
  drop quick
  yield ()
  yield ()
  assert !host.post peers 1 (key 999)
  print "scene_late: what a client did not take waited for it in order, up to a bound of its own; a new size, a move and a scroll took the place of one that waited; nothing of a client that went reached the next in its slot\n"
}

-- Init's message that a client is there, its Channel's other direction
-- one that nothing comes on.
fn attach peers ref std.scene.host.PeerCaps, cell int, tx wchan std.scene.Msg = {
  use std.scene.host
  let _, up = channel host.Up
  var m = host.Boot { kind = u32 sys.BootClient, cell = u32 cell, send = Some tx, recv = Some up }
  host.attach peers m
}

fn key code int -> arr byte = encode std.scene.Key { kind = std.scene.MsgKey, code = u32 code, value = std.scene.KeyDown }
fn code m std.scene.Msg -> int = int (try decode std.scene.Key m).code
fn frame id int -> arr byte = encode std.scene.Frame { kind = std.scene.MsgFrame, frame = u64 id }
fn size w int -> arr byte = encode std.scene.Info { kind = std.scene.MsgInfo, w = u32 w, h = 1 }
fn point node int, what std.scene.PointerAction, x int -> arr byte = encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = u32 node, x = f32 x }
fn place m std.scene.Msg -> int = int (try decode std.scene.Pointer m).x
fn offset node int, y int -> arr byte = encode std.scene.Scrolled { kind = std.scene.MsgScrolled, node = u32 node, scrolly = f32 y }

-- Whether nothing more comes: what a sender still holds has its turn first.
fn empty rx rchan std.scene.Msg -> bool = {
  yield ()
  select {
    recv rx _ => false
    default => true
  }
}

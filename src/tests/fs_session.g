-- What std.fs.Session promises its callers, against a peer that answers when
-- told to. One caller has the session through both frames of a long path.
-- Cancellation, a lost reply and a failed send each end it for good.
--   ./run.sh incognito=1 _build/tests/fs_session.g.bin
const DROP int = 0

const ANSWER int = 1

-- Answer, then end the session at the next turn with nothing more read.
const LAST int = 2

const LONG int = 2075

type Heard = rec op int, path int
type Peer = rec turns wchan int, heard rchan Heard

global s std.fs.Session

fn peer inbox rchan std.fs.Attach, heard wchan Heard, turns rchan int = {
  for port in inbox {
    assert send port.tx std.fs.Reply { }
    for q in port.rx {
      try send heard Heard { q.op, q.path.len }
      if q.op == std.fs.PATH_PREFIX then continue
      let turn = try recv turns
      if turn == DROP || !send port.tx std.fs.Reply { count = q.op } then break
      if turn == LAST then {
        let _ = try recv turns
        break
      }
    }
    try send heard Heard { op = -1 }
  }
}

fn opening n int -> std.fs.Status = {
  use std.fs
  var path = arr fs.PATH_MAX byte
  for i in 0..path.len { path[i] = 97 }
  (fs.open (ref s) path[0..n] fs.READ (fs.any ())).status
}

fn asking -> std.fs.Status = (std.fs.info (ref s) (std.fs.any ())).status
fn waiting -> std.fs.Status = std.fs.wait (ref s) { file = 1 } (std.fs.any ())

fn connected root ref std.fs.Root -> std.fs.Session = {
  let status, opened = std.fs.session root
  assert status == std.fs.Ok
  try opened
}

fn hears p ref Peer, op int, path int = {
  let h = try recv p.heard
  assert h.op == op && h.path == path
}

fn answered p ref Peer = {
  try send p.turns ANSWER
  assert asking () == std.fs.Ok
  hears p std.fs.INFO 0
}

-- Are both endpoints gone? This takes one that is left.
fn retired s ref std.fs.Session -> bool = {
  if let _ = s.tx then return false
  if let _ = s.rx then return false
  !s.busy
}

-- A dead session refuses at once, with nothing sent.
fn ended p ref Peer = {
  hears p (-1) 0
  assert asking () == std.fs.Offline && opening LONG == std.fs.Offline && opening 1 == std.fs.Offline
}

-- The Channel has room for the first part. The second waits for the peer.
fn check root ref std.fs.Root, p ref Peer = {
  use std.fs
  s = connected root
  let first = spawn coro opening LONG
  let rival = spawn coro asking
  hears p fs.PATH_PREFIX fs.PART
  hears p fs.OPEN (LONG - fs.PART)
  assert try await rival == fs.Busy && opening LONG == fs.Busy && opening 1 == fs.Busy
  try send p.turns ANSWER
  assert try await first == fs.Ok && !s.busy
  answered p
  let prefix = arr fs.PART byte
  let alone = fs.call (ref s) { op = fs.PATH_PREFIX }
  let other = fs.exchange (ref s) { op = fs.INFO } prefix
  let short = fs.exchange (ref s) { op = fs.OPEN } prefix[1..prefix.len]
  assert alone.status == fs.Invalid && other.status == fs.Invalid && short.status == fs.Invalid
  answered p
  let canceled = spawn coro waiting
  hears p fs.WAIT 0
  assert asking () == fs.Busy
  drop canceled
  while s.busy { yield () }
  assert retired (ref s)
  try send p.turns ANSWER
  ended p
  s = connected root
  try send p.turns DROP
  assert opening LONG == fs.Offline && retired (ref s)
  hears p fs.PATH_PREFIX fs.PART
  hears p fs.OPEN (LONG - fs.PART)
  ended p
  for long in 0..2 {
    s = connected root
    try send p.turns LAST
    assert asking () == fs.Ok
    hears p fs.INFO 0
    try send p.turns LAST
    hears p (-1) 0
    assert (if long == 1 then opening LONG else asking ()) == fs.Offline
    assert retired (ref s)
  }
  s = connected root
  try send p.turns LAST
  assert asking () == fs.Ok
  hears p fs.INFO 0
  let cut = spawn coro opening LONG
  while !s.busy { yield () }
  try send p.turns LAST
  assert try await cut == fs.Offline && retired (ref s)
  hears p (-1) 0
  var own = connected root
  assert fs.follow (ref own) { file = 1 } (fs.any ())
  hears p fs.WAIT 0
  assert own.busy
  try send p.turns ANSWER
  if let rx = own.rx then {
    let reply = try recv rx
    assert reply.count == fs.WAIT
    own.rx = Some rx
  }
  try send p.turns ANSWER
  assert (fs.info (ref own) (fs.any ())).status == fs.Ok && !own.busy
  hears p fs.INFO 0
  drop own
  hears p (-1) 0
}

fn main = {
  for apart in 0..2 {
    let attach, inbox = channel std.fs.Attach 1
    let tell, heard = channel Heard 4
    let turns, told = channel int 1
    var p = Peer { turns, heard }
    var root = std.fs.Root { attach }
    if apart == 0 then {
      let _ = spawn coro peer inbox tell told
      check (ref root) (ref p)
      print "fs_session: in this cell ok\n"
    } else {
      let _ = try spawn cell peer inbox tell told
      check (ref root) (ref p)
      print "fs_session: in another cell ok\n"
    }
  }
}

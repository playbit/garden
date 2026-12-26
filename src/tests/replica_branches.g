-- Ordinary files standing in for project branches, until the filesystem
-- owner's branch entries replace this module. An entry under branches names
-- the selected saves. A save names its parents and carries the display's
-- value. Nothing here is a stored format of Garden.
type Writer = rec
  root std.fs.Root,
  session std.fs.Session,
  client u64,
  next u64

const MOST int = 4

-- One selected save. Its parents are its whole ancestry: what else this
-- replica happens to hold is not part of it.
type Save = rec file int, parents buffer MOST int, value buffer 64 byte

type View = rec revision std.fs.Token, closed bool, heads buffer MOST Save

-- The seed births its files in this order.
const WEATHER int = 100

const MAIN int = 104
const ANNA int = 105
const BEN int = 106

fn writer tx wchan std.fs.Attach, client u64 -> Writer = {
  var root = std.fs.Root { tx }
  let session = fs_client.connected (ref root)
  Writer { root, session, client, 0 }
}

fn name branch int -> str = if branch == MAIN then "Main" else if branch == ANNA then "Anna" else "Ben"

fn decimal out ref buffer byte, n int = {
  var unit = 1
  while n / unit > 9 { unit = unit * 10 }
  while unit > 0 {
    push out (byte (48 + n / unit % 10))
    unit = unit / 10
  }
}

-- The same step of a rebooted program finds its own receipt.
fn request w ref Writer -> std.fs.RequestId = {
  w.next = w.next + 1
  std.fs.RequestId { w.client, w.next }
}

fn finish w ref Writer, f std.fs.Token, bytes str, flags int, id std.fs.RequestId -> std.fs.FileInfo = {
  fs_client.put (ref w.session) f 0 bytes
  let saved = std.fs.close (ref w.session) f flags id
  assert saved.status == std.fs.Ok
  saved.info
}

fn create w ref Writer, path str, bytes str, flags int -> std.fs.FileInfo = {
  use std.fs
  let id = request w
  let kept = fs.recover (ref w.session) id
  if kept.status == fs.Ok then return kept.info
  let opened = fs.open (ref w.session) path (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  assert opened.status == fs.Ok
  finish w opened.file bytes flags id
}

-- Read a selected save by identity. A visible selection whose save is not
-- here, or not whole, is the failure this test is for.
fn fetch w ref Writer, file int -> Save = {
  use std.fs
  let found = fs.lookup (ref w.session) file
  assert found.status == fs.Ok && found.info.file == file
  var bytes = arr 96 byte
  let status, n = fs.read (ref w.session) found.file 0 bytes
  assert status == fs.Ok && n == load int found.info.descriptor 8
  assert (fs.close (ref w.session) found.file 0 (fs_client.noid ())).status == fs.Ok
  var save = Save { file = file }
  var i = 0
  while bytes[i] != 124 {
    var id = 0
    while bytes[i] != 44 {
      id = id * 10 + int bytes[i] - 48
      i = i + 1
    }
    push save.parents id
    i = i + 1
  }
  for b in bytes[i + 1..n] { push save.value b }
  save
}

fn selected w ref Writer, blob std.fs.Digest -> Save = {
  use std.fs
  let granted, pin = fs.pin (ref w.root) blob
  assert granted == fs.Ok
  var reader = try pin
  let mapped, _, bytes = fs.mappayload (ref reader)
  assert mapped == fs.Ok
  var id = 0
  for b in bytes { id = id * 10 + int b - 48 }
  fetch w id
}

fn observe w ref Writer, branch int -> View = {
  use std.fs
  let entry = fs.lookup (ref w.session) branch
  assert entry.status == fs.Ok
  var view = View { revision = entry.info.revision, closed = sys.fs.blobs.same entry.info.kind "closed" }
  loop {
    let status, head = fs.head (ref w.session) entry.file view.heads.len
    if status == fs.End then break
    assert status == fs.Ok
    push view.heads (selected w head.blob)
  }
  assert view.heads.len > 0
  assert (fs.close (ref w.session) entry.file 0 (fs_client.noid ())).status == fs.Ok
  view
}

-- Sleep on the entry until it selects this many saves, one with this value.
-- A linked branch can be waited for before it has arrived.
fn watch w ref Writer, branch int, count int, value str -> View = {
  use std.fs
  var seen = fs.any ()
  loop {
    let target = fs.FileRef { filesystem = home w, file = branch }
    assert fs.wait (ref w.session) target seen == fs.Ok
    let view = observe w branch
    for save in view.heads {
      if view.heads.len == count && sys.fs.blobs.same save.value value then {
        print "replica: " (name branch) " shows " value " among " count "\n"
        return view
      }
    }
    seen = view.revision
  }
  View { }
}

-- Any session can name its filesystem from the root.
fn home w ref Writer -> arr 16 byte = {
  use std.fs
  let root = fs.lookup (ref w.session) 1
  assert root.status == fs.Ok
  assert (fs.close (ref w.session) root.file 0 (fs_client.noid ())).status == fs.Ok
  root.info.filesystem
}

-- Advance one branch against the exact heads in view. The save is complete
-- before the entry selects it, and the entry's close waits for both.
fn save w ref Writer, branch int, view View, value str -> std.fs.FileInfo = {
  use std.fs
  var body = buffer byte
  for head in view.heads {
    decimal body head.file
    push body 44
  }
  push body 124
  for b in value { push body b }
  var path = buffer byte
  for b in "Weather/saves/" { push path b }
  for b in value { push path b }
  let made = create w path body 0
  let id = request w
  var kept = fs.recover (ref w.session) id
  if kept.status != fs.Ok then {
    var text = buffer byte
    decimal text made.file
    let target = fs.FileRef { made.filesystem, branch }
    let edit = fs.replace (ref w.session) target view.revision
    assert edit.status == fs.Ok
    kept.info = finish w edit.file text fs.SYNC id
  }
  fs_peer_left.author kept.info
  print "replica: saved " value " on " (name branch) "\n"
  kept.info
}

-- Whether a run before a power cut finished the next save. What it saw then
-- may be gone from view.
fn saved w ref Writer -> bool = {
  let last = std.fs.RequestId { w.client, w.next + 2 }
  (std.fs.recover (ref w.session) last).status == std.fs.Ok
}

fn advance w ref Writer, branch int, value str = {
  let view = observe w branch
  save w branch view value
}

fn close w ref Writer, branch int = {
  use std.fs
  let id = request w
  if (fs.recover (ref w.session) id).status == fs.Ok then return
  var path = buffer byte
  for b in "Weather/branches/" { push path b }
  for b in name branch { push path b }
  let view = observe w branch
  let entry = fs.open (ref w.session) path fs.EDIT_INFO view.revision
  assert entry.status == fs.Ok
  assert (fs.setinfo (ref w.session) entry.file (fs_aliases.kind "closed")).status == fs.Ok
  let done = fs.close (ref w.session) entry.file fs.SYNC id
  assert done.status == fs.Ok
  fs_peer_left.author done.info
  print "replica: closed " (name branch) "\n"
}

-- A test gateway composes two local mounts and a picker. Only the gateway
-- holds the init and Source connections. The picker owns its bookmarks.
fn mount rx rchan std.fs.Attach, id byte, first int = {
  var m = sys.fs.Mount { root = rx, first = first, last = first + 9 }
  m.filesystem[0] = id
  m.epoch[0] = u64 first
  sys.fs.run m std.fs.Ok
}

fn readonly root ref std.fs.Root, scope int -> std.fs.Session = {
  let status, s = std.fs.readonly root scope
  assert status == std.fs.Ok
  try s
}

fn save s ref std.fs.Session, name str, hash sys.saved_program.Hash, n u64 -> std.fs.FileRef = {
  let status, key = sys.saved_program.save s name hash (fs_client.id n)
  assert status == std.fs.Ok
  key
}

fn refused s ref std.fs.Session, key std.fs.FileRef, status std.fs.Status = {
  let actual, _ = sys.saved_program.read s key
  assert actual == status
}

-- Replace the bytes after lookup. Only the next lookup sees the edit.
fn picker start wchan sys.saved_program.Start, setup wchan wchan sys.saved_program.Hash = {
  use std.fs sys.saved_program std.ap
  let key = sha256 "bookmark"
  var bytesref = arr 24 byte
  let size = recordread key 0 bytesref
  let fresh = size == -66
  let tx, rx = channel fs.Attach 1
  let _ = try spawn cell mount "index" rx 1 (if fresh then 100 else 110)
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  if fresh then {
    let out, hashes = channel saved_program.Hash
    try send setup out
    let original = try recv hashes
    let other = try recv hashes
    for _ in 0..sys.fs.HANDLES {
      let client, _ = saved_program.save (ref s) "Programs/Game" original fs.RequestId { 0, 1 }
      let number, _ = saved_program.save (ref s) "Programs/Game" original fs.RequestId { 1, 0 }
      assert client == fs.Invalid && number == fs.Invalid
    }
    let saved = save (ref s) "Programs/Game" original 1
    assert recordstage 24 == 0 && recordwrite 0 (encode saved) == 0 && recordfinish key >= 0
    let game = fs_moves.reader (ref s) "Programs/Game"
    let folder = fs_moves.reader (ref s) "Programs"
    let moved = fs.move s game folder "Renamed" fs.EXCLUSIVE (fs_client.id 2)
    assert moved.status == fs.Ok && moved.info.file == saved.file
    let replacement = save (ref s) "Programs/Game" other 3
    assert replacement.file != saved.file
    let listing = fs_moves.listing (ref s) folder.file
    let _ = fs_namespace.entry (ref s) listing "Game"
    let _ = fs_namespace.entry (ref s) listing "Renamed"
    fs_moves.end (ref s) listing
    print "saved: renamed and reused path\n"
    return
  }
  drop setup
  assert size == bytesref.len
  let saved = try decode fs.FileRef bytesref
  let folder = fs_moves.reader (ref s) "Programs"
  var viewonly = readonly (ref root) folder.info.file
  assert (fs.lookup viewonly 1).status == fs.Missing
  let decoy = fs_moves.reader (ref s) "Programs/Game"
  let found, other = saved_program.read (ref viewonly) (fs_aliases.reference decoy.info)
  assert found == fs.Ok && decoy.info.file != saved.file
  var narrow = readonly (ref root) decoy.info.file
  refused (ref narrow) saved fs.Missing
  let tx2, rx2 = channel fs.Attach 1
  let _ = try spawn cell mount "other" rx2 2 100
  var second = fs.Root { tx2 }
  var writer = fs_client.connected (ref second)
  let twin = save (ref writer) "Programs/Game" other 1
  assert twin.file == saved.file
  var foreign = readonly (ref second) twin.file
  refused (ref foreign) saved fs.CrossFilesystem
  let alias = fs_aliases.metadata (ref s) "Programs/link" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target decoy.info) 4
  refused (ref viewonly) (fs_aliases.reference alias) fs.Conflict
  let bad = save (ref s) "Programs/bad" (sha256 "not installed") 5
  let opened, result = saved_program.run (ref viewonly) bad (clone start)
  assert opened == fs.Ok && try result == sys.gateway.service.INIT_E_BUILD
  let held = fs.lookup viewonly bad.file
  assert held.status == fs.Ok
  var bytes = arr 34 byte
  std.blit bytes[0..33] (encode saved_program.Record { saved_program.VERSION, other })
  fs_client.save (ref s) "Programs/bad" bytes[0..33] 10
  let old, hash = saved_program.pinned (ref viewonly) held bad
  assert old == fs.Ok && ap.equal hash (sha256 "not installed")
  fs_namespace.release (ref viewonly) held.file
  let changed, current = saved_program.read (ref viewonly) bad
  assert changed == fs.Ok && ap.equal current other
  let unknown = fs_client.save (ref s) "Programs/unknown" bytes[0..33] 11
  refused (ref viewonly) (fs_aliases.reference unknown) fs.Invalid
  for i in 0..3 {
    if i == 2 then bytes[0] = 2
    let n = if i == 0 then 32 else if i == 1 then 34 else 33
    fs_client.save (ref s) "Programs/bad" bytes[0..n] (u64 (6 + i))
    refused (ref viewonly) bad fs.Invalid
  }
  print "saved: refused scope, mount, alias, missing pin and malformed records\n"
  let status, launched = saved_program.run (ref viewonly) saved start
  assert status == fs.Ok && try launched >= 0
  let file = fs.lookup s saved.file
  assert (fs.delete s file.file (fs_client.id 9)).status == fs.Ok
  refused (ref viewonly) saved fs.Missing
  print "saved: ran by FileRef and refused deleted file\n"
}

-- Read the fixture's two function hashes from Source at setup only.
fn fixture state ref sys.gateway.State, name str -> sys.saved_program.Hash = {
  var q = std.gateway.AskSource { kind = std.gateway.MsgSource, op = std.gateway.SourceHash }
  assert std.gateway.address (ref q) "" "main" name ""
  var out = sys.gateway.Output { }
  let r = sys.gateway.service.source.call state out (encode q)[8..1384]
  assert r.status == 0 && r.bytes >= 72
  let answer = state.service.answers.ready
  var reply = try answer
  let hex = copy reply.bytes[8..72]
  assert sys.home.look.ishex hex
  let hash = sys.home.look.unhex hex
  state.service.answers.ready = Some reply
  hash
}

fn launch state ref sys.gateway.State, hash arr 32 byte -> int = {
  use sys.gateway.service std.gateway
  var out = sys.gateway.Output { }
  var q = gateway.AskSource { kind = gateway.MsgSource, op = gateway.SourceBuild, flags = gateway.SOURCE_BUILD_PINNED | service.source.LINK }
  assert gateway.address (ref q) "" (sys.fs.shared.hex hash) "" ""
  var request = service.Request { kind = service.INIT_START }
  std.blit request.name[0..4] "game"
  let status = service.source.link state out (encode q)[8..1384] request
  if status != 0 then return status
  (service.ask state out request "").result
}

fn main initial rchan sys.gateway.Boot = {
  var boots = initial
  assert std.mailbox.padded boots 384 (u32 sys.BootExited)
  var state = sys.gateway.State { sourceCell = -1, boots = clone boots }
  for message in boots {
    var b = message
    let portgrant = b.port
    if b.kind == 7 then {
      state.inspect.instance = b.instance
    } else if b.kind == u32 sys.BootInit then {
      let tx, rx = std.mailbox.packets (try portgrant)
      var checked = rx
      assert std.mailbox.valid checked
      state.service.initTx = Some tx
      state.service.initRx = Some checked
    } else if b.kind == u32 sys.BootSource then {
      sys.gateway.sourceport (ref state) (try portgrant)
      state.sourceCell = int b.cell
    } else if b.kind == u32 sys.BootAgent then {
      let start, requests = channel sys.saved_program.Start
      let setup, seed = channel wchan sys.saved_program.Hash
      let child = try spawn cell picker "picker" start setup
      if let hashes = recv seed then {
        try send hashes (fixture (ref state) "probe.original")
        try send hashes (fixture (ref state) "probe.replacement")
      }
      for request in requests { try send request.reply (launch (ref state) request.hash) }
      assert try await child == 0
      let tx, rx = std.mailbox.split arr byte (try portgrant)
      var port = sys.gateway.Output { channel = Some tx }
      sys.gateway.run state port (Some rx)
      return
    }
  }
}

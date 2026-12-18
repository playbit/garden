-- A fixed launcher. Only the fixture's gateway has the management Channel.
type Choices = rec
  first sys.prepare.Hash,
  second sys.prepare.Hash,
  revised sys.prepare.Hash,
  wrong sys.prepare.Hash,
  dropped sys.prepare.Hash

fn editor service wchan arr byte, id sys.prepare.Hash -> int, opt cap prog std.open_file.OpenFile = sys.prepare.ask service id (sourceof std.open_file.OpenFile)

fn checked service wchan arr byte, id sys.prepare.Hash -> cap prog std.open_file.OpenFile = {
  let before = monotime ()
  let status, result = editor service id
  print "prepare " status " in " ((monotime () - before) / 1us) " us\n"
  assert status == 0
  try result
}

fn cancel service wchan arr byte, id sys.prepare.Hash, sent wchan int = {
  let reply, answers = channel (sys.prepare.Reply std.open_file.OpenFile) 1
  try sendraw service (encode sys.prepare.Request { id, sourceof std.open_file.OpenFile }) reply
  try send sent 1
  let _ = recv answers
}

fn launch service wchan arr byte, ids Choices, collect wchan int, proceed rchan int = {
  let refused, invalid = editor (clone service) ids.wrong
  assert refused != 0
  if let _ = invalid then panic "wrong declaration"
  let sent, seen = channel int
  let waiting = spawn coro cancel (clone service) ids.first sent
  assert try recv seen == 1
  drop waiting
  let first = checked (clone service) ids.first
  let second = checked (clone service) ids.second
  let reply, answers = channel (sys.prepare.Reply std.open_file.OpenFile) 1
  try sendraw service (encode sys.prepare.Request { ids.first, sourceof std.open_file.OpenFile }) reply
  let warm = checked (clone service) ids.first
  drop answers
  drop warm
  let revised = checked (clone service) ids.revised
  let missing, stale = editor (clone service) ids.dropped
  assert missing != 0
  if let _ = stale then panic "dropped pin"
  drop service
  try send collect 1
  assert try recv proceed == 1
  open first ids.first 11
  open second ids.second 22
  open revised ids.revised 33
  print "prepare passed\n"
}

fn open editor cap prog std.open_file.OpenFile, id sys.prepare.Hash, tag int = {
  for n in 0..2 {
    use std.fs
    let views, requests = channel std.open_file.View
    let saves, checks = channel std.open_file.Save
    let ready, answers = channel fs.Status
    let tx, reads = channel fs.Request
    let replies, rx = channel fs.Reply
    let session = fs.Session { Some tx, Some rx, false }
    var selected = std.session.Record { entry = id }
    selected.target.file = 10 + n
    selected.revision.serial = u64 (71 + n)
    let args = std.open_file.OpenFile { session, selected, ready, requests, checks }
    let child = try spawn prog editor args
    let read = try recv reads
    assert read.offset == tag && read.count == 10 + n
    try send replies fs.Reply { status = fs.Ok }
    assert try recv answers == fs.Ok
    assert try await child == 0
    drop views
    drop saves
  }
}

type Ports = rec init opt cap Mailbox, prep opt wchan arr byte, source opt cap Mailbox

fn main initial rchan sys.gateway.Boot = {
  var boots = initial
  assert std.mailbox.padded boots 384 (u32 106)
  var ports = Ports { }
  for msg in boots {
    use sys.gateway.service
    var b = msg
    if b.kind == 13 then {
      if let port = b.port then ports.init = Some port
      continue
    }
    if b.kind == 16 then {
      if let writer = b.tx then ports.prep = Some writer
      if let port = b.port then ports.source = Some port
      continue
    }
    if b.kind != 6 then continue
    let agent = if let p = b.port then p else { panic "no agent" }
    let tx, rx = std.mailbox.split arr byte agent
    var input = arr 176 byte
    var pos = 0
    loop {
      let part = try recv rx
      std.blit input[pos..pos + part.len] part
      pos = pos + part.len
      if pos == input.len then break
    }
    let ids = try decode Choices input[8..168]
    let collect, requests = channel int
    let resume, proceed = channel int
    let serviceEnd = if let p = ports.prep then p else { panic "no preparation" }
    let management = if let p = ports.init then p else { panic "no init" }
    let c = try spawn cell launch serviceEnd ids collect proceed
    assert try recv requests == 1
    let admin, replies = std.mailbox.packets management
    if load int input 168 != 0 then {
      let control = clone admin
      try sendraw control (encode service.Request { kind = service.INIT_COLLECT }) None
      var packet = try recv replies
      let result = try decode service.InitReply packet.bytes[0..56]
      assert result.result >= 0
      print "collected " result.result " before first launch\n"
    }
    try send resume 1
    assert try await c == 0
    drop tx
    try sendraw admin (encode service.Request { kind = service.INIT_HALT }) None
    return
  }
}

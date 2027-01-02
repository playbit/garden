-- run: home_relay: ok

-- What Home passes on to the gateway for a cell. Both cells may ask for
-- comparisons, and the one for Run may start a program from files that it
-- hands over. Each case is a message a cell could write.
fn asks i int, message str -> bool = {
  use sys.home.relay
  let size = message.len
  let memory = try memcreate (relay.pages size)
  var pos = 0
  while pos < size {
    let end = sys.home.look.min size (pos + 65536)
    assert memwrite memory pos message[pos..end]
    pos = end
  }
  relay.slots[i] = relay.Slot { }
  relay.take i (Some relay.Asked { Some memory, size })
  let owed = relay.slots[i].owed
  assert relay.slots[i].busy == owed
  if owed then {
    let m = try relay.question i
    let copied = map slice byte m
    assert std.ap.equal copied[0..size] message
  }
  owed
}

fn header kind std.gateway.MessageKind, op std.gateway.SourceOp, flags u32, size int -> buffer byte = {
  let head = encode std.gateway.AskSource { kind = kind, size = u32 (size - 8), op = op, flags = flags }
  var out = buffer byte
  for b in head[0..sys.home.look.min size head.len] { push out b }
  while out.len < size { push out 0 }
  out
}

-- A test's cell may only have files built and start one program without a
-- window, while a person allows it.
fn tested text str, digest arr 32 byte = {
  use sys.home.relay sys.home sys.home.tests std.gateway std.fs
  let review = gateway.review text digest 0
  let window = gateway.preview "weather.main" text digest 0 false
  let test = gateway.preview "weather.main" text digest 0 true
  let tx, _ = channel fs.Attach 1
  let filesystem = digest[0..16]
  let v = home.views.supply { filesystem = try decode arr 16 byte filesystem, branch = 60 } "Weather" "Evening" fs.Root { tx } home.views.PERSONAL
  assert v > 0 && !asks relay.TEST test
  tests.job = tests.Job { number = 1, filesystem = try decode arr 16 byte filesystem, branch = 60, cell = -1 }
  assert !asks relay.TEST test
  home.agents.allow v
  assert !asks relay.TEST test
  tests.allow v
  assert asks relay.TEST test && !asks relay.TEST window && !asks relay.TEST review
  assert !asks relay.RUN test && !asks relay.REVIEW test
  var more = copy test[0..test.len]
  store more 44 (gateway.TEST_MIB + 1)
  assert !asks relay.TEST more
  tests.job.stopping = true
  assert !asks relay.TEST test
  tests.job.stopping = false
  home.agents.stop v
  home.agents.allow v
  assert !tests.allowed v && !asks relay.TEST test
  tests.job = tests.Job { }
  laid text digest
}

-- It may also ask for a file in the standard layout, which starts nothing.
fn laid text str, digest arr 32 byte = {
  use sys.home.relay std.gateway
  var form = gateway.format "weather.g" text digest 0
  assert asks relay.TEST form && !asks relay.RUN form && !asks relay.REVIEW form
  store form 12 (gateway.SOURCE_FORMAT | gateway.SOURCE_CHUNK)
  assert asks relay.TEST form && !asks relay.RUN form
  store form 12 (gateway.SOURCE_FORMAT | gateway.SOURCE_LINK)
  assert !asks relay.TEST form
}

-- Source gathers one set of files at a time, so a cell that has sent a
-- part of its set goes first until the last part is answered.
-- Its question was still on the way when it ended.
fn together = {
  use sys.home.relay std.gateway
  var files = buffer byte
  for _ in 0..1200000 { push files 122 }
  let digest = sha256 files
  let first = gateway.preview "weather.main" files digest 0 true
  let last = gateway.preview "weather.main" files digest (gateway.next 0 files.len) true
  assert relay.unfinished first && !relay.unfinished last
  assert relay.unfinished (gateway.review files digest 0) && !relay.unfinished (gateway.review files digest (gateway.next 0 files.len))
  assert !relay.unfinished (gateway.preview "weather.main" "G1" (sha256 "G1") 0 true)
  for i in 0..relay.slots.len { relay.slots[i] = relay.Slot { owed = true } }
  assert relay.next relay.RUN && relay.next relay.TEST
  relay.slots[relay.TEST].part = true
  assert !relay.next relay.RUN && !relay.next relay.REVIEW && relay.next relay.TEST
  relay.answered relay.TEST gateway.SOURCE_CONTINUE 0
  assert !relay.next relay.RUN
  relay.take relay.TEST None
  assert relay.next relay.RUN
  relay.begun relay.TEST first
  assert relay.next relay.RUN
  relay.slots[relay.TEST].open = true
  relay.begun relay.TEST first
  assert !relay.next relay.RUN
  relay.answered relay.TEST 6 1
  assert relay.next relay.RUN
}

-- Whether a message may have these bytes. U+2028, U+2029, U+202E, U+2066 and
-- U+0085 break or turn a line, and U+2026 is an ellipsis.
fn odd a int, b int, c int -> bool = {
  var text = buffer 8 byte
  push text (byte a)
  push text (byte b)
  push text (byte c)
  sys.home.tests.readable text
}

-- A second request behind the first, and one that promises more than it has.
-- Nothing else that Home may ask, for either cell.
-- A START as another kind of program than one with a window.
-- A size past the memory's end.
-- A cell that takes the place of one whose question is still out would
-- get the answer to it.
fn main = {
  use sys.home.relay sys.home std.gateway
  together ()
  assert home.tests.readable "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12"
  assert !home.tests.readable "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n"
  assert home.tests.readable "Åå, 你好"
  assert !odd 0xE2 0x80 0xA8 && !odd 0xE2 0x80 0xA9 && !odd 0xE2 0x80 0xAE && !odd 0xE2 0x81 0xA6 && odd 0xE2 0x80 0xA6
  assert !odd 0x20 0xC2 0x85 && !odd 0x20 0x20 0x09
  let text = "module weather"
  let digest = sha256 text
  let review = gateway.review text digest 0
  let start = gateway.preview "weather.main" text digest 0 false
  assert asks relay.REVIEW review && asks relay.RUN review
  assert asks relay.RUN start && !asks relay.REVIEW start
  var long = buffer byte
  for i in 0..gateway.NAMESPACE_MAX { push long (byte (i % 251)) }
  assert asks relay.REVIEW (gateway.review long digest 0)
  var two = copy review[0..review.len]
  var out = buffer byte
  for b in two { push out b }
  for b in header gateway.MsgSource gateway.SourceCommit 0 1384 { push out b }
  assert !asks relay.REVIEW out
  var more = copy review[0..review.len]
  store more 4 (load u32 more 4 + 1)
  assert !asks relay.REVIEW more
  for i in 0..2 {
    assert !asks i (header gateway.MsgSource gateway.SourceCommit 0 1384)
    assert !asks i (header gateway.MsgStop gateway.SourceReview 0 1384)
    assert !asks i (header gateway.MsgStart gateway.SourceReview 0 1384)
    assert !asks i (header gateway.MsgSource gateway.SourceDerive 0 1384)
    assert !asks i review[0..16]
  }
  var other = copy start[0..start.len]
  store other 40 (load u32 other 40 | 2)
  assert !asks relay.RUN other
  tested text digest
  let short = try memcreate 4096
  assert memwrite short 0 review[0..review.len]
  relay.slots[0] = relay.Slot { }
  relay.take 0 (Some relay.Asked { Some short, 8192 })
  assert !relay.slots[0].owed && !relay.slots[0].busy
  assert asks relay.REVIEW review
  assert if let _ = relay.connect relay.REVIEW then false else true
  relay.answered relay.REVIEW 0 0
  assert if let _ = relay.connect relay.REVIEW then true else false
  print "home_relay: ok\n"
}

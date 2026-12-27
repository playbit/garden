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

-- A second request behind the first, and one that promises more than it has.
-- Nothing else that Home may ask, for either cell.
-- A START as another kind of program than one with a window.
-- A size past the memory's end.
-- A cell that takes the place of one whose question is still out would
-- get the answer to it.
fn main = {
  use sys.home.relay std.gateway
  let text = "module weather"
  let digest = sha256 text
  let review = gateway.review text digest 0
  let start = gateway.preview "weather.main" text digest 0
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

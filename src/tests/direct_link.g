-- A disposable byte path for sys.link.records on two isolated hosts.
-- The fixture supplies the roles and trusts the cable. No pairing or secrets.
const COUNT int = 512

type Message = arr byte
type Input = rec rx rchan arr byte, pos int, pending arr byte

-- The peer port can split a record or coalesce several in one read.
fn read p ref Input, dst view byte = {
  var n = 0
  while n < dst.len {
    if p.pos == p.pending.len then {
      p.pending = try recv p.rx
      assert p.pending.len > 0
      p.pos = 0
    }
    var take = p.pending.len - p.pos
    if take > dst.len - n then take = dst.len - n
    std.blit dst[n..n + take] p.pending[p.pos..p.pos + take]
    p.pos = p.pos + take
    n = n + take
  }
}

fn receive input Input, frames wchan arr byte = {
  var p = input
  var data = arr 4000 byte
  loop {
    read p data[0..2]
    let n = int (load u16 data 0)
    assert n >= 40 && n <= data.len
    read p data[0..n]
    if !send frames (copy data[0..n]) then return
  }
}

fn transmit frames rchan arr byte, tx wchan arr byte = {
  var data = arr 4002 byte
  for frame in frames {
    assert frame.len >= 40 && frame.len <= 4000
    store data 0 (u16 frame.len)
    std.blit data[2..2 + frame.len] frame
    let n = frame.len + 2
    if n > 4000 then {
      try send tx (copy data[0..2])
      try send tx frame
    } else try send tx (copy data[0..n])
  }
}

fn ping ready rchan wchan sys.link.Offer int Message = {
  let offers = try recv ready
  let tx, requests = channel Message 4
  let grant, rx = sys.link.request 41 requests
  try send offers grant
  assert try decode int (try recv rx.data) == 42
  var latency = arr 100 int
  let start = monotime ()
  for i in 0..100 {
    let before = monotime ()
    try send tx (encode (i + 1))
    assert try decode int (try recv rx.data) == i + 1
    latency[i] = int ((monotime () - before) / 1us)
  }
  let mean = int ((monotime () - start) / 1us) / latency.len
  var buf = arr 4000 byte
  for i in 8..buf.len { buf[i] = byte (i % 251) }
  let bulk = monotime ()
  for i in 0..COUNT {
    store buf 0 i
    try send tx (copy buf[0..4000])
  }
  assert try decode int (try recv rx.data) == COUNT
  let micros = int ((monotime () - bulk) / 1us)
  for i in 1..latency.len {
    let sample = latency[i]
    var j = i
    while j > 0 && latency[j - 1] > sample {
      latency[j] = latency[j - 1]
      j = j - 1
    }
    latency[j] = sample
  }
  print "direct: RTT " mean " us, p50/p95/p99 " latency[49] "/" latency[94] "/" latency[98] " us, " (COUNT * 4000) " bytes in " micros " us\n"
  print "direct: idle\n"
  std.time.sleep 12sec
  try send tx (encode 101)
  assert try decode int (try recv rx.data) == 101
}

fn pong grants sys.link.Reader (sys.link.Delivery int Message) = {
  var m = try recv grants.data
  let reply = m.tx
  let tx = try reply
  let rx = sys.link.reader m
  try send tx (encode (m.value + 1))
  for i in 0..100 {
    let request = try recv rx.data
    assert try decode int request == i + 1
    try send tx request
  }
  for i in 0..COUNT {
    let data = try recv rx.data
    assert data.len == 4000 && load int data 0 == i
    for j in 8..4000 { assert data[j] == byte (j % 251) }
  }
  try send tx (encode COUNT)
  print "direct: idle\n"
  assert try decode int (try recv rx.data) == 101
  try send tx (encode 101)
  std.time.sleep 500ms
}

-- Start Far's lease first. Only the fixture supplies local start signals.
fn main startup cap Mailbox = {
  use sys.link
  let tx, rx = std.mailbox.split arr byte startup
  try send tx (copy "R")
  var input = Input { rx = rx }
  var tag = arr 1 byte
  read input tag
  assert tag[0] == 1 || tag[0] == 2
  let near = tag[0] == 1
  let ready, started = channel wchan (link.Offer int Message) 1
  let out, inbox = channel (link.Delivery int Message) 1
  let held, gone = channel bool
  let port = if near then link.Port { ready = Some ready } else link.Port { output = Some out, gone = Some gone }
  let incoming, frames = channel arr byte 4
  let output, outgoing = channel arr byte 4
  let live, _ = channel bool
  let _ = try spawn cell link.records port frames output live
  try send incoming (copy "")
  if near then {
    read input tag
    assert tag[0] == "!"[0]
  }
  try send incoming (copy "")
  assert (try recv outgoing).len == 0
  if !near then try send tx (copy "!")
  let _ = spawn coro receive input incoming
  let _ = spawn coro transmit outgoing tx
  if near then ping started else pong link.Reader { inbox, held }
  print "direct: ok\n"
  exit 0
}

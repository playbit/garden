-- run: home_link: ok

-- What Home's link cell makes of the bytes that several projects and the
-- other Home send over one port. A message can end anywhere, a cut can lose
-- any byte, and nothing says that the other end is a Garden at all.
type Ear = rec text buffer 4096 byte, rx rchan arr byte

const NAMES str = "ab"

fn id c byte -> arr 16 byte = {
  var out = arr 16 byte
  for i in 0..16 { out[i] = c + byte i }
  out
}

fn drain ear ref Ear = {
  loop {
    var more = false
    select {
      recv ear.rx message => if let bytes = message then {
        for b in bytes { push ear.text b }
        more = true
      }
      default => { }
    }
    if !more then return
  }
}

fn put out ref buffer 4096 byte, bytes str = { for b in bytes { push out b } }

fn list offers sys.home.link.Offers -> buffer 4096 byte = {
  var out = buffer 4096 byte
  put (ref out) (sys.fs.transport.mark (arr 16 byte))
  push out sys.home.link.LIST
  for b in encode offers {
    push out (b >> 4)
    push out (b & 15)
  }
  out
}

-- Marsaglia, "Xorshift RNGs", 2003.
fn random seed u64 -> u64 = {
  var x = seed
  x = x ^ x << 13
  x = x ^ x >> 7
  x ^ x << 17
}

-- Cut in two at every place, all of it arrives, and at its own project. With
-- any one byte lost, nothing reaches the other project. The first byte of a
-- mark is the exception, and there the transport starts over. A project not
-- carried here is asked about. The answer to a question names what is shared
-- here, and nothing else. Then come pieces of the stream in any order, with
-- noise in them, and nothing ends.
fn main = {
  bytes ()
  stopped ()
  unopened ()
  print "home_link: ok\n"
}

-- Nobody reads the port and a project takes nothing. The other end asks for
-- more all the time. Home can still stop the project, and its transport ends.
fn stopped = {
  use sys.home.link sys.fs
  link.open = arr sys.home.projects.LIMIT link.Open
  let out, _ = channel arr byte 1
  let tx, inbox = channel arr byte 1
  let lanes, orders = channel link.Lane 1
  let heard, _ = channel link.Offers 1
  let volume, links = channel fs.peer.Ends 1
  let _ = spawn coro link.run link.Start { std.gateway.Peer { out, inbox }, orders, heard }
  assert send lanes link.Lane { link.Offer { filesystem = id 1 }, true, Some volume }
  let ends = try recv links
  let end = monotime () + 2sec
  var room = true
  while room {
    var bytes = buffer 4000 byte
    for b in fs.transport.mark (id 60) { push bytes b }
    for b in fs.transport.mark (id 1) { push bytes b }
    push bytes 97
    select {
      send tx (copy bytes[0..bytes.len]) _ => { }
      until end => room = false
    }
  }
  assert send lanes link.Lane { link.Offer { filesystem = id 1 }, false, None }
  let late = monotime () + 5sec
  loop {
    select {
      recv ends.asks ask => if let _ = ask then { } else return
      until late => panic "the transport of a stopped project goes on"
    }
  }
}

-- A shared project whose store cannot be opened gets no transport. More of
-- its bytes than any channel holds do not keep the next message back. The
-- answer does not end the questions: another Garden may be linked later.
fn unopened = {
  use sys.home.link sys.home sys.home.drawings.volume std.fs
  link.open = arr home.projects.LIMIT link.Open
  let out, sent = channel arr byte 4
  let tx, inbox = channel arr byte 1
  let lanes, orders = channel link.Lane 1
  let heard, told = channel link.Offers 1
  let _, root = channel fs.Attach 1
  let _, requests = channel volume.Request 1
  let attach, links = channel sys.fs.peer.Ends 1
  let _ = spawn coro volume.attach volume.Start { root, id 1, 2, try decode fs.Epoch (arr 16 byte), true, requests, links } fs.Damaged
  let _ = spawn coro discard sent
  let _ = spawn coro link.run link.Start { std.gateway.Peer { out, inbox }, orders, heard }
  assert send lanes link.Lane { link.Offer { filesystem = id 1 }, true, Some attach }
  std.time.sleep 100ms
  for _ in 0..100 {
    var bytes = buffer 100 byte
    for b in sys.fs.transport.mark (id 1) { push bytes b }
    push bytes 97
    assert send tx (copy bytes[0..bytes.len])
  }
  let answer = list (arr home.projects.LIMIT link.Offer)
  assert send tx (copy answer[0..answer.len])
  let late = monotime () + 5sec
  select {
    recv told _ => { }
    until late => panic "a project that cannot be opened holds up the port"
  }
  let before = said
  std.time.sleep 3sec
  if said == before then panic "nobody asks any more"
}

global said int

fn discard sent rchan arr byte = { for _ in sent { said = said + 1 } }

fn bytes = {
  use sys.home.link sys.home sys.home.data sys.fs.transport
  let out, sent = channel arr byte 4
  let heard, told = channel link.Offers 4
  let _, inbox = channel arr byte 1
  let _, lanes = channel link.Lane 1
  var s = link.Start { std.gateway.Peer { clone out, inbox }, lanes, heard }
  let atx, arx = channel arr byte 8
  let btx, brx = channel arr byte 8
  var a = Ear { rx = arx }
  var b = Ear { rx = brx }
  var replies = Ear { rx = sent }
  link.whose = link.NOBODY
  link.digits = 32
  link.open[0] = link.Open { offer = link.Offer { filesystem = id 1 }, tx = Some atx }
  link.open[1] = link.Open { offer = link.Offer { filesystem = id 200 }, tx = Some btx }
  var theirs = arr home.projects.LIMIT link.Offer
  theirs[2].filesystem = id 90
  for c in "Weather" { push theirs[2].name c }
  var stream = buffer 4096 byte
  put (ref stream) (transport.mark (id 1))
  put (ref stream) "aaaa"
  put (ref stream) (transport.mark (id 200))
  put (ref stream) "bb"
  put (ref stream) (list theirs)
  put (ref stream) (transport.mark (id 1))
  put (ref stream) "aa"
  for cut in 0..stream.len + 1 {
    link.sort stream[0..cut] (ref s)
    link.sort stream[cut..stream.len] (ref s)
    drain (ref a)
    drain (ref b)
    assert data.same a.text "aaaaaa" && data.same b.text "bb"
    trim a.text
    trim b.text
    let list = try recv told
    assert std.ap.equal list[2].filesystem (id 90) && data.same list[2].name "Weather"
  }
  assert link.settle (clone out)
  drain (ref replies)
  assert replies.text.len == 0
  for lost in 0..stream.len {
    if stream[lost] == transport.LANE then continue
    link.sort stream[0..lost] (ref s)
    link.sort stream[lost + 1..stream.len] (ref s)
    drain (ref a)
    drain (ref b)
    for c in a.text { assert c == 97 }
    for c in b.text { assert c == 98 }
    assert a.text.len <= 6 && b.text.len <= 2
    trim a.text
    trim b.text
    select {
      recv told _ => { }
      default => { }
    }
    assert link.settle (clone out)
    drain (ref replies)
    trim replies.text
  }
  link.sort (transport.mark (id 60)) (ref s)
  link.sort "secret" (ref s)
  assert link.settle (clone out)
  drain (ref replies)
  assert replies.text[33] == link.ASK
  trim replies.text
  link.sort (link.say link.NEWS) (ref s)
  assert link.settle (clone out)
  drain (ref replies)
  assert data.same replies.text (link.say link.ASK) && replies.text.len == 34
  trim replies.text
  link.sort (link.say link.ASK) (ref s)
  assert link.settle (clone out)
  drain (ref replies)
  var ours = arr home.projects.LIMIT link.Offer
  ours[0].filesystem = id 1
  ours[1].filesystem = id 200
  assert data.same replies.text (list ours)
  trim replies.text
  var seed = u64 7
  for _ in 0..4000 {
    var noise = arr 64 byte
    seed = random seed
    let start = int (seed >> 40) % (stream.len - noise.len)
    for i in 0..noise.len {
      seed = random seed
      noise[i] = if seed >> 58 == 0 then byte (seed >> 40 & 255) else stream[start + i]
    }
    link.sort noise (ref s)
    assert link.settle (clone out)
    drain (ref a)
    drain (ref b)
    drain (ref replies)
    trim a.text
    trim b.text
    trim replies.text
    select {
      recv told _ => { }
      default => { }
    }
  }
  var stop = link.Lane { link.Offer { filesystem = id 1 }, false, None }
  link.change (ref stop) (clone out)
  assert link.settle (clone out)
  drain (ref replies)
  assert data.same replies.text (link.say link.NEWS) && replies.text.len == 34
  trim replies.text
}

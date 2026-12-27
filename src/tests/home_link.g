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

fn list kind byte, offers sys.home.link.Offers -> buffer 4096 byte = {
  var out = buffer 4096 byte
  put (ref out) (sys.fs.transport.mark (arr 16 byte))
  push out kind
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
  use sys.home.link sys.home sys.home.data sys.fs.transport
  let out, sent = channel arr byte 4
  let _, inbox = channel arr byte 1
  let _, lanes = channel link.Lane 1
  let heard, told = channel link.Offers 4
  var s = link.Start { std.gateway.Peer { out, inbox }, lanes, heard }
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
  put (ref stream) (list link.LIST theirs)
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
    drain (ref replies)
    trim replies.text
  }
  link.sort (transport.mark (id 60)) (ref s)
  link.sort "secret" (ref s)
  drain (ref replies)
  assert replies.text[33] == link.ASK
  trim replies.text
  link.sort (list link.ASK theirs) (ref s)
  drain (ref replies)
  var ours = arr home.projects.LIMIT link.Offer
  ours[0].filesystem = id 1
  ours[1].filesystem = id 200
  assert data.same replies.text (list link.LIST ours)
  trim replies.text
  let _ = recv told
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
  print "home_link: ok\n"
}

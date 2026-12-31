-- run: pair_middle: changed messages refused
-- run: pair_middle: old and misdirected messages refused
-- run: pair_middle: ends that cheat refused
-- run: pair_middle: the middle won <n> of 16384, and 256 of 256 after seeing a key early
-- run: pair_middle: ok

-- Somebody between two Gardens, or at one end, who doesn't keep to
-- docs/pairing.md.
type End = rec
  p std.pair.Pair,
  out arr ROOM byte,
  known arr 2 std.pair.Pairing,
  count int,
  open bool

-- One byte more than the longest message of a handshake.
const ROOM int = 2418

-- Handshakes with somebody in the middle, in each of CELLS cells.
const TRIES int = 4096

const CELLS int = 4

fn main = {
  changed true
  changed false
  print "pair_middle: changed messages refused\n"
  replayed ()
  misdirected ()
  itself ()
  print "pair_middle: old and misdirected messages refused\n"
  late_choice ()
  own_boxes ()
  early_data ()
  other_kinds ()
  other_version ()
  uninvited ()
  hangs_up ()
  one_agrees ()
  bad_keys ()
  caller_first ()
  bad_lists ()
  paired_twice ()
  long ()
  too_many ()
  print "pair_middle: ends that cheat refused\n"
  chance ()
  print "pair_middle: ok\n"
}

fn friend n byte, side byte -> std.pair.Pairing = {
  var out = std.pair.Pairing { side = side }
  for i in 0..32 { out.secret[i] = n }
  out
}

-- Two honest ends, each with one friend: the other, unless they are to meet.
fn begin a ref End, b ref End, meeting bool = {
  use std.pair
  a = End { }
  b = End { }
  a.known[0] = friend 0x22 1
  b.known[0] = friend 0x22 2
  a.count = 1
  b.count = 1
  a.open = meeting
  assert pair.listen (ref a.p) a.out[0..pair.COMMIT]
  a.p.reply = pair.COMMIT
  assert pair.call (ref b.p) meeting
  assert a.p.who == -1 && b.p.who == -1
}

fn take e ref End, message view byte -> bool = {
  let count = e.count
  std.pair.take (ref e.p) e.known[0..count] e.open message e.out
}

-- One message goes across as it is.
fn pass giver ref End, taker ref End -> bool = {
  let n = giver.p.reply
  take taker giver.out[0..n]
}

-- The first n messages of a handshake have arrived.
fn advance a ref End, b ref End, n int = {
  for i in 0..n { if i % 2 == 0 then assert pass a b else assert pass b a }
}

fn zero s str -> bool = {
  for b in s { if b != 0 then return false }
  true
}

-- A refusal leaves no key behind.
fn refused e ref End, good bool = {
  assert !good && e.p.stage == std.pair.OVER && e.p.reply == 0 && !e.p.data && e.p.who == -1
  assert zero e.p.coins && zero e.p.secret && zero e.p.transcript
  for i in 0..60 {
    assert zero e.p.outward.cipher[4 * i..4 * i + 4] && zero e.p.inward.cipher[4 * i..4 * i + 4]
  }
  if let _ = std.pair.pairing (ref e.p) then panic "pair_middle: a secret after a refusal\n"
}

-- Each message with one bit changed, too short, too long or from another
-- place in the conversation. The handshake ends at the next message at the latest.
-- The taker's own last message comes back to it.
fn changed meeting bool = {
  var a = End { }
  var b = End { }
  for n in 0..5 {
    use std.pair
    begin (ref a) (ref b) meeting
    advance (ref a) (ref b) n
    if meeting && n == 4 then {
      assert pair.approve (ref a.p) a.out[0..pair.FRAME]
      a.p.reply = pair.FRAME
    }
    let called = n % 2 == 0
    let length = if called then a.p.reply else b.p.reply
    for i in 0..length { tampered (ref a) (ref b) n i length (byte 1 << byte (i % 8)) }
    for i in 0..5 {
      let other = match i {
        0 => 0
        1 => length - 1
        2 => 1
        3 => pair.FRAME
        _ => pair.COMMIT
      }
      if other != length then tampered (ref a) (ref b) n 0 other 0
    }
    tampered (ref a) (ref b) n 0 (length + 1) 0
    var x = a
    var y = b
    if called && n > 0 then refused (ref y) (pass (ref b) (ref y)) else if !called then refused (ref x) (pass (ref a) (ref x))
  }
}

-- The hash in COMMIT is checked when there is something to check it with. An
-- ANSWER that no longer asks to meet gets the key, and never a meeting.
fn tampered a ref End, b ref End, n int, i int, length int, bit byte = {
  var x = copy a
  var y = copy b
  if n % 2 == 0 then {
    x.out[i] = x.out[i] ^ bit
    let good = take (ref y) x.out[0..length]
    if n == 0 && good then {
      assert pass (ref y) (ref x)
      refused (ref y) (pass (ref x) (ref y))
    } else refused (ref y) good
  } else {
    y.out[i] = y.out[i] ^ bit
    let good = take (ref x) y.out[0..length]
    if n == 1 && good then {
      assert x.p.shown == (y.p.meeting && i < std.pair.OFFER) && x.p.meeting == x.p.shown
      refused (ref y) (pass (ref x) (ref y))
    } else refused (ref x) good
  }
}

-- All that both ends of one conversation said, said again to somebody new.
-- To a new caller d, as if from a.
-- To a new called end c, as if from b.
fn replayed = {
  for round in 0..2 {
    var a = End { }
    var b = End { }
    var c = End { }
    var d = End { }
    let meeting = round == 0
    begin (ref a) (ref b) meeting
    begin (ref c) (ref d) meeting
    assert pass (ref a) (ref d)
    assert pass (ref a) (ref b)
    assert pass (ref b) (ref c)
    assert pass (ref b) (ref a)
    refused (ref d) (pass (ref a) (ref d))
    assert pass (ref a) (ref b)
    refused (ref c) (pass (ref b) (ref c))
    assert pass (ref b) (ref a)
  }
  var a = End { }
  var b = End { }
  ready (ref a) (ref b)
  var one = arr 18 byte
  var two = arr 18 byte
  assert std.pair.say (ref a.p) "1" one && std.pair.say (ref a.p) "2" two
  var line = one
  var x = b
  assert take (ref x) line && x.p.data
  line = one
  refused (ref x) (take (ref x) line)
  x = b
  line = two
  refused (ref x) (take (ref x) line)
  x = a
  line = one
  refused (ref x) (take (ref x) line)
  assert take (ref b) one && take (ref b) two && b.p.data
}

fn ready a ref End, b ref End = {
  begin a b false
  advance a b 5
  assert a.p.stage == std.pair.READY && b.p.stage == std.pair.READY
}

-- A friend f of both a and b is called by b, and calls a. It hands b's proof
-- for a on to a, in a record of its own.
-- f can read it.
-- Record 1 of g once more, with b's eight values in place of its own.
fn misdirected = {
  use std.pair
  var a = End { }
  var b = End { }
  var f = End { }
  var g = End { }
  begin (ref f) (ref b) false
  begin (ref a) (ref g) false
  assert pass (ref f) (ref b)
  assert pass (ref b) (ref f)
  assert pass (ref f) (ref b)
  var body = arr pair.OPENING byte
  std.blit body b.out[0..pair.OPENING]
  var reader = f
  reader.known[0] = friend 0x22 1
  assert take (ref reader) body
  advance (ref a) (ref g) 3
  g.p.sent = 0
  var values = arr pair.HIDDEN byte
  std.blit values body[pair.BOX + 1..pair.OPENING - 16]
  assert pair.record (ref g.p) pair.PROOFS values g.out[pair.BOX..pair.OPENING]
  g.p.reply = pair.OPENING
  refused (ref a) (pass (ref g) (ref a))
}

-- A Garden's call is led back to itself. Both ends then know the same friend
-- from the same side.
-- And with the caller's own proof in PROOF.
fn itself = {
  use std.pair
  for i in 0..2 {
    var a = End { }
    var b = End { }
    begin (ref a) (ref b) false
    a.known[0].side = byte (i + 1)
    b.known[0].side = byte (i + 1)
    advance (ref a) (ref b) 3
    refused (ref a) (pass (ref b) (ref a))
  }
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) false
  advance (ref a) (ref b) 4
  a.p.sent = 0
  let mine = pair.proof b.known[0].secret b.known[0].side a.p.transcript
  assert pair.record (ref a.p) pair.PROOF mine a.out[0..32 + pair.FRAME]
  refused (ref b) (pass (ref a) (ref b))
}

-- The called end shows another nonce than the one it chose before it saw the
-- caller's. All else about its messages is right.
fn late_choice = {
  for i in 0..2 {
    var a = End { }
    var b = End { }
    begin (ref a) (ref b) true
    advance (ref a) (ref b) 1
    if i == 1 then a.p.coins[32] = a.p.coins[32] ^ 1
    assert pass (ref b) (ref a)
    let good = pass (ref a) (ref b)
    if i == 0 then assert good else refused (ref b) good
  }
}

-- The public keys go through, so that the symbols match, but the boxes are
-- somebody else's.
-- b now asks its person, and the symbols match. a refuses what b sent.
-- Whoever made that box knows a, but not b, so it can't say APPROVE either.
-- The other box.
fn own_boxes = {
  use std.pair
  var a = End { }
  var b = End { }
  var coins = arr 64 byte
  try randombytes coins
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 2
  var secret = arr 32 byte
  let bound = pair.info (pair.digest (before (ref a) (ref b)) a.p.public a.out[pair.KEY..pair.OFFER])
  var x = a
  assert std.fs_wrap.sealinfo b.p.public bound coins secret x.out[pair.OFFER..pair.REVEAL]
  var y = b
  assert pass (ref x) (ref y)
  assert y.p.stage == pair.ASKING
  for i in 0..4 { assert y.p.symbols[i] == a.p.symbols[i] }
  x = a
  refused (ref x) (pass (ref y) (ref x))
  var fake = a
  fake.p.transcript = y.p.transcript
  pair.keys (ref fake.p) secret secret
  assert pair.record (ref fake.p) pair.APPROVE "" fake.out[0..pair.FRAME]
  fake.p.reply = pair.FRAME
  assert pair.approve (ref y.p) y.out[0..pair.FRAME]
  refused (ref y) (pass (ref fake) (ref y))
  assert pass (ref a) (ref b)
  let next = pair.info a.p.transcript
  assert std.fs_wrap.sealinfo a.p.public next coins secret b.out[0..pair.BOX]
  refused (ref a) (pass (ref b) (ref a))
}

-- T2, from what went over the wire.
fn before a ref End, b ref End -> arr 32 byte = {
  use std.pair
  var first = arr pair.COMMIT byte
  first[0] = pair.VERSION
  std.blit first[1..33] b.p.promise
  let one = pair.digest "garden.pair.v1 transcript\0" first ""
  pair.digest one b.out[0..pair.ANSWER] ""
}

-- An end with the right keys sends something for a project too early.
-- One person agreed. That is not enough in either direction.
fn early_data = {
  var a = End { }
  var b = End { }
  for i in 0..4 {
    use std.pair
    let meeting = i < 2
    begin (ref a) (ref b) meeting
    advance (ref a) (ref b) (if i == 3 then 3 else 4)
    var x = a
    if i == 2 then assert x.p.stage == pair.READY else refused (ref x) (pair.say (ref x.p) "hello" x.out[0..22])
    x = b
    refused (ref x) (pair.say (ref x.p) "hello" x.out[0..22])
    match i {
      0 => {
        assert pair.record (ref a.p) pair.DATA "hello" a.out[0..22]
        a.p.reply = 22
        refused (ref b) (pass (ref a) (ref b))
      }
      1 => {
        assert pair.approve (ref a.p) a.out[0..pair.FRAME]
        a.p.reply = pair.FRAME
        assert pass (ref a) (ref b)
        x = b
        refused (ref x) (pair.say (ref x.p) "hello" x.out[0..22])
        x = a
        refused (ref x) (pair.say (ref x.p) "hello" x.out[0..22])
        assert pair.record (ref b.p) pair.DATA "hello" b.out[0..22]
        b.p.reply = 22
        refused (ref a) (pass (ref b) (ref a))
      }
      2 => {
        a.p.sent = 0
        assert pair.record (ref a.p) pair.DATA "hello" a.out[0..22]
        a.p.reply = 22
        refused (ref b) (pass (ref a) (ref b))
      }
      _ => {
        b.p.sent = 0
        var body = arr pair.HIDDEN byte
        assert pair.record (ref b.p) pair.DATA body b.out[pair.BOX..pair.OPENING]
        refused (ref a) (pass (ref b) (ref a))
      }
    }
  }
}

-- DATA in place of the kind that should come, with all else right. Then PROOFS
-- from a caller who asked to meet, and MEET from one who didn't.
fn other_kinds = {
  use std.pair
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 4
  assert pair.record (ref a.p) pair.DATA "" a.out[0..pair.FRAME]
  a.p.reply = pair.FRAME
  refused (ref b) (pass (ref a) (ref b))
  for i in 0..2 {
    let kind = if i == 0 then pair.PROOF else pair.DATA
    begin (ref a) (ref b) false
    advance (ref a) (ref b) 4
    a.p.sent = 0
    let hers = pair.proof a.known[0].secret 1 a.p.transcript
    assert pair.record (ref a.p) kind hers a.out[0..32 + pair.FRAME]
    if i == 0 then assert pass (ref a) (ref b) else refused (ref b) (pass (ref a) (ref b))
  }
  for i in 0..2 {
    let kind = if i == 0 then pair.PROOFS else pair.DATA
    begin (ref a) (ref b) false
    advance (ref a) (ref b) 3
    b.p.sent = 0
    var body = arr pair.HIDDEN byte
    let his = pair.proof b.known[0].secret 2 b.p.transcript
    std.blit body[0..32] his
    assert pair.record (ref b.p) kind body b.out[pair.BOX..pair.OPENING]
    if i == 0 then assert pass (ref b) (ref a) else refused (ref a) (pass (ref b) (ref a))
  }
  for i in 0..2 {
    begin (ref a) (ref b) (i == 0)
    a.open = true
    advance (ref a) (ref b) 3
    b.p.sent = 0
    var body = arr pair.HIDDEN byte
    assert pair.record (ref b.p) (if i == 0 then pair.PROOFS else pair.MEET) body b.out[pair.BOX..pair.OPENING]
    refused (ref a) (pass (ref b) (ref a))
  }
}

-- A called end that speaks a later version, and otherwise this one.
fn other_version = {
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) true
  a.out[0] = std.pair.VERSION + 1
  refused (ref b) (pass (ref a) (ref b))
}

-- Nobody waits at the called end, which then keeps its key to itself.
-- ANSWER asks for something else.
-- The caller is unknown.
-- Being ready to meet somebody doesn't let a stranger in as a friend, and
-- doesn't count one who only looks for a friend.
-- A friend is still let in then.
-- A caller who knows nobody has nothing to prove.
-- MEET with something in it.
fn uninvited = {
  use std.pair
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) true
  a.open = false
  advance (ref a) (ref b) 1
  refused (ref a) (pass (ref b) (ref a))
  assert !a.p.shown
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 1
  b.out[pair.OFFER] = 2
  refused (ref a) (pass (ref b) (ref a))
  begin (ref a) (ref b) false
  b.known[0] = friend 0x23 2
  advance (ref a) (ref b) 3
  refused (ref a) (pass (ref b) (ref a))
  begin (ref a) (ref b) false
  a.open = true
  b.known[0] = friend 0x23 2
  advance (ref a) (ref b) 3
  refused (ref a) (pass (ref b) (ref a))
  assert !a.p.shown
  begin (ref a) (ref b) false
  a.open = true
  advance (ref a) (ref b) 5
  assert a.p.stage == pair.READY && b.p.stage == pair.READY && a.p.who == 0 && !a.p.shown
  if let _ = pair.pairing (ref a.p) then panic "pair_middle: a new secret for a friend\n"
  begin (ref a) (ref b) false
  b.count = 0
  refused (ref b) (pass (ref a) (ref b))
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 3
  b.p.sent = 0
  var body = arr pair.HIDDEN byte
  body[255] = 1
  assert pair.record (ref b.p) pair.MEET body b.out[pair.BOX..pair.OPENING]
  refused (ref a) (pass (ref b) (ref a))
}

-- The page can tell a caller who left before seeing the key from one who
-- left after.
fn hangs_up = {
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 1
  assert !a.p.shown
  var x = a
  refused (ref x) (take (ref x) b.out[0..5])
  assert !x.p.shown
  assert pass (ref b) (ref a)
  assert a.p.shown
  refused (ref a) (take (ref a) b.out[0..5])
  assert a.p.shown
  refused (ref a) (take (ref a) b.out[0..5])
}

-- One person says yes, twice, and the other nothing.
fn one_agrees = {
  use std.pair
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 4
  assert pair.approve (ref a.p) a.out[0..pair.FRAME]
  a.p.reply = pair.FRAME
  assert pass (ref a) (ref b)
  if let _ = pair.pairing (ref a.p) then panic "pair_middle: a's yes was enough\n"
  if let _ = pair.pairing (ref b.p) then panic "pair_middle: a's yes was enough for b\n"
  var x = a
  refused (ref x) (pair.approve (ref x.p) x.out[0..pair.FRAME])
  assert pair.record (ref a.p) pair.APPROVE "" a.out[0..pair.FRAME]
  refused (ref b) (pass (ref a) (ref b))
}

-- An entry that nobody filled in, a side that isn't one, and a ninth Garden.
fn bad_lists = {
  use std.pair
  var a = End { }
  var b = End { }
  for i in 0..4 {
    begin (ref a) (ref b) false
    a.known[1] = match i {
      0 => pair.Pairing { }
      1 => pair.Pairing { side = 1 }
      2 => friend 0x24 0
      _ => friend 0x24 3
    }
    a.count = 2
    advance (ref a) (ref b) 1
    refused (ref a) (pass (ref b) (ref a))
  }
  var many = arr 9 pair.Pairing
  for i in 0..9 { many[i] = friend (byte (i + 1)) 1 }
  begin (ref a) (ref b) false
  let n = a.p.reply
  var x = b
  assert pair.take (ref x.p) many[0..8] false a.out[0..n] x.out
  refused (ref b) (pair.take (ref b.p) many false a.out[0..n] b.out)
}

-- A caller whose key is no key for ML-KEM, and one whose key is none for X25519,
-- get none back.
fn bad_keys = {
  var a = End { }
  var b = End { }
  for i in 0..2 {
    begin (ref a) (ref b) true
    advance (ref a) (ref b) 1
    let first = if i == 0 then 0 else 1184
    for j in first..first + 32 { b.out[j] = if i == 0 then 255 else 0 }
    refused (ref a) (pass (ref b) (ref a))
    assert !a.p.shown
  }
}

-- The caller's person is the first to say yes.
fn caller_first = {
  use std.pair
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) true
  advance (ref a) (ref b) 4
  assert pair.approve (ref b.p) b.out[0..pair.FRAME]
  b.p.reply = pair.FRAME
  assert pass (ref b) (ref a) && a.p.stage == pair.ASKING
  assert pair.approve (ref a.p) a.out[0..pair.FRAME]
  a.p.reply = pair.FRAME
  assert pass (ref a) (ref b)
  let hers = try pair.pairing (ref a.p)
  let his = try pair.pairing (ref b.p)
  assert std.ap.equal hers.secret his.secret && !zero hers.secret
}

-- Two Gardens that paired twice know each other by an old secret and a new one,
-- which comes later in both lists.
fn paired_twice = {
  var a = End { }
  var b = End { }
  begin (ref a) (ref b) false
  a.known[1] = friend 0x24 2
  b.known[1] = friend 0x24 1
  a.count = 2
  b.count = 2
  advance (ref a) (ref b) 5
  assert a.p.stage == std.pair.READY && a.p.who == 1 && b.p.who == 1
}

-- The longest body, and one byte more at either end.
fn long = {
  use std.pair
  var a = End { }
  var b = End { }
  ready (ref a) (ref b)
  var body = arr 16384 byte
  var line = arr 16401 byte
  for i in 0..16384 { body[i] = byte (i % 251) }
  assert pair.say (ref a.p) body[0..16383] line[0..pair.LONGEST]
  assert take (ref b) line[0..pair.LONGEST] && b.p.data
  for i in 0..16383 { assert line[i + 1] == body[i] }
  refused (ref b) (take (ref b) line)
  refused (ref a) (pair.say (ref a.p) body line)
}

-- The last record goes through. One more is neither sent nor taken.
fn too_many = {
  use std.pair
  var a = End { }
  var b = End { }
  ready (ref a) (ref b)
  a.p.sent = pair.LAST - 1
  b.p.received = pair.LAST - 1
  var line = arr 18 byte
  assert pair.say (ref a.p) "1" line && take (ref b) line && b.p.data
  line = arr 18 byte
  line[0] = pair.DATA
  assert std.ap.crypto.seal a.p.outward (pair.LAST + 1) "" line
  refused (ref b) (take (ref b) line)
  refused (ref a) (pair.say (ref a.p) "1" line)
}

type Tally = rec won int, early int

-- Somebody in the middle has their own keys at each end and needs both screens
-- to agree. With 8 of the 24 bits that happens once in 256 tries.
-- Four standard deviations either way.
fn chance = {
  var cells = arr CELLS opt cell
  let tx, rx = channel Tally CELLS
  for i in 0..CELLS { cells[i] = spawn cell middle (clone tx) }
  var won = 0
  var early = 0
  for _ in 0..CELLS {
    let t = try recv rx
    won = won + t.won
    early = early + t.early
  }
  print "pair_middle: the middle won " won " of " (TRIES * CELLS) ", and " early " of " (64 * CELLS) " after seeing a key early\n"
  assert won >= 32 && won <= 96
  assert early == 64 * CELLS
}

fn middle tx wchan Tally = {
  var t = Tally { }
  for _ in 0..TRIES { if between false then t.won = t.won + 1 }
  for _ in 0..64 { if between true then t.early = t.early + 1 }
  try send tx t
}

fn eight p ref std.pair.Pair -> byte = p.symbols[0] << 2 | p.symbols[1] >> 4

-- Anna is called and Ben calls. m answers Anna and n is called by Ben. The best
-- that they can do is to finish with Ben first, and then look for a nonce that
-- gives Anna the same symbols. Anna's key and nonce go into hers, and they
-- haven't seen those yet, so they have to guess. With early they have.
fn between early bool -> bool = {
  use std.pair
  var a = End { }
  var m = End { }
  var n = End { }
  var b = End { }
  begin (ref a) (ref m) true
  begin (ref n) (ref b) true
  advance (ref n) (ref b) 3
  let want = eight (ref b.p)
  assert pass (ref a) (ref m)
  var guess = arr pair.OFFER byte
  if early then {
    std.blit guess[0..pair.KEY] a.p.public
    std.blit guess[pair.KEY..pair.OFFER] a.p.coins[32..64]
  } else try randombytes guess[pair.KEY..pair.OFFER]
  let first = pair.digest "garden.pair.v1 transcript\0" a.out[0..pair.COMMIT] ""
  var look = pair.Pair { }
  var found = false
  for i in 0..16384 {
    m.out[pair.KEY] = byte (i % 256)
    m.out[pair.KEY + 1] = byte (i / 256)
    look.transcript = pair.digest first m.out[0..pair.ANSWER] ""
    look.transcript = pair.digest look.transcript guess[0..pair.KEY] guess[pair.KEY..pair.OFFER]
    pair.look (ref look)
    if eight (ref look) == want then {
      found = true
      break
    }
  }
  assert found
  assert pass (ref m) (ref a)
  eight (ref a.p) == want
}

-- run: pair: two conversations match the independent Go program
-- run: pair: two cells met, and knew each other again
-- run: pair: ok

-- The values are what tests/fixtures/pair/vectors.go prints. It was written from
-- docs/pairing.md alone and shares no code with std.pair.
type End = rec p std.pair.Pair, out arr std.pair.REVEAL byte

type Letter = rec len int, bytes arr std.pair.REVEAL byte

global nobody arr 1 std.pair.Pairing

fn main = {
  meet ()
  known ()
  print "pair: two conversations match the independent Go program\n"
  cells ()
  print "pair: two cells met, and knew each other again\npair: ok\n"
}

-- One end's answer goes to the other, which has to take it.
fn pass giver ref End, taker ref End, known slice std.pair.Pairing = {
  let n = giver.p.reply
  assert std.pair.take (ref taker.p) known giver.out[0..n] taker.out
}

fn hashed e ref End, hex str = { assert vault.hexsame (sha256 e.out[0..e.p.reply]) hex }

fn start called ref End, caller ref End, coinsa str, coinsb str, meeting bool = {
  use std.pair
  assert pair.listen (ref called.p) coinsa meeting called.out[0..pair.COMMIT]
  called.p.reply = pair.COMMIT
  assert pair.call (ref caller.p) coinsb meeting
}

fn meet = {
  use std.pair
  var a = End { }
  var b = End { }
  var coinsa = arr pair.COINS byte
  var coinsb = arr pair.COINS byte
  for i in 0..pair.COINS {
    coinsa[i] = byte i
    coinsb[i] = byte (255 - i)
  }
  start (ref a) (ref b) coinsa coinsb true
  hashed (ref a) "df6a52cd8a535b9a49887037d5c76595313421e4fa906787a4bc29b7a4921346"
  pass (ref a) (ref b) nobody[0..0]
  hashed (ref b) "6f2e8522bda4e9bd16c19c4773a4ef0d7a428088e615fd82c34f7cff00d477ef"
  assert !a.p.shown
  pass (ref b) (ref a) nobody[0..0]
  hashed (ref a) "75c8f211895eb59b1af8c30110bd68ed61c42185f55e0163cd3a7dcab3123126"
  assert a.p.shown
  pass (ref a) (ref b) nobody[0..0]
  hashed (ref b) "c80c6e81b04e8d54c3f56a4695c5bdf644f53211b4c8641c64c1ffa8014d67ea"
  pass (ref b) (ref a) nobody[0..0]
  assert a.p.stage == pair.ASKING && b.p.stage == pair.ASKING
  assert vault.hexsame a.p.symbols "3e090234" && vault.hexsame b.p.symbols "3e090234"
  assert vault.hexsame a.p.transcript "ed75a22342faf963ad3eaeeba9d0768adf51f3a72ec55bf6e4151b9889c8b588"
  var press = arr pair.FRAME byte
  assert pair.approve (ref a.p) press
  assert vault.hexsame press "57cd5ae5872585ffe845ef98dd07c7a56e"
  assert pair.take (ref b.p) nobody[0..0] press b.out
  assert b.p.stage == pair.ASKING
  if let _ = pair.pairing (ref b.p) then panic "pair: a secret before both agreed\n"
  assert pair.approve (ref b.p) press
  assert vault.hexsame press "b70e04de0695d9b4a4fbd00e4d927885f1"
  assert pair.take (ref a.p) nobody[0..0] press a.out
  let mine = try pair.pairing (ref a.p)
  let yours = try pair.pairing (ref b.p)
  assert mine.side == 1 && yours.side == 2
  assert vault.hexsame mine.secret "c03f043ae21016bc4ca462fe4c5866d452a310cc2008a1d608e03604f4e3d137"
  assert vault.hexsame yours.secret "c03f043ae21016bc4ca462fe4c5866d452a310cc2008a1d608e03604f4e3d137"
  hello (ref a) (ref b) "7d7cebaf4ab3260deedcd0740df2533a661e7b9c4c9e494b715db7af8b58afd98cf4" "9951ad3472026119de8f98d26e0ad773be6e1e192d085dd43021ba9e8524b36700b3"
}

fn hello a ref End, b ref End, first str, second str = {
  use std.pair std.ap
  var line = arr 34 byte
  assert pair.say (ref a.p) "hello from called" line
  assert vault.hexsame line first
  assert pair.take (ref b.p) nobody[0..0] line b.out
  assert b.p.data && ap.equal line[1..18] "hello from called"
  assert pair.say (ref b.p) "hello from caller" line
  assert vault.hexsame line second
  assert pair.take (ref a.p) nobody[0..0] line a.out
  assert a.p.data && ap.equal line[1..18] "hello from caller"
}

fn friend n byte, side byte -> std.pair.Pairing = {
  var out = std.pair.Pairing { side = side }
  for i in 0..32 { out.secret[i] = n }
  out
}

fn known = {
  use std.pair
  var a = End { }
  var b = End { }
  var coinsa = arr pair.COINS byte
  var coinsb = arr pair.COINS byte
  for i in 0..pair.COINS {
    coinsa[i] = byte ((i + 7) % 256)
    coinsb[i] = byte ((3 * i + 1) % 256)
  }
  var hers = arr 2 pair.Pairing
  hers[0] = friend 0x44 1
  hers[1] = friend 0x22 1
  var his = arr 3 pair.Pairing
  his[0] = friend 0x11 1
  his[1] = friend 0x22 2
  his[2] = friend 0x33 2
  start (ref a) (ref b) coinsa coinsb false
  hashed (ref a) "2e4516f1cfe760b52d1f17058ceff8e3c30dc8f8f230e3cd1c7fb0af6077b9fa"
  pass (ref a) (ref b) his
  hashed (ref b) "b9c4d8fcdad13aac15d737fcf56a99bd1412be40dd2aec9ef2cc3b375fcbb924"
  pass (ref b) (ref a) hers
  hashed (ref a) "980eafb056a5b94a5299e9a2952f3da7259a5dded15f959214625cb105a2a34d"
  pass (ref a) (ref b) his
  hashed (ref b) "b21e5addfa82482dbff23c406e6b7dd07a72a127c938aade7bd6b8e9ae97bf08"
  pass (ref b) (ref a) hers
  assert vault.hexsame a.out[0..a.p.reply] "126283005b5bded60dceb4611aab56148f61e6cc678dfcf0952aeec70451c5e7eb44bfb7141098cbd811afc39caa8366a2"
  pass (ref a) (ref b) his
  assert a.p.stage == pair.READY && a.p.who == 1 && b.p.stage == pair.READY && b.p.who == 1
  assert vault.hexsame b.p.symbols "37151908"
  if let _ = pair.pairing (ref a.p) then panic "pair: a new secret without a meeting\n"
  hello (ref a) (ref b) "c829300747a92bc547d99d0f51a4ddf810fbca9ed35d681769c1949a9712d9a8e3fe" "96f635e92e0a202a7492a2181495dc31327b13de94229ea7b0652b12303158915b5b"
}

-- What one Garden's cell gets, and what it tells the person at it.
type Start = rec
  called bool,
  known opt std.pair.Pairing,
  tx wchan Letter,
  rx rchan Letter,
  person wchan Told,
  press rchan int

type Told = rec symbols arr 4 byte, done bool, got std.pair.Pairing

-- Anna and Ben meet. Later, in cells that remember only the pairing, Anna calls
-- Ben although he called her the first time.
fn cells = {
  let one, two = conversation false None None
  assert std.ap.equal one.secret two.secret && one.side == 1 && two.side == 2
  let _, _ = conversation true (Some one) (Some two)
}

fn conversation swapped bool, anna opt std.pair.Pairing, ben opt std.pair.Pairing -> std.pair.Pairing, std.pair.Pairing = {
  let toben, fromanna = channel Letter 1
  let toanna, fromben = channel Letter 1
  let ta, heara = channel Told 1
  let tb, hearb = channel Told 1
  let pressa, pa = channel int 1
  let pressb, pb = channel int 1
  let meeting = if let _ = anna then false else true
  let first = try spawn cell garden Start { !swapped, anna, toben, fromben, ta, pa }
  let second = try spawn cell garden Start { swapped, ben, toanna, fromanna, tb, pb }
  if meeting then {
    let a = try recv heara
    let b = try recv hearb
    assert !a.done && !b.done && std.ap.equal a.symbols b.symbols
    try send pressa 1
    try send pressb 1
  }
  let a = try recv heara
  let b = try recv hearb
  assert a.done && b.done && try await first == 0 && try await second == 0
  a.got, b.got
}

fn garden s Start = {
  use std.pair
  var start = s
  var known = arr 1 pair.Pairing
  var count = 0
  if let k = start.known then {
    known[0] = k
    count = 1
  }
  var p = pair.Pair { }
  var out = Letter { }
  var coins = arr pair.COINS byte
  try randombytes coins
  if start.called then {
    assert pair.listen (ref p) coins (count == 0) out.bytes[0..pair.COMMIT]
    out.len = pair.COMMIT
    try send start.tx out
  } else assert pair.call (ref p) coins (count == 0)
  while p.stage != pair.READY {
    let before = p.stage
    select {
      recv start.rx message => {
        var m = try message
        assert pair.take (ref p) known[0..count] m.bytes[0..m.len] out.bytes
        out.len = p.reply
      }
      recv start.press _ => {
        assert pair.approve (ref p) out.bytes[0..pair.FRAME]
        out.len = pair.FRAME
      }
    }
    if out.len > 0 then try send start.tx out
    out.len = 0
    if p.stage == pair.ASKING && before != pair.ASKING then try send start.person Told { symbols = p.symbols }
  }
  assert pair.say (ref p) "hello" out.bytes[0..5 + pair.FRAME]
  out.len = 5 + pair.FRAME
  try send start.tx out
  var m = try recv start.rx
  assert pair.take (ref p) known[0..count] m.bytes[0..m.len] out.bytes
  assert p.data && std.ap.equal m.bytes[1..6] "hello"
  var told = Told { done = true }
  if let kept = pair.pairing (ref p) then told.got = kept
  try send start.person told
}

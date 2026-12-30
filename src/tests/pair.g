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

fn erased s str = { for b in s { assert b == 0 } }

-- One end's answer goes to the other, which has to take it.
fn pass giver ref End, taker ref End, known slice std.pair.Pairing, open bool = {
  let n = giver.p.reply
  assert std.pair.take (ref taker.p) known open giver.out[0..n] taker.out
}

fn hashed e ref End, hex str = { assert vault.hexsame (sha256 e.out[0..e.p.reply]) hex }

fn start called ref End, caller ref End, coinsa str, coinsb str, meeting bool = {
  use std.pair
  called.p = pair.Pair { called = true, who = -1 }
  std.blit called.p.coins coinsa
  assert pair.commit (ref called.p) called.out[0..pair.COMMIT]
  called.p.reply = pair.COMMIT
  caller.p = pair.Pair { meeting = meeting, who = -1 }
  std.blit caller.p.coins coinsb
  assert pair.dial (ref caller.p)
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
  pass (ref a) (ref b) nobody[0..0] true
  hashed (ref b) "b08f12751a2f85eed0b59515badf431327b11dd8cfc3964e03b322ea34638500"
  assert !a.p.shown
  pass (ref b) (ref a) nobody[0..0] true
  hashed (ref a) "9f3806c8eaf0dc8b597f06d3395ec4a986486badcf9b9ea78393d3b3c0ab1ee8"
  assert a.p.shown
  pass (ref a) (ref b) nobody[0..0] true
  hashed (ref b) "6204e830fc88578a6f1cd5d21188ea921fcd6be1e6a59346c3bb8188a77f3a15"
  pass (ref b) (ref a) nobody[0..0] true
  assert a.p.stage == pair.ASKING && b.p.stage == pair.ASKING
  erased a.p.coins
  erased b.p.coins
  assert vault.hexsame a.p.symbols "11272127" && vault.hexsame b.p.symbols "11272127"
  assert vault.hexsame a.p.transcript "9fbe84bd55371b558b797eebcdd08f14365eb878ecfafc3ecd420d4ec5facdfd"
  var press = arr pair.FRAME byte
  assert pair.approve (ref a.p) press
  assert vault.hexsame press "6149c485b2a5e4f5219b4057e91f331551"
  assert pair.take (ref b.p) nobody[0..0] true press b.out
  assert b.p.stage == pair.ASKING
  if let _ = pair.pairing (ref b.p) then panic "pair: a secret before both agreed\n"
  assert pair.approve (ref b.p) press
  assert vault.hexsame press "b556ac3e657dfafb349b402065b58f82ab"
  assert pair.take (ref a.p) nobody[0..0] true press a.out
  let mine = try pair.pairing (ref a.p)
  let yours = try pair.pairing (ref b.p)
  assert mine.side == 1 && yours.side == 2 && a.p.who == -1 && b.p.who == -1
  erased a.p.secret
  erased b.p.secret
  if let _ = pair.pairing (ref a.p) then panic "pair: the secret a second time\n"
  assert vault.hexsame mine.secret "7ae8b003315e1521841496eae51996bb011095046543031e1947cad0d4e11767"
  assert vault.hexsame yours.secret "7ae8b003315e1521841496eae51996bb011095046543031e1947cad0d4e11767"
  hello (ref a) (ref b) "5f9d893317ef87dc86241935dc73762e90853d0509b6e9866c657607ece76fb0a389" "ec0ab3ce3c3f0ea715c88f0316250c77cbb70bbb2731e8fec9736815dd344161e228"
}

fn hello a ref End, b ref End, first str, second str = {
  use std.pair std.ap
  var line = arr 34 byte
  assert pair.say (ref a.p) "hello from called" line
  assert vault.hexsame line first
  assert pair.take (ref b.p) nobody[0..0] false line b.out
  assert b.p.data && ap.equal line[1..18] "hello from called"
  assert pair.say (ref b.p) "hello from caller" line
  assert vault.hexsame line second
  assert pair.take (ref a.p) nobody[0..0] false line a.out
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
  pass (ref a) (ref b) his false
  hashed (ref b) "e553c5832d2996538311a521e8a1831ee33ff68212defc653b56b848805fead7"
  pass (ref b) (ref a) hers false
  hashed (ref a) "afac1c61aabc5fdaeb2503d104eaef00d87f34d175aa43da864191ccfb6024d8"
  pass (ref a) (ref b) his false
  hashed (ref b) "35bae4e49046f10dde9a8ccef3e548a7943b6c88da4db6b256c9d1034f3c7b38"
  pass (ref b) (ref a) hers false
  assert vault.hexsame a.out[0..a.p.reply] "b09a161a85f7a516a1ae9621918ad57829985bdaa078d3f9da6e719cef0ad61f6dc91704df9e1a44557672f77bcc8efeae"
  pass (ref a) (ref b) his false
  assert a.p.stage == pair.READY && a.p.who == 1 && b.p.stage == pair.READY && b.p.who == 1
  assert !a.p.shown
  erased a.p.coins
  erased b.p.coins
  erased a.p.secret
  erased b.p.secret
  assert vault.hexsame b.p.symbols "04352012"
  if let _ = pair.pairing (ref a.p) then panic "pair: a new secret without a meeting\n"
  hello (ref a) (ref b) "2ce18e01c8c670f2b5cf00666c05b06e19aeafa2ac11ccfdbd6ca74e9bee169012af" "df0ae83f757a7902026b1a0719daf3f47c9b08e6399a4726bf631e65f477be3c8095"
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
  if start.called then {
    assert pair.listen (ref p) out.bytes[0..pair.COMMIT]
    out.len = pair.COMMIT
    try send start.tx out
  } else assert pair.call (ref p) (count == 0)
  while p.stage != pair.READY {
    let before = p.stage
    select {
      recv start.rx message => {
        var m = try message
        assert pair.take (ref p) known[0..count] (count == 0) m.bytes[0..m.len] out.bytes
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
  assert pair.take (ref p) known[0..count] (count == 0) m.bytes[0..m.len] out.bytes
  assert p.data && std.ap.equal m.bytes[1..6] "hello"
  var told = Told { done = true }
  if let kept = pair.pairing (ref p) then told.got = kept
  try send start.person told
}

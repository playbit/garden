-- Two Gardens get to know each other, and know each other again later
-- (docs/pairing.md). This makes and reads messages. Whoever carries them also
-- sets the time limits. One end listens and the other calls:
--
--   listen p out                    the called end's first message
--   call p meeting                  the caller waits for it
--   take p known open message out   read one message, and answer with out[0..p.reply]
--   approve p out                   the person here says that the symbols match
--   say p body out                  a record of its own, once p.stage is READY
--   pairing p                       what to keep after a meeting, once
--
-- out has COMMIT bytes for listen, at least REVEAL for take, FRAME for approve,
-- and body.len + FRAME for say, at most LONGEST. False from any of them, a wrong
-- size included, means that it is over and p has forgotten its keys.
-- The carrier has rules to keep (docs/pairing.md, What the carrier must do).
const VERSION byte = 1

const COINS int = 192
const KEY int = 1216
const BOX int = 1169
const HIDDEN int = 256

-- A public key and its nonce.
const OFFER int = 1248

const COMMIT int = 33
const ANSWER int = 1249
const REVEAL int = 2417
const OPENING int = 1442

-- Around the body of a record: its kind and its tag.
const FRAME int = 17

const LONGEST int = 16400

-- Gardens that one keeps. PROOFS has room for as many.
const LIMIT int = 8

-- The last record in a direction. TLS 1.3 stops AES-GCM at about 2^24.5 full
-- ones for a key (RFC 8446, 5.5).
const LAST u64 = 16777216

const MEET byte = 1
const PROOFS byte = 2
const PROOF byte = 3
const APPROVE byte = 4
const DATA byte = 5

-- What an end waits for.
const OVER int = 0

const COMMITTED int = 1
const CALLING int = 2
const ANSWERED int = 3
const REVEALED int = 4
const ASKING int = 5
const PROVING int = 6
const READY int = 7

-- side is this Garden's: 1 if it was called when the two met, 2 if it called.
type Pairing = rec secret arr 32 byte, side byte

-- shown stays when all else is forgotten. It says that the called end's key
-- went out to somebody who asked to meet, and has seen the symbols. A person
-- sees them only at ASKING. who is the index of the Garden that proved itself,
-- or -1. data says that the message just taken holds DATA, with its body from 1
-- to 16 bytes before the end.
type Pair = rec
  stage int,
  called bool,
  meeting bool,
  shown bool,
  approved bool,
  agreed bool,
  data bool,
  reply int,
  who int,
  symbols arr 4 byte,
  coins arr COINS byte,
  public arr KEY byte,
  promise arr 32 byte,
  transcript arr 32 byte,
  secret arr 32 byte,
  outward ap.crypto.Keys,
  inward ap.crypto.Keys,
  sent u64,
  received u64

fn digest first str, second str, third str -> arr 32 byte = {
  var all = buffer 1300 byte
  for b in first { push all b }
  for b in second { push all b }
  for b in third { push all b }
  sha256 all
}

fn same a str, b str -> bool = {
  var diff = byte 0
  for i in 0..32 { diff = diff | a[i] ^ b[i] }
  diff == 0
}

fn forget p ref Pair = {
  let shown = p.shown
  p = Pair { shown = shown, who = -1 }
}

fn over p ref Pair -> bool = {
  forget p
  false
}

fn listen p ref Pair, out view byte -> bool = {
  p = Pair { called = true, who = -1 }
  if !randombytes p.coins then return over p
  commit p out
}

-- The rest of listen, for coins that a test chose.
fn commit p ref Pair, out view byte -> bool = {
  if out.len != COMMIT || !fs_wrap.publickey p.coins[0..32] p.public then return over p
  let promise = digest "garden.pair.v1 commit\0" p.public p.coins[32..64]
  out[0] = VERSION
  blit out[1..33] promise
  p.transcript = digest "garden.pair.v1 transcript\0" out ""
  p.stage = COMMITTED
  true
}

-- meeting is only for a person who pressed. Otherwise this proves a pairing.
fn call p ref Pair, meeting bool -> bool = {
  p = Pair { meeting = meeting, who = -1 }
  if !randombytes p.coins then return over p
  dial p
}

-- The same for call.
fn dial p ref Pair -> bool = {
  if !fs_wrap.publickey p.coins[0..32] p.public then return over p
  p.stage = CALLING
  true
}

-- An entry that nobody filled in would let anybody in who tries zeros.
fn usable known slice Pairing -> bool = {
  let zeros = arr 32 byte
  for k in known { if k.side != 1 && k.side != 2 || same k.secret zeros then return false }
  known.len <= LIMIT
}

-- open says that the person here waits to meet somebody, and that no other
-- meeting is unfinished. It counts when a caller asks to meet.
fn take p ref Pair, known slice Pairing, open bool, message view byte, out view byte -> bool = {
  if p.stage == COMMITTED then p.meeting = open
  read p known message out
}

scrub fn read p ref Pair, known slice Pairing, message view byte, out view byte -> bool = {
  p.reply = 0
  p.data = false
  if out.len < REVEAL || !usable known then return over p
  let good = match p.stage {
    CALLING => answer p known message out
    COMMITTED => reveal p message out
    ANSWERED => opening p known message out
    REVEALED => opened p known message out
    ASKING => agreed p message
    PROVING => proved p known message
    READY => receive p message == int DATA
    _ => false
  }
  if !good then return over p
  true
}

fn answer p ref Pair, known slice Pairing, message str, out view byte -> bool = {
  if !p.meeting && known.len == 0 then return false
  if message.len != COMMIT || message[0] != VERSION then return false
  blit p.promise message[1..33]
  p.transcript = digest "garden.pair.v1 transcript\0" message ""
  blit out[0..KEY] p.public
  blit out[KEY..OFFER] p.coins[32..64]
  out[OFFER] = if p.meeting then 1 else 0
  p.transcript = digest p.transcript out[0..ANSWER] ""
  p.reply = ANSWER
  p.stage = ANSWERED
  true
}

fn info t arr 32 byte -> arr 51 byte = {
  var out = arr 51 byte
  blit out[0..19] "garden.pair.v1 box\0"
  blit out[19..51] t
  out
}

fn reveal p ref Pair, message str, out view byte -> bool = {
  if message.len != ANSWER || message[OFFER] > 1 then return false
  let asked = message[OFFER] == 1
  if asked && !p.meeting then return false
  p.meeting = asked
  p.transcript = digest p.transcript message ""
  p.transcript = digest p.transcript p.public p.coins[32..64]
  let bound = info p.transcript
  if !fs_wrap.sealinfo message[0..KEY] bound p.coins[96..160] p.coins[64..96] out[OFFER..REVEAL] then return false
  blit out[0..KEY] p.public
  blit out[KEY..OFFER] p.coins[32..64]
  look p
  p.transcript = digest p.transcript out[OFFER..REVEAL] ""
  p.shown = p.meeting
  p.reply = REVEAL
  p.stage = REVEALED
  true
}

-- Four numbers of 6 bits, from what both ends showed before any box.
fn look p ref Pair = {
  let h = digest "garden.pair.v1 symbols\0" p.transcript ""
  p.symbols[0] = h[0] >> 2
  p.symbols[1] = (h[0] & 3) << 4 | h[1] >> 4
  p.symbols[2] = (h[1] & 15) << 2 | h[2] >> 6
  p.symbols[3] = h[2] & 63
}

fn opening p ref Pair, known slice Pairing, message str, out view byte -> bool = {
  if message.len != REVEAL then return false
  let promise = digest "garden.pair.v1 commit\0" message[0..KEY] message[KEY..OFFER]
  if !same promise p.promise then return false
  p.transcript = digest p.transcript message[0..KEY] message[KEY..OFFER]
  look p
  var theirs = arr 32 byte
  let first = info p.transcript
  if !fs_wrap.openinfo p.coins[0..32] first message[OFFER..REVEAL] theirs then return false
  p.transcript = digest p.transcript message[OFFER..REVEAL] ""
  let second = info p.transcript
  if !fs_wrap.sealinfo message[0..KEY] second p.coins[96..160] p.coins[64..96] out[0..BOX] then return false
  p.transcript = digest p.transcript out[0..BOX] ""
  keys p theirs p.coins[64..96]
  var body = arr HIDDEN byte
  if !p.meeting then proofs p known body
  erasebytes p.coins
  if !record p (if p.meeting then MEET else PROOFS) body out[BOX..OPENING] then return false
  p.reply = OPENING
  p.stage = if p.meeting then ASKING else PROVING
  true
}

fn opened p ref Pair, known slice Pairing, message view byte, out view byte -> bool = {
  if message.len != OPENING then return false
  var theirs = arr 32 byte
  let bound = info p.transcript
  if !fs_wrap.openinfo p.coins[0..32] bound message[0..BOX] theirs then return false
  p.transcript = digest p.transcript message[0..BOX] ""
  keys p p.coins[64..96] theirs
  erasebytes p.coins
  let kind = receive p message[BOX..OPENING]
  let body = message[BOX + 1..OPENING - 16]
  if p.meeting then {
    for b in body { if b != 0 then return false }
    p.stage = ASKING
    return kind == int MEET
  }
  if kind != int PROOFS then return false
  if !recognize p known body then return false
  let mine = proof known[p.who].secret known[p.who].side p.transcript
  if !record p PROOF mine out[0..32 + FRAME] then return false
  p.reply = 32 + FRAME
  p.stage = READY
  true
}

-- HKDF-SHA256 (RFC 5869) with one block for each key.
fn expand root arr 32 byte, label str -> arr 32 byte = {
  var message = buffer 23 byte
  for b in label { push message b }
  push message 1
  quic.crypto.hmac root message
}

fn keys p ref Pair, a str, b str = {
  var both = arr 64 byte
  blit both[0..32] a
  blit both[32..64] b
  let root = quic.crypto.hmac p.transcript both
  let called = expand root "garden.pair.v1 called\0"
  let caller = expand root "garden.pair.v1 caller\0"
  if p.meeting then p.secret = expand root "garden.pair.v1 secret\0"
  p.outward.cipher = ap.crypto.schedule (if p.called then called else caller)
  p.inward.cipher = ap.crypto.schedule (if p.called then caller else called)
}

fn proof secret arr 32 byte, side byte, transcript arr 32 byte -> arr 32 byte = {
  var message = arr 54 byte
  blit message[0..21] "garden.pair.v1 proof\0"
  message[21] = side
  blit message[22..54] transcript
  quic.crypto.hmac secret message
}

-- A proof for each Garden known here and random bytes in the other slots, in
-- random order, so that a friend can't count them.
fn proofs p ref Pair, known slice Pairing, out view byte = {
  var random = arr 320 byte
  keccak.shake256 p.coins[160..192] random
  blit out random[0..HIDDEN]
  var order = arr LIMIT int
  for i in 0..LIMIT { order[i] = i }
  for i in 0..LIMIT {
    let j = i + int (quic.crypto.paddedword random (HIDDEN + 8 * i) % u64 (LIMIT - i))
    let n = order[i]
    order[i] = order[j]
    order[j] = n
  }
  for i in 0..known.len {
    let mine = proof known[i].secret known[i].side p.transcript
    blit out[32 * order[i]..32 * order[i] + 32] mine
  }
}

-- Who made one of these proofs? It has to be the other side of a pairing.
fn recognize p ref Pair, known slice Pairing, values str -> bool = {
  var found = false
  for i in 0..known.len {
    let theirs = proof known[i].secret (3 - known[i].side) p.transcript
    for j in 0..values.len / 32 {
      if same theirs values[32 * j..32 * j + 32] then {
        p.who = i
        found = true
      }
    }
  }
  found
}

fn proved p ref Pair, known slice Pairing, message view byte -> bool = {
  if message.len != 32 + FRAME || receive p message != int PROOF then return false
  if !recognize p known message[1..33] then return false
  p.stage = READY
  true
}

fn agreed p ref Pair, message view byte -> bool = {
  if message.len != FRAME || receive p message != int APPROVE || p.agreed then return false
  p.agreed = true
  if p.approved then p.stage = READY
  true
}

-- Only a person's press comes here.
scrub fn approve p ref Pair, out view byte -> bool = {
  if p.stage != ASKING || p.approved || out.len != FRAME then return over p
  if !record p APPROVE "" out then return over p
  p.approved = true
  if p.agreed then p.stage = READY
  true
}

scrub fn say p ref Pair, body str, out view byte -> bool = {
  if p.stage != READY || !record p DATA body out then return over p
  true
}

-- p keeps nothing of it.
fn pairing p ref Pair -> opt Pairing = {
  if p.stage != READY || !p.meeting then return None
  let made = Pairing { p.secret, (if p.called then 1 else 2) }
  erasebytes p.secret
  p.meeting = false
  Some made
}

fn record p ref Pair, kind byte, body str, out view byte -> bool = {
  if out.len != body.len + FRAME || out.len > LONGEST || p.sent == LAST then return false
  p.sent = p.sent + 1
  out[0] = kind
  blit out[1..body.len + 1] body
  ap.crypto.seal p.outward p.sent "" out
}

-- The kind, or -1. The records come in order, so the count is the nonce.
fn receive p ref Pair, message view byte -> int = {
  if message.len < FRAME || message.len > LONGEST || p.received == LAST then return -1
  p.received = p.received + 1
  if !ap.crypto.open p.inward p.received "" message then return -1
  p.data = message[0] == DATA
  int message[0]
}

-- What an unfinished review keeps, an ordinary file beside the project and
-- outside the program. It names inputs and answers. Everything else is
-- computed again from them, on whichever computer opens it.

const MAGIC str = "GRDNRVW1"
const JOINS int = 16
const DECISIONS int = 4096
const BYTES int = 393216

-- A revision is its filesystem's name for it: eight bytes and one to three
-- saves of 24. A review compares those bytes and never reads them.
type Named = rec size int, bytes arr 80 byte

-- What the candidate was when it took in a revision. first is the join
-- that makes the candidate from the target and the source.
type Join = rec first bool, had Named, took Named

-- waiting means that the last join has a plan to write.
type Record = rec
  target std.fs.FileRef,
  candidate std.fs.FileRef,
  source Named,
  waiting bool

global current Record
global joins buffer JOINS Join

fn start target std.fs.FileRef, source str = {
  current = Record { target = target, source = named source }
  trim joins
  trim decisions
}

-- Forget the join that has a plan to write.
fn drop_last = {
  var kept = buffer JOINS Join
  for i in 0..joins.len - 1 { push kept joins[i] }
  trim joins
  for j in kept { push joins j }
  current.waiting = false
}

fn revision bytes str -> bool = bytes.len > 8 && bytes.len <= 80 && bytes.len % 24 == 8 && same bytes[0..8] "GRDNREV2"

fn named bytes str -> Named = {
  var n = Named { size = bytes.len }
  std.blit n.bytes[0..bytes.len] bytes
  n
}

fn bytes n Named -> buffer 80 byte = {
  var out = buffer 80 byte
  for i in 0..n.size { push out n.bytes[i] }
  out
}

-- A named revision in a record, with the rest of its room zero.
fn valid n Named -> bool = n.size >= 0 && n.size <= 80 && revision n.bytes[0..n.size]

fn number out ref buffer byte, n int = {
  var bytes = arr 8 byte
  store bytes 0 n
  put out bytes
}

fn write -> buffer byte = {
  var out = buffer byte
  put (ref out) MAGIC
  put (ref out) (encode current.target)
  put (ref out) (encode current.candidate)
  put (ref out) (encode current.source)
  number (ref out) (if current.waiting then 1 else 0)
  number (ref out) joins.len
  number (ref out) decisions.len
  for j in joins {
    number (ref out) (if j.first then 1 else 0)
    put (ref out) (encode j.had)
    put (ref out) (encode j.took)
  }
  for d in decisions {
    put (ref out) d.key
    put (ref out) d.holds
    number (ref out) (int (byte d.choice))
  }
  out
}

const FIXED int = 168
const JOIN int = 184

-- False for anything this version did not write. Nothing is kept then.
fn read bytes str -> bool = {
  let good = parse bytes
  if !good then start { } ""
  good
}

fn parse bytes str -> bool = {
  start { } ""
  if bytes.len < FIXED || bytes.len > BYTES || !same bytes[0..8] MAGIC then return false
  current.target = try decode std.fs.FileRef bytes[8..32]
  current.candidate = try decode std.fs.FileRef bytes[32..56]
  current.source = try decode Named bytes[56..144]
  let waiting = load int bytes 144
  let joined = load int bytes 152
  let made = load int bytes 160
  if current.candidate.file == current.target.file then return false
  if !valid current.source || waiting != 0 && waiting != 1 || joined < waiting || joined > JOINS then return false
  if made < 0 || made > DECISIONS || bytes.len - FIXED != joined * JOIN + made * 72 then return false
  current.waiting = waiting == 1
  for n in 0..joined {
    let pos = FIXED + JOIN * n
    let first = load int bytes pos
    let j = Join { first == 1, try decode Named bytes[pos + 8..pos + 96], try decode Named bytes[pos + 96..pos + 184] }
    if first != 0 && first != 1 || !valid j.had || !valid j.took then return false
    push joins j
  }
  for n in 0..made {
    let pos = FIXED + JOIN * joined + 72 * n
    var d = Decision { }
    std.blit d.key bytes[pos..pos + 32]
    std.blit d.holds bytes[pos + 32..pos + 64]
    let choice = load int bytes (pos + 64)
    if choice < 0 || choice > 2 then return false
    d.choice = if choice == 0 then Target else if choice == 1 then Source else Accepted
    push decisions d
  }
  true
}

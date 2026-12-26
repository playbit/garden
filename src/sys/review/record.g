-- What an unfinished review keeps, an ordinary file beside the project and
-- outside the program. It names inputs and answers. Everything else is
-- computed again from them, on whichever computer opens it.

const MAGIC str = "GRDNRVW1"
const COMPARED str = "GRDNCMP1"

-- A target that moves adds a comparison and keeps the earlier ones, so
-- no question is lost. The candidate has to satisfy each of them.
const ROUNDS int = 16

const DECISIONS int = 4096

-- Three joined revisions after a comparison's own fields.
const COMPARISON int = 288

const BYTES int = 393216

-- A revision is its filesystem's name for it: eight bytes and one to three
-- saves of 24. A review compares those bytes and never reads them.
type Named = rec size int, bytes arr 80 byte

-- first compares the target with the source. A later one compares the
-- candidate with what the target became. planned means that its plan is
-- in the candidate.
type Round = rec first bool, planned bool, sides arr 3 Named

type Record = rec target std.fs.FileRef, candidate std.fs.FileRef

global current Record
global rounds buffer ROUNDS Round

fn start target std.fs.FileRef = {
  current = Record { target = target }
  trim rounds
  trim decisions
}

fn revision bytes str -> bool = bytes.len > 8 && bytes.len <= 80 && bytes.len % 24 == 8 && same bytes[0..8] "GRDNREV2"

fn named bytes str -> Named = {
  var n = Named { size = bytes.len }
  std.blit n.bytes[0..bytes.len] bytes
  n
}

-- One comparison is one file, so no copy of the record can lose it.
fn comparison r Round -> buffer byte = {
  var out = buffer byte
  put (ref out) COMPARED
  number (ref out) (if r.first then 1 else 0)
  number (ref out) (if r.planned then 1 else 0)
  for i in 0..3 {
    number (ref out) r.sides[i].size
    put (ref out) r.sides[i].bytes[0..r.sides[i].size]
  }
  out
}

fn compared bytes str -> opt Round = {
  if bytes.len < 24 || !same bytes[0..8] COMPARED then return None
  let first = load int bytes 8
  let planned = load int bytes 16
  if first != 0 && first != 1 || planned != 0 && planned != 1 then return None
  var r = Round { first = first == 1, planned = planned == 1 }
  var pos = 24
  for i in 0..3 {
    if bytes.len - pos < 8 then return None
    let n = load int bytes pos
    pos = pos + 8
    if n < 0 || n > bytes.len - pos || !revision bytes[pos..pos + n] then return None
    r.sides[i] = named bytes[pos..pos + n]
    pos = pos + n
  }
  if pos != bytes.len then return None
  Some r
}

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
  number (ref out) decisions.len
  for d in decisions {
    put (ref out) d.key
    put (ref out) d.holds
    number (ref out) (int (byte d.choice))
  }
  out
}

const FIXED int = 64

-- False for anything this version did not write. Nothing is kept then.
fn read bytes str -> bool = {
  let good = parse bytes
  if !good then start { }
  good
}

fn parse bytes str -> bool = {
  start { }
  if bytes.len < FIXED || bytes.len > BYTES || !same bytes[0..8] MAGIC then return false
  current.target = try decode std.fs.FileRef bytes[8..32]
  current.candidate = try decode std.fs.FileRef bytes[32..56]
  let made = load int bytes 56
  if made < 0 || made > DECISIONS || bytes.len - FIXED != made * 72 then return false
  for n in 0..made {
    let pos = FIXED + 72 * n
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

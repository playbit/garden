-- What an unfinished review keeps, an ordinary file beside the project and
-- outside the program. It names inputs and answers. Everything else is
-- computed again from them, on whichever computer opens it.

const MAGIC str = "GRDNRVW1"

-- A target that moves adds a comparison and keeps the earlier ones, so
-- no question is lost. The candidate has to satisfy each of them.
const ROUNDS int = 16

-- A joined revision of three saves, and three of those for each round.
const REVISION int = 80

const NAMED int = ROUNDS * 3 * REVISION
const DECISIONS int = 4096
const BYTES int = 393216

-- Preparing: the candidate may be partly written. Write its plan again.
type Phase = enum#byte Preparing#0 | Open#1

type Round = rec base Span, target Span, source Span

-- A revision is its filesystem's name for it. This record compares those
-- bytes and never reads them.
type Record = rec phase Phase, target std.fs.FileRef, candidate std.fs.FileRef

global current Record
global rounds buffer ROUNDS Round
global revisions buffer NAMED byte

fn start target std.fs.FileRef, candidate std.fs.FileRef = {
  current = Record { Preparing, target, candidate }
  trim rounds
  trim revisions
  trim decisions
}

fn revision bytes str -> Span = {
  let first = revisions.len
  for b in bytes { push revisions b }
  Span { true, first, revisions.len }
}

-- False when a review has compared as often as it may.
fn compare base str, target str, source str -> bool = {
  if rounds.len == ROUNDS || base.len > REVISION || target.len > REVISION || source.len > REVISION then return false
  push rounds Round { revision base, revision target, revision source }
  true
}

fn number out ref buffer byte, n int = {
  var bytes = arr 8 byte
  store bytes 0 n
  put out bytes
}

fn write -> buffer byte = {
  var out = buffer byte
  put (ref out) MAGIC
  number (ref out) (int (byte current.phase))
  put (ref out) (encode current.target)
  put (ref out) (encode current.candidate)
  number (ref out) rounds.len
  number (ref out) decisions.len
  for r in rounds {
    for i in 0..3 {
      let s = if i == 0 then r.base else if i == 1 then r.target else r.source
      number (ref out) (s.end - s.start)
      put (ref out) revisions[s.start..s.end]
    }
  }
  for d in decisions {
    put (ref out) d.key
    put (ref out) d.holds
    number (ref out) (int (byte d.choice))
  }
  out
}

const FIXED int = 80

-- False for anything this version did not write. Nothing is kept then.
fn read bytes str -> bool = {
  let good = parse bytes
  if !good then start { } { }
  good
}

fn parse bytes str -> bool = {
  start { } { }
  if bytes.len < FIXED || bytes.len > BYTES || !same bytes[0..8] MAGIC then return false
  let phase = load int bytes 8
  if phase != 0 && phase != 1 then return false
  current.phase = if phase == 0 then Preparing else Open
  current.target = try decode std.fs.FileRef bytes[16..40]
  current.candidate = try decode std.fs.FileRef bytes[40..64]
  let count = load int bytes 64
  let made = load int bytes 72
  if count < 1 || count > ROUNDS || made < 0 || made > DECISIONS then return false
  var pos = FIXED
  for _ in 0..count {
    var sides = arr 3 Span
    for i in 0..3 {
      if bytes.len - pos < 8 then return false
      let n = load int bytes pos
      pos = pos + 8
      if n < 0 || n > REVISION || n > bytes.len - pos then return false
      sides[i] = revision bytes[pos..pos + n]
      pos = pos + n
    }
    push rounds Round { sides[0], sides[1], sides[2] }
  }
  if bytes.len - pos != made * 72 then return false
  for _ in 0..made {
    var d = Decision { }
    std.blit d.key bytes[pos..pos + 32]
    std.blit d.holds bytes[pos + 32..pos + 64]
    let choice = load int bytes (pos + 64)
    if choice < 0 || choice > 2 then return false
    d.choice = if choice == 0 then Target else if choice == 1 then Source else Accepted
    push decisions d
    pos = pos + 72
  }
  true
}

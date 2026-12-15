-- A stroke is one round-ended line in paper coordinates. A tap is
-- a line of length zero. Both views paint only what comes back.
const SIDE int = 512

const LIMIT int = 65536
const THICK int = 9
const ERASER int = 7

type Stroke = rec
  x u16,
  y u16,
  x1 u16,
  y1 u16,
  radius byte,
  ink byte

type Drawing = rec edit wchan Stroke, updates rchan arr Stroke

-- Only the launcher can replace a subscription.
type Join = rec second bool, out wchan arr Stroke

type Book = rec edit wchan Stroke, join wchan Join

fn open book ref Book, second bool -> Drawing = {
  let out, updates = channel arr Stroke 1
  try send book.join Join { second, out }
  Drawing { clone book.edit, updates }
}

-- A reader has one position for both replay and live delivery. With
-- room for just one batch ahead, even a reader that stops altogether
-- costs no growing queue and cannot hold up the other view or edits.
global paper arr LIMIT Stroke = arr LIMIT Stroke

global count int = 0

const BATCH int = 256

-- A new reader waits for a short batch before its first presentation.
-- At an exact multiple of BATCH, including zero, send an empty one.
type Reader = rec out opt wchan arr Stroke, next int, opening bool

fn ready r ref Reader -> opt wchan arr Stroke = {
  if r.opening || r.next < count then if let out = r.out then {
    r.out = Some (clone out)
    return Some out
  }
  None
}

fn end r ref Reader -> int = if r.next + BATCH < count then r.next + BATCH else count
fn batch r ref Reader -> arr Stroke = copy paper[r.next..end r]

fn sent r ref Reader, ok bool = {
  if !ok then {
    r.out = None
    return
  }
  let n = end r
  if n - r.next < BATCH then r.opening = false
  r.next = n
}

fn serve edits rchan Stroke, joins rchan Join = {
  var input = Some edits
  var a = Reader { }
  var b = Reader { }
  loop {
    let left = ready (ref a)
    let right = ready (ref b)
    select {
      recv joins request => if let j = request then {
        let reader = Reader { out = Some (clone j.out), opening = true }
        if j.second then b = reader else a = reader
      } else return
      send left (batch (ref a)) ok => sent (ref a) ok
      send right (batch (ref b)) ok => sent (ref b) ok
      recv input line => if let s = line then {
        if int s.x >= SIDE || int s.y >= SIDE || int s.x1 >= SIDE || int s.y1 >= SIDE || int s.radius > THICK || int s.ink > ERASER then {
          print "sketch: ignored invalid stroke\n"
          continue
        }
        paper[count] = s
        count = count + 1
        if count == LIMIT then input = None
      } else input = None
    }
  }
}

fn start -> Book, cell = {
  let edit, edits = channel Stroke
  let join, joins = channel Join
  let service = try spawn cell serve edits joins
  Book { edit, join }, service
}

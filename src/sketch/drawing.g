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

-- Lift follows the last segment on the same ordered stream.
type Edit = enum Line stroke Stroke | Lift

type Drawing = rec edit wchan Edit, updates rchan arr Stroke

-- Only the launcher can replace a subscription.
type Join = rec second bool, out wchan arr Stroke

type Book = rec edit wchan Edit, join wchan Join

fn open book ref Book, second bool -> Drawing = {
  let out, updates = channel arr Stroke 1
  try send book.join Join { second, out }
  Drawing { clone book.edit, updates }
}

-- A reader has one position for both replay and live delivery. With
-- room for just one batch ahead, even a reader that stops altogether
-- costs no growing queue and cannot hold up the other view or edits.
const BATCH int = 256

-- A new reader waits for a short batch before its first presentation.
-- At an exact multiple of BATCH, including zero, send an empty one.
type Reader = rec out opt wchan arr Stroke, next int, opening bool

fn ready r ref Reader, count int -> opt wchan arr Stroke = {
  if r.opening || r.next < count then if let out = r.out then {
    r.out = Some (clone out)
    return Some out
  }
  None
}

fn end r ref Reader, count int -> int = if r.next + BATCH < count then r.next + BATCH else count

fn sent r ref Reader, count int, ok bool = {
  if !ok then {
    r.out = None
    return
  }
  let n = end r count
  if n - r.next < BATCH then r.opening = false
  r.next = n
}

fn valid s Stroke -> bool = int s.x < SIDE && int s.y < SIDE && int s.x1 < SIDE && int s.y1 < SIDE && int s.radius <= THICK && int s.ink <= ERASER

-- A cross-cell send can finish when the cell accepts the message,
-- before the selected arm runs. After taking a check, poll for the
-- one outstanding rendezvous delivery before reporting saved counts.
type Control T = rec inbox opt rchan T, pending opt T

-- Save on lift. Filling the page closes input, so save that segment immediately.
-- Only the launcher can check or retry a save after input closes. The
-- callback reports whether all delivered lines are now durable.
fn serve edits rchan Edit, joins rchan Join, initial int, checks opt rchan T, read (fn int, int -> arr Stroke), append (fn Stroke), save (fn opt T -> bool) = {
  var count = initial
  var saved = count
  var control = Control { inbox = checks }
  var input = Some edits
  if count >= LIMIT then input = None
  var a = Reader { }
  var b = Reader { }
  loop {
    let left = ready (ref a) count
    let right = ready (ref b) count
    let next = select {
      recv control.inbox request => if let check = request then {
        control.pending = Some check
        select {
          recv input edit => edit
          default => None
        }
      } else {
        control.inbox = None
        continue
      }
      recv joins request => if let j = request then {
        let reader = Reader { out = Some (clone j.out), opening = true }
        if j.second then b = reader else a = reader
        continue
      } else return
      send left (read a.next (end (ref a) count)) ok => {
        sent (ref a) count ok
        continue
      }
      send right (read b.next (end (ref b) count)) ok => {
        sent (ref b) count ok
        continue
      }
      recv input request => if let edit = request then Some edit else {
        input = None
        continue
      }
    }
    if let edit = next then match edit {
      Lift => if saved != count && save None then saved = count
      Line s => if valid s then {
        append s
        count = count + 1
        if count == LIMIT then {
          input = None
          if save None then saved = count
        }
      } else print "sketch: ignored invalid stroke\n"
    }
    if let check = control.pending then {
      control.pending = None
      if save (Some check) then saved = count
    }
  }
}

-- The collaboration and display recovery fixtures own disposable sessions.
fn disposable edits rchan Edit, joins rchan Join = {
  var paper = buffer Stroke
  serve edits joins 0 (nochecks ()) { lo hi =>
    copy paper[lo..hi]
  } { s =>
    push paper s
  } { _ =>
    true
  }
}

fn start -> Book, cell = {
  let edit, edits = channel Edit
  let join, joins = channel Join
  let service = try spawn cell disposable edits joins
  Book { edit, join }, service
}

fn nochecks -> opt rchan bool = None

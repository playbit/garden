-- run: inline: 4 12 6
type Box = rec items buffer 4 int
fn copyout box Box -> buffer 4 int = box.items

fn first n int, visit (fn int) = {
  for j in 0..n {
    if j == 3 then return
    visit j
  }
}

type Pair = rec n int, ok bool
fn find tx wchan int, n int, test (fn int -> bool) -> Pair = {
  let copytx = clone tx
  drop copytx
  for i in 0..n {
    if test i then {
      if i == 0 then return Pair { 0, true }
      return Pair { i, true }
    }
  }
  Pair { n, false }
}

fn seek n int, test (fn int -> bool) -> int = {
  var i = 0
  loop {
    if i >= n then return -1
    if test i then return i
    i = i + 1
  }
}

fn finalvalue visit (fn -> int) -> int = {
  loop {
    let n = visit ()
    if n > 0 then return n
  }
  0
}

fn echo n int, callback (fn) -> int = { callback (); n }
fn enter body (fn) = { body () }
fn escape tx wchan int -> int = {
  enter {
    let h = clone tx
    first 3 { if it == 1 then return it from escape }
    drop h
  }
  -1
}

fn apply visit (fn -> int) -> int = visit ()

fn main = {
  assert (finalvalue { 5 }) == 5
  assert (seek 4 { it == 1 }) == 1
  assert (seek 4 { it == 6 }) == -1
  let tx0, rx0 = channel int
  let a = find (clone tx0) 3 { it == 0 }
  let b = find (clone tx0) 3 { it == 2 }
  let c = find (clone tx0) 3 { it == 4 }
  drop tx0
  if recv rx0 then panic "unexpected"
  assert a.ok && a.n == 0 && b.ok && b.n == 2 && !c.ok && c.n == 3
  var ignored = 0
  enter { echo 19 { ignored = ignored + 1 } }
  assert ignored == 1
  let tx, rx = channel int
  assert (escape (clone tx)) == 1
  enter {
    let h = clone tx
    first 3 { if it == 1 then return }
    if true then return
    drop h
  }
  drop tx
  if recv rx then panic "unexpected message"
  var count = 0
  first 6 {
    if it == 1 then return
    count = count + it + 1
  }
  var box = Box { }
  for i in 1..4 { push box.items i }
  var sum = 0
  for v in copyout box { sum = sum + v }
  var changed = 0
  for v in box.items {
    changed = changed + v
    if v == 1 then box.items[1] = 11 else trim box.items
  }
  assert apply { nop (); nop () } == 0
  print "inline: " count " " changed " " sum "\n"
}

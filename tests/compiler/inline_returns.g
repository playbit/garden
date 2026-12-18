-- run: inline: 4 12 6
type Box = rec items buffer 4 int
fn copyout box Box -> buffer 4 int = box.items

fn first n int, visit (fn int) = {
  for j in 0..n {
    if j == 3 then return
    visit j
  }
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

fn main = {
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
  print "inline: " count " " changed " " sum "\n"
}

-- All but one of the cell's 64 data stacks are held. A value that several
-- functions return in turn needs just that one, in every turn of a loop.
type Note = rec name str, marks slice int

fn fill n int -> buffer int = { var b = buffer int; for i in 0..8 { push b (n + i) }; b }
fn second n int -> buffer int = { let b = fill n; b }
fn third n int -> buffer int = if n % 2 == 0 then second n else { let b = second n; b }

fn hold gate rchan int, n int -> int = {
  let b = fill n
  let _ = recv gate
  assert b[7] == n + 7
  0
}

fn one n int = {
  let a = third n
  assert a[7] == n + 7
}

fn with n int, body (fn int -> int) -> int = body n

fn main = {
  let close, gate = channel int
  var all = buffer task int
  for i in 0..HELD { push all (spawn coro hold (clone gate) i) }
  yield ()
  for i in 0..20 {
    let a = third i
    assert a[7] == i + 7
  }
  for i in 0..20 { assert (third i)[7] == i + 7 }
  for i in 0..20 {
    assert (third i)[0] == i
    var b = second i
    push b 1
    if i % 3 == 0 then continue
    if i == 19 then break
    assert b.len == 9
  }
  for i in 0..20 { one i }
  for i in 0..20 {
    let r = with i { x =>
      let b = fill x
      if x % 2 == 0 then return b[0]
      b[1]
    }
    let c = fill 3
    assert r == i + i % 2 && c[0] == 3
  }
  let last = if (third 1).len == 8 then { let c = third 2; c[0] } else 0
  assert last == 2 && (third 3)[1] == 4
  print "one stack\n"
  drop close
}

-- The list has a stack too.
const HELD int = 62

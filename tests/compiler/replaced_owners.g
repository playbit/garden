-- run: 2 short, 2 short, 6 short, 10 short, closed
-- run: 2 [20 21 22 ], 2 [20 21 22 ], 8 [80 81 82 ], closed
-- run: 3 past fifteen bytes, 5 past fifteen bytes, 7 past fifteen bytes, 9 past fifteen bytes, closed
-- run: 3 [30 ], 5 [50 51 52 ], 9 [90 ], closed
-- run: 3 past fifteen bytes, 13 past fifteen bytes, 6 short, 10 short, closed
-- run: 3 [30 ], 6 [60 ], 8 [80 81 82 ], closed
-- An assignment gives a local record that holds a handle, and a string or a
-- buffer, the value of a choice, a call or a name. What the local held is
-- dropped once, after the whole new value is there.
type Port = rec n int, tx wchan int, name str
type Bag = rec n int, tx wchan int, xs buffer int
fn port tx wchan int, n int -> Port = Port { n, tx, (if n % 2 == 0 then "short" else "past fifteen bytes") }
fn bag tx wchan int, n int -> Bag = {
  var xs = buffer int
  for i in 0..n % 3 + 1 { push xs (n * 10 + i) }
  Bag { n, tx, xs }
}
fn see_port p ref Port = print p.n " " p.name ", "
fn see_bag b ref Bag = {
  print b.n " ["
  for x in b.xs { print x " " }
  print "], "
}
fn ports i int, tx wchan int = {
  var r = port (clone tx) 1
  r = if i == 0 then port (clone tx) 2 else port (clone tx) 3
  see_port (ref r)
  let last = r
  r = match i {
    0 => last
    1 => port (clone tx) 5
    _ => Port { last.n + 10, clone last.tx, last.name }
  }
  see_port (ref r)
  let kept = port (clone tx) 6
  r = if i == 1 then port (clone tx) 7 else kept
  see_port (ref r)
  let old, gone = channel int
  r = port old 8
  r = if i == 1 then port (clone tx) 9 else port tx 10
  if recv gone then panic "sent"
  see_port (ref r)
}
fn bags i int, tx wchan int = {
  var r = bag (clone tx) 1
  r = if i == 0 then bag (clone tx) 2 else bag (clone tx) 3
  see_bag (ref r)
  let last = r
  r = match i {
    0 => last
    1 => bag (clone tx) 5
    _ => bag (clone last.tx) 6
  }
  see_bag (ref r)
  let old, gone = channel int
  r = bag old 7
  let kept = bag tx 8
  r = if i == 1 then bag (clone kept.tx) 9 else kept
  if recv gone then panic "sent"
  see_bag (ref r)
}
-- The wait for a value ends when the last handle has closed.
fn main = {
  for i in 0..3 {
    let tx, rx = channel int
    ports i tx
    if recv rx then panic "sent"
    print "closed\n"
    let bx, by = channel int
    bags i bx
    if recv by then panic "sent"
    print "closed\n"
  }
}

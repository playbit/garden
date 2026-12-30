-- A buffer whose elements have handles owns them. The handles move with the
-- buffer when a function or a block gives it, also by an early return, an arm
-- chooses it or another variable is set to it. They stay when a block or a
-- choice is only read. Every handle is dropped once: a missed drop runs the
-- cell out of handles in the last three loops.

type Held = rec name str, m cap Memory

global first buffer Held = one 6
global kept buffer Held

fn held n int -> Held = {
  let h = Held { "a name past fifteen bytes", try memcreate 4096 }
  if let v = map h.m then v[0] = byte n
  h
}

fn number h ref Held -> int = if let v = map h.m then int v[0] else 99

fn digits b ref buffer Held -> int = {
  var all = 0
  for i in 0..b.len { all = all * 10 + number (ref b[i]) }
  all
}

fn one n int -> buffer Held = {
  var b = buffer Held
  push b (held n)
  b
}

fn early n int -> buffer Held = {
  var b = one n
  if n > 2 then {
    let c = one 5
    return c
  }
  push b (held 9)
  b
}

fn either n int -> buffer Held = {
  let b = one n
  let c = one (n + 1)
  if n > 2 then b else c
}

fn more n opt int -> buffer Held = {
  var b = one 5
  match n {
    Some k => {
      push b (held k)
      b
    }
    None => b
  }
}

fn with n int, body (fn int -> buffer Held) -> buffer Held = {
  let b = body n
  b
}

fn set b ref buffer Held, n int = { b = one n }

fn main = {
  passed_on ()
  chosen ()
  variables ()
  globals ()
  replaced ()
  only_read ()
  returned ()
}

fn passed_on = {
  var a = one 3
  var b = early 3
  var c = early 1
  var d = with 3 { n =>
    var x = one n
    push x (held 2)
    x
  }
  print "passed on " (digits (ref a)) " " (digits (ref b)) " " (digits (ref c)) " " (digits (ref d)) "\n"
}

fn chosen = {
  var a = either 3
  var b = either 1
  var c = more (Some 3)
  var d = more None
  let e = one 4
  let f = one 6
  var g = if a.len == 1 then e else f
  print "chosen " (digits (ref a)) " " (digits (ref b)) " " (digits (ref c)) " " (digits (ref d)) " " (digits (ref g)) "\n"
}

fn variables = {
  var a = one 4
  var b = a
  a = buffer Held
  push a (held 2)
  print "set " (digits (ref b)) " " (digits (ref a))
  var c = one 4
  var d = c
  c = one 7
  print " " (digits (ref d)) " " (digits (ref c))
  c = one 1
  push c (held 7)
  print " " (digits (ref c)) "\n"
}

fn globals = {
  let was = digits (ref first)
  first = one 5
  first = buffer Held
  push first (held 1)
  kept = one 6
  print "globals " was " " (digits (ref first)) " " (digits (ref kept)) "\n"
}

fn replaced = {
  var c = one 1
  for i in 0..3000 {
    c = one (i % 9)
    var d = one 3
    c = d
    d = one 4
    kept = one (i % 7)
    set (ref c) (i % 5)
    assert digits (ref kept) == i % 7 && digits (ref c) == i % 5 && digits (ref d) == 4
    c = d
    d = one 2
    let e = either (i % 5)
    assert e.len == 1
  }
  print "replaced " (digits (ref c)) "\n"
}

fn read n int -> int = {
  let a = one n
  let c = one 6
  var all = (if n > 2 then a else c).len + { a }.len
  all = all + (match n {
    0 => a
    _ => c
  }).len
  all = all + (if n > 2 then a else c)[0].name.len / 24 + { a }[0].name.len / 24
  assert (if n > 2 then a else c).len == 1
  if (if n > 2 then a else c).len == 1 then all = all + 1
  for _ in 0..{ a }.len { all = all + 1 }
  all + call 3 { x => (if x > 2 then a else a).len + a.len - 1 }
}

fn call n int, body (fn int -> int) -> int = body n

fn only_read = {
  var all = 3
  for i in 0..20000 { all = all + read (i % 5) }
  print "read " all "\n"
}

fn pick a buffer Held, b buffer Held, body (fn int -> int) -> buffer Held = {
  if body 1 == 1 then return a
  b
}

fn second a buffer Held, b buffer Held, body (fn int -> int) -> buffer Held = {
  let _ = body a.len
  return b
}

fn renamed a buffer Held, b buffer Held, body (fn int -> int) -> buffer Held = {
  let _ = body a.len
  let c = b
  c
}

fn nested n int, body (fn int -> int) -> buffer Held = {
  let a = one n
  let b = one (n + 1)
  let c = one (n + 1)
  if body n > 2 then return if n > 3 then a else b
  { c }
}

-- What each of these calls returns, one digit each.
fn round n int -> int = {
  let a = one 1
  let b = one 2
  var c = pick a b { it + n % 2 }
  var d = pick (one 3) (one 4) { it + n % 2 }
  var e = second (one 5) c { it }
  let f = one 6
  var g = renamed f d { it }
  var h = nested n { it }
  let i = one 7
  let j = one 8
  let k = if n % 2 == 0 then pick i j { it + 1 } else i
  var all = digits (ref e) * 1000 + digits (ref g) * 100 + digits (ref h) * 10
  if let v = map k[0].m then all = all + int v[0]
  all
}

fn returned = {
  for n in 0..5 { print (round n) " " }
  var all = 0
  for n in 0..20000 { all = all + round (n % 5) }
  print all "\n"
}

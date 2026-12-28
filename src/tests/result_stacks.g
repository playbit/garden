-- tests.result_stacks: a value a function returns lies on a stack of its
-- own, which the caller takes over (docs/stacks.md 5). A new value goes
-- through several functions on one stack. A value the function does not own
-- whole is copied once, so that changing the result changes nothing else.
-- run: result_stacks: relayed
-- run: result_stacks: lent
-- run: result_stacks: options
-- run: result_stacks: tuples
-- run: result_stacks: blocks
-- run: result_stacks: borrowed
-- run: result_stacks: assigned
-- run: result_stacks: waiting
-- run: result_stacks: ok

const TURNS int = 100

type Note = rec name str, marks slice int

global kept buffer 16 int

fn main = {
  for i in 0..8 { push kept (50 + i) }
  for i in 0..TURNS { relayed i }
  print "result_stacks: relayed\n"
  for i in 0..TURNS { lent i }
  print "result_stacks: lent\n"
  for i in 0..TURNS { options i }
  print "result_stacks: options\n"
  for i in 0..TURNS { tuples i }
  print "result_stacks: tuples\n"
  for i in 0..TURNS { blocks i }
  print "result_stacks: blocks\n"
  for i in 0..TURNS { borrowed i }
  print "result_stacks: borrowed\n"
  for i in 0..TURNS { assigned i }
  print "result_stacks: assigned\n"
  for i in 0..TURNS { waiting i }
  print "result_stacks: waiting\n"
  print "result_stacks: ok\n"
}

fn fill n int -> buffer int = {
  var b = buffer int
  for i in 0..8 { push b (n + i) }
  b
}

-- Whether xs is what fill n made.
fn is xs view int, n int -> bool = {
  if xs.len != 8 then return false
  for i in 0..8 { if xs[i] != n + i then return false }
  true
}

fn first n int -> buffer int = fill n

fn second n int -> buffer int = {
  let b = first n
  b
}

fn third n int -> buffer int = {
  if n < 0 then return fill 0
  let b = second n
  if n % 3 == 0 then return b
  if n % 3 == 1 then second n else b
}

fn relay x T -> T = x

fn note n int -> Note = {
  let b = third n
  Note { "note", b[0..8] }
}

fn renamed n int -> Note = {
  let a = note n
  a
}

fn relayed n int = {
  var a = third n
  let b = third (n + 1)
  push a 1
  assert a.len == 9 && is a[0..8] n && is b[0..b.len] (n + 1)
  assert (third n)[7] == n + 7 && (third (n + 2)).len == 8
  let c = renamed n
  assert c.marks.len == 8 && c.marks[7] == n + 7 && c.name[3] == 101 && (renamed n).marks[1] == n + 1
}

fn same b buffer int -> buffer int = b
fn either yes bool, a buffer int, b buffer int -> buffer int = if yes then a else b
fn shared -> buffer 16 int = kept

fn lent n int = {
  let a = fill n
  var b = same a
  push b 1
  var c = either (n % 2 == 0) a b
  push c 2
  var d = relay a
  push d 3
  assert is a[0..a.len] n && b.len == 9 && b[8] == 1 && d.len == 9 && d[8] == 3
  assert c[c.len - 1] == 2 && c.len == 9 + n % 2
  var g = shared ()
  push g 4
  assert kept.len == 8 && g.len == 9 && is kept[0..8] 50
}

fn maybe n int -> opt buffer int = if n % 2 == 0 then Some (third n) else None
fn passed o opt buffer int -> opt buffer int = o

fn inside o opt buffer int -> buffer int = {
  if let b = o then return b
  fill 7
}

fn narrowed o opt buffer int -> buffer int = if o then o else fill 7

fn options n int = {
  let a = maybe n
  let d = narrowed a
  assert is d (if n % 2 == 0 then n else 7)
  let b = passed a
  var c = inside a
  push c 1
  if let x = a then assert n % 2 == 0 && is x[0..x.len] n else assert n % 2 == 1
  if let x = b then assert n % 2 == 0 && is x[0..x.len] n else assert n % 2 == 1
  assert is c[0..8] (if n % 2 == 0 then n else 7)
}

fn twice n int -> buffer int, buffer int = {
  let b = fill n
  b, b
}

fn some n int -> opt buffer int, buffer int, int = {
  let b = fill n
  if n % 2 == 0 then return None, b, n
  Some b, b, n
}

fn through n int -> opt buffer int, buffer int, int = {
  let a, b, k = some n
  a, b, k
}

fn tuples n int = {
  var a, b = twice n
  push a 1
  push b 2
  push b 3
  assert a.len == 9 && b.len == 10 && is a[0..8] n && is b[0..8] n && a[8] == 1 && b[8] == 2
  var d, e, k = through n
  push e 4
  assert k == n && e.len == 9 && is e[0..8] n
  if let x = d then assert n % 2 == 1 && is x[0..x.len] n else assert n % 2 == 0
  d = Some (fill 3)
  if let x = d then assert is x[0..x.len] 3 && is e[0..8] n else panic "lost"
}

fn with n int, body (fn int -> buffer int) -> buffer int = {
  let own = fill 9
  let b = body n
  assert is own[0..own.len] 9
  b
}

fn blocks n int = {
  let a = fill n
  var b = with n { _ => a }
  push b 1
  let c = with n { x =>
    let y = third (x + 1)
    y
  }
  assert is a[0..a.len] n && b.len == 9 && is b[0..8] n && is c[0..c.len] (n + 1)
  var d = with n { x =>
    if x % 3 == 0 then return a
    let y = third (x + 1)
    if x % 3 == 1 then return y
    fill (x + 2)
  }
  push d 1
  let e = fill 5
  assert is a n && is d[0..8] (n + n % 3) && is e 5
  let f = with n { x =>
    for i in 0..3 {
      let y = third (x + i)
      if i == x % 4 then return y
    }
    fill (x + 3)
  }
  assert is f (n + n % 4) && is e 5
  both n (pass n { x =>
    let y = third (x + 1)
    if x % 2 == 0 then return y
    fill (x + 1)
  }) (fill 6)
}

fn pass n int, body (fn int -> buffer int) -> buffer int = body n
fn both n int, a buffer int, b buffer int = { assert is a (n + 1) && is b 6 }

fn word n int -> arr byte = {
  let digits = "0123456789"
  copy digits[n % 10..digits.len]
}

fn each xs view int, body (fn int) = {
  let own = fill 5
  for x in xs { body x }
  assert is own 5
}

fn each_byte xs str, body (fn int) = {
  let own = fill 5
  for x in xs { body (int x) }
  assert is own 5
}

-- A function with a block can borrow a value that nothing else holds.
fn borrowed n int = {
  var all = 0
  each (third n) { x =>
    let b = fill x
    all = all + b[0]
  }
  assert all == 8 * n + 28
  each_byte (word n) { x =>
    let b = fill 900
    all = x + b[0]
  }
  assert all == 957
}

fn assigned n int = {
  var a = fill n
  a = same a
  a = relay a
  assert is a[0..a.len] n
  for i in 0..4 {
    a = third (n + i)
    a = either (i % 2 == 0) a a
  }
  assert is a[0..a.len] (n + 3)
  var o = maybe 0
  o = passed o
  if let x = o then assert is x[0..x.len] 0 else panic "lost"
  o = maybe 1
  if let _ = o then panic "kept"
}

fn slow n int -> buffer int = {
  let b = third n
  yield ()
  b
}

fn echo b buffer int -> buffer int = {
  yield ()
  b
}

fn slow_note n int -> Note = {
  let a = note n
  yield ()
  a
}

fn slow_pair n int -> buffer int, int = {
  yield ()
  third n, n
}

fn choose yes bool, x opt T -> opt T = if yes then x else None

-- The first result has no buffer and names no stack. The variable has one
-- all the same when the second one arrives.
fn absent n int = {
  let t = spawn coro slow_pair n
  let u = spawn coro slow_pair (n + 1)
  var a = choose false (await t)
  let spare = fill 90
  a = choose true (await u)
  let b, m = try a
  assert m == n + 1 && is b[0..b.len] m && is spare[0..spare.len] 90
}

fn waiting n int = {
  absent n
  let a = slow n
  var b = echo a
  push b 1
  let t = spawn coro slow_note n
  let c = try await t
  assert is a[0..a.len] n && b.len == 9 && is b[0..8] n && c.marks.len == 8 && c.marks[7] == n + 7
}

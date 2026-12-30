-- The cases of tests.result_stacks that the checked exporter cannot describe.
fn main = {
  for i in 0..100 {
    early i
    borrowed i
    narrowed i
    optional i
    awaited i
    picked i
    replaced i
  }
  print "source stacks\n"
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

fn third n int -> buffer int = {
  let b = fill n
  if n % 2 == 0 then return b
  fill n
}

-- A call to with is expanded in place. What it borrows lasts through the
-- call, and what its block returns early has an owner.
fn with n int, body (fn int -> buffer int) -> buffer int = {
  let own = fill 9
  let b = body n
  assert is own 9
  b
}

fn early n int = {
  let a = fill n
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

-- An expanded function can itself return early.
fn pick n int, f (fn int -> bool) -> buffer int = {
  if f n then return fill n
  third (n + 1)
}

fn picked n int = {
  let a = pick n { it % 2 == 0 }
  let b = fill 7
  assert is a (n + n % 2) && is b 7
}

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

fn chosen o opt buffer int -> buffer int = if o then o else fill 7

fn narrowed n int = {
  let o = if n % 2 == 0 then Some (third n) else None
  let a = chosen o
  assert is a (if n % 2 == 0 then n else 7)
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

-- A tuple with an option of a buffer.
fn optional n int = {
  var d, e, k = through n
  push e 4
  assert k == n && e.len == 9 && is e[0..8] n
  if let x = d then assert n % 2 == 1 && is x[0..x.len] n else assert n % 2 == 0
  d = Some (fill 3)
  if let x = d then assert is x[0..x.len] 3 && is e[0..8] n else panic "lost"
}

fn row n int -> arr int = {
  let b = fill n
  copy b[0..8]
}

fn pair n int -> int, arr int = n, row n

fn trio n int -> buffer int, int, arr int = fill n, n, row (n + 1)

-- Takes and gives back as many stacks as an awaited trio and pair hold.
fn both_rows n int -> int = {
  let a = row n
  let b = row 0
  let c = row 0
  let d = row 0
  a[0] + b[0] + c[0] + d[0]
}

-- Each result of an await of several has homes of its own, and so has each
-- part of the let, a tuple included. The later values take new ones.
fn awaited n int = {
  let i = spawn coro trio n
  let j = spawn coro pair (n + 2)
  let k = spawn coro row (n + 3)
  let a, b, c = await i, j, k
  let d = row 90
  var e = fill 91
  let g = both_rows 93
  let h = both_rows 95
  let p, q, r = try a
  let _, s = try b
  push e 1
  let f = row 92
  assert is p n && q == n && is r (n + 1) && is s (n + 2) && is (try c) (n + 3)
  assert is d 90 && is e[0..8] 91 && is f 92 && g + h == 188
}

fn ported n int -> rchan int, arr int = {
  let tx, rx = channel int 1
  let _ = send tx n
  rx, row n
}

fn put p ref T, v T = { p = v }

-- A replaced tuple keeps its places, also one that owns a handle.
fn replaced n int = {
  let i = spawn coro ported n
  let j = spawn coro ported (n + 1)
  let k = spawn coro ported (n + 2)
  var a = await i
  var b = await j
  a = await k
  let l = spawn coro ported (n + 3)
  put (ref b) (await l)
  let c = both_rows 90
  let d = row 91
  let p, x = try a
  let q, y = try b
  assert try recv p == n + 2 && is x (n + 2) && try recv q == n + 3 && is y (n + 3)
  assert c == 90 && is d 91
}

-- The cases of tests.result_stacks that the checked exporter cannot describe.
fn main = {
  for i in 0..100 {
    early i
    borrowed i
    narrowed i
    optional i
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

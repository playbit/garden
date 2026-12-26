-- s at the left of a column w bytes wide. A longer s is cut.
fn left s str, w int -> arr byte = {
  var out = buffer byte
  for i in 0..w { push out (if i < s.len then s[i] else 32) }
  copy out[0..out.len]
}

-- s in the middle of a column w bytes wide. A longer s is cut.
fn middle s str, w int -> arr byte = {
  var out = buffer byte
  let n = if s.len < w then s.len else w
  let first = (w - n) / 2
  for i in 0..w { push out (if i >= first && i < first + n then s[i - first] else 32) }
  copy out[0..out.len]
}

-- Cents as dollars, two digits after the point, at the right of a column w bytes wide.
fn dollars cents int, w int -> arr byte = {
  var digits = buffer byte
  var n = if cents < 0 then -cents else cents
  var k = 0
  while n > 0 || k < 3 {
    if k == 2 then push digits 46
    push digits (byte (48 + n % 10))
    n = n / 10
    k = k + 1
  }
  if cents < 0 then push digits 45
  var out = buffer byte
  for _ in 0..w - digits.len { push out 32 }
  for i in 0..digits.len { push out digits[digits.len - 1 - i] }
  copy out[0..out.len]
}

-- A line of the ledger.
fn line name str, cents int -> arr byte = copy name

-- How many words s has.
fn words s str -> int = 0

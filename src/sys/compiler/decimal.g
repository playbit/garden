-- Constant identities use the bits of the binary64 result, even
-- for an f32 declaration. Round the exact decimal ratio just once.
fn bits value float -> u64 = {
  var bytes = arr 8 byte
  store bytes 0 value
  load u64 bytes 0
}

-- A binary64 midpoint has at most 768 significant decimal digits.
-- Beyond that, only whether a nonzero digit follows can affect a tie.
-- The smallest relevant place is -324, so the denominator is at
-- most 10^1091. The shifted numerator and denominator, including
-- one doubling for rounding, fit in 115 32-bit words.
type Natural = rec words arr 115 u32, count int

fn multiply n ref Natural, factor u64, carry_in u64 = {
  var carry = carry_in
  for i in 0..n.count {
    let v = u64 n.words[i] * factor + carry
    n.words[i] = u32 (v & 0xffffffff)
    carry = v >> 32
  }
  if carry != 0 then {
    n.words[n.count] = u32 carry
    n.count = n.count + 1
  }
}

fn width n ref Natural -> int = {
  var top = n.words[n.count - 1]
  var size = (n.count - 1) * 32
  while top != 0 {
    top = top >> 1
    size = size + 1
  }
  size
}

fn shift n ref Natural, amount int = {
  var left = amount
  while left >= 32 {
    multiply n 0x100000000 0
    left = left - 32
  }
  if left != 0 then multiply n (u64 1 << u64 left) 0
}

fn compare a ref Natural, b ref Natural -> int = {
  if a.count != b.count then return a.count - b.count
  var i = a.count
  while i != 0 {
    i = i - 1
    if a.words[i] != b.words[i] then return int a.words[i] - int b.words[i]
  }
  0
}

fn subtract a ref Natural, b ref Natural = {
  var borrow = u64 0
  for i in 0..a.count {
    let x = u64 a.words[i] + 0x100000000 - borrow
    let delta = if i < b.count then x - u64 b.words[i] else x
    a.words[i] = u32 (delta & 0xffffffff)
    borrow = 1 - (delta >> 32)
  }
  while a.count > 0 && a.words[a.count - 1] == 0 { a.count = a.count - 1 }
}

-- Normalize a/b to [1,2), stopping early for subnormals.
-- Adding the leading one completes the biased exponent. Carrying out
-- of the significand also handles rounding up to infinity.
-- Source literals round at the expression width. Reading binary64
-- and then narrowing can lose the deciding bit just past a midpoint.
fn read text str, single bool -> u64 = {
  let minimum = if single then -126 else -1022
  let precision = if single then 24 else 53
  let infinity = if single then u64 0x7f800000 else u64 0x7ff0000000000000
  var a = Natural { }
  var places = 0
  var digits = 0
  var fraction = false
  var sticky = false
  for c in text {
    if c == 46 then {
      fraction = true
      continue
    }
    if fraction then places = places - 1
    if digits == 0 && c == 48 then continue
    if digits < 768 then {
      multiply a 10 (u64 c - 48)
      digits = digits + 1
    } else {
      places = places + 1
      if c != 48 then sticky = true
    }
  }
  if digits == 0 || digits + places < -323 then return 0
  if digits + places > 309 then return infinity
  var b = Natural { }
  multiply b 1 1
  while places < 0 {
    multiply b 10 0
    places = places + 1
  }
  while places > 0 {
    multiply a 10 0
    places = places - 1
  }
  var power = width a - width b
  if power < minimum then power = minimum
  if power < 0 then shift a (-power) else shift b power
  if power > minimum && compare a b < 0 then {
    multiply a 2 0
    power = power - 1
  }
  if power > 1 - minimum then return infinity
  var mantissa = u64 0
  for _ in 0..precision {
    mantissa = mantissa << 1
    if compare a b >= 0 then {
      subtract a b
      mantissa = mantissa + 1
    }
    multiply a 2 0
  }
  let half = compare a b
  if half > 0 || half == 0 && (sticky || mantissa & 1 != 0) then mantissa = mantissa + 1
  (u64 (power - minimum) << u64 (precision - 1)) + mantissa
}

fn value word u64 -> float = {
  var bytes = arr 8 byte
  store bytes 0 word
  load float bytes 0
}

-- Subtract a power-of-two multiple of the divisor at each step.
-- The subtraction is exact and the quotient need never fit an int.
-- The caller has already diagnosed a zero divisor.
fn remainder x float, y float -> float = {
  let sign = bits x & 0x8000000000000000
  let ax = bits x & 0x7fffffffffffffff
  let ay = bits y & 0x7fffffffffffffff
  if ax > 0x7ff0000000000000 then return x
  if ay > 0x7ff0000000000000 then return y
  if ax == 0x7ff0000000000000 then return value 0x7ff8000000000000
  if ax < ay then return x
  var left = value ax
  var step = value ay
  while step + step <= left { step = step + step }
  loop {
    if left >= step then left = left - step
    if bits step == ay then break
    step = step * 0.5
  }
  value (bits left | sign)
}

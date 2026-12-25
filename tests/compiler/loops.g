fn paint dst view byte, ink byte = {
  for i in 0..dst.len { dst[i] = ink }
}

fn stripe dst view byte = {
  for i in 1..dst.len { dst[i] = 93 }
}

fn first_difference a str, b str -> int = {
  for i in 0..a.len { if a[i] != b[i] then return i }
  -1
}

fn main = {
  var a = arr 36 byte
  var b = arr 36 byte
  for n in 0..35 {
    paint a 17
    paint b 17
    paint a[1..n + 1] 42
    stripe a[1..n + 1]
    for i in 1..n + 1 { b[i] = if i == 1 then 42 else 93 }
    assert first_difference a b == -1
    b[n] = 0
    assert first_difference a b == n
  }
}

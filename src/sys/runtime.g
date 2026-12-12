-- The editable shared page. Source lends each input for exactly the
-- byte count of the C call. The two sides of a copy have equal length.
fn memcmp x str, y str -> int = {
  for i in 0..x.len { if x[i] != y[i] then return if x[i] < y[i] then -1 else 1 }
  0
}

fn memcpy dst view byte, src str = { for i in 0..dst.len { dst[i] = src[i] } }
fn memset dst view byte, value byte = { for i in 0..dst.len { dst[i] = value } }

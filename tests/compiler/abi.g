type Pair = rec x int, y int

fn main = {
  write "hello\n"
  exit 0
}

fn mixed a int, b int, pair Pair, c int, d int, e int, f int, g int, tag i32, byteval byte -> int = {
  let left = a + pair.x
  let right = b + pair.y
  let r = foreign a b pair c d e f g tag byteval
  let other = foreign a b pair c d e f g tag byteval
  r + other + left + right + a + b + pair.x + pair.y + c + d + e + f + g + int tag + int byteval
}

-- The host explicitly substitutes this one body for an ABI test.
fn foreign a int, b int, pair Pair, c int, d int, e int, f int, g int, tag i32, byteval byte -> int = a + b + pair.x + pair.y + c + d + e + f + g + int tag + int byteval

fn sum a int, b int -> int = a + b
fn discard a int, b int = {
  let _ = a + b
}

fn rotate a int, b int, n int -> int = {
  var x = a
  var y = b
  for _ in 0..n {
    let temp = x
    x = y
    y = temp
  }
  x
}

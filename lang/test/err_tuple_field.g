-- expect: E026 main:1 Stacks Box (int, buffer int) has a tuple with a variable-size field
-- expect: E026 main:3 Stacks Kept (int, buffer int) has a tuple with a variable-size field
type Box T = rec n int, v T
type Kept T = enum Gone | Held value T

fn pair n int -> int, buffer int = {
  var xs = buffer int
  push xs n
  n, xs
}

fn box value T -> Box T = Box { n = 1, v = value }
fn keep value T -> Kept T = Held { value = value }

fn main = {
  let b = box (pair 1)
  let _, xs = b.v
  match keep (pair 2) {
    Held v => {
      let n, _ = v
      print xs[0] n
    }
    Gone => { }
  }
}

-- expect: E026 boxed:1 Stacks Box (int, buffer int) has a tuple with a variable-size field
-- expect: E026 two:1 Stacks Two (int, buffer int) has a tuple with a variable-size field
-- expect: E026 kept:1 Stacks Kept (int, buffer int) has a tuple with a variable-size field
type Box T = rec n int, v T
type Two T = rec a T, b T
type Kept T = enum Gone | Held value T

fn pair n int -> int, buffer int = {
  var xs = buffer int
  push xs n
  n, xs
}

fn box value T -> Box T = Box { n = 1, v = value }
fn both a T, b T -> Two T = Two { a, b }
fn keep value T -> Kept T = Held { value = value }

fn boxed = {
  let b = box (pair 1)
  let _, xs = b.v
  print xs[0]
}

fn two = {
  let t = both (pair 1) (pair 2)
  let _, xs = t.b
  print xs[0]
}

fn kept = {
  match keep (pair 1) {
    Held v => {
      let n, _ = v
      print n
    }
    Gone => { }
  }
}

fn main = {
  boxed ()
  two ()
  kept ()
}

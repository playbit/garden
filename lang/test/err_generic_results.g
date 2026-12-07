-- expect: E008 many:1 Type expected int, int, got int, int, int
-- expect: E008 returned:1 Type expected int, T, got int, int, int
-- expect: E008 few:1 Type expected int, T, got int
-- expect: E008 last:1 Type expected int, int, int, got int, int, int, int
-- A block gives as many values as its fn type has results (lang.md 2), also
-- where the last result is a type variable: one value too many is refused
-- as one too few is, at the block's end and at a return in it. exact is the
-- control: the declared count, with the variable bound by the last value.
fn two body (fn int -> int, T) -> T = {
  let _, b = body 1
  b
}
fn three body (fn int -> int, T, U) -> T = {
  let _, b, _ = body 1
  b
}
fn exact -> int = two { it, 2 }
fn many -> int = two { it, 2, 3 }
fn returned -> int = two {
  if it > 0 then { return it, 2, 3 }
  it, 2
}
fn few -> int = two { it }
fn last -> int = three { it, 2, 3, 4 }

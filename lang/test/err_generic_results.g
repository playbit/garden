-- expect: E008 many:1 Type expected int, int, got int, int, int
-- expect: E008 returned:1 Type expected int, T, got int, int, int
-- expect: E008 few:1 Type expected int, T, got int
-- expect: E008 last:1 Type expected int, int, int, got int, int, int, int
-- expect: E008 tail_many:1 Type expected int, opt int, opt int, got int, int, int, int
-- expect: E008 tail_few:1 Type expected int, opt int, opt int, got int, int
-- expect: E008 tail_other:1 Type expected int, opt int, opt int, got int, int, bool
-- expect: E008 params:1 Type expected opt (fn int), got opt (fn int, int)
-- expect: E008 results:1 Type expected opt (fn int), got opt (fn int -> int)
-- expect: E008 noparams:1 Type expected opt (fn -> T), got opt (fn int -> int)
-- A block gives as many values as its fn type has results (lang.md 2), also
-- where the last result is a type variable: one value too many is refused
-- as one too few is, at the block's end and at a return in it. exact is the
-- control: the declared count, with the variable bound by the last value.
-- The results after the last variable are counted and typed the same way:
-- tail_exact is the control, its ints given as opt int.
-- A fn type's parameters and results are lists too, and end the same way
-- where the fn type is a part of an argument's type.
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
fn tail body (fn int -> T, opt int, opt int) -> T = {
  let a, _, _ = body 1
  a
}
fn tail_exact -> int = tail { it, 2, 3 }
fn tail_many -> int = tail { it, 2, 3, 4 }
fn tail_few -> int = tail { it, 2 }
fn tail_other -> int = tail { it, 2, true }
fn taken g opt (fn T) -> int = 1
fn given g opt (fn -> T) -> int = 1
fn pair -> opt (fn int, int) = None
fn mapped -> opt (fn int -> int) = None
fn same -> opt (fn int) = None
fn fits -> int = taken (same ())
fn params -> int = taken (pair ())
fn results -> int = taken (mapped ())
fn noparams -> int = given (mapped ())

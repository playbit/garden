-- wide.f's text with a unit of another type: another code, since the
-- unit's type is what the arithmetic is done in.

const b byte = 1

fn f -> int = {
  let a = 100b
  int (a + a)
}

-- A box and the functions that take one, which app calls.

type Box = rec w int, h int, gap int

fn area b Box -> int = b.w * b.h + b.gap

fn boxed b Box, body (fn) -> int = {
  body ()
  area b
}

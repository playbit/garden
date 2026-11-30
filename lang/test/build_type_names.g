-- expect: ok
-- run: parts 7 1 2 3 true 4
-- run: words 5 6 7 8
-- run: long 1 8 9 2 9 11
-- run: deep 1 1 0
-- Types whose names in the emitted C were one (lang/emit.c tname): the
-- results A_B and C, and A and B_C, joined by the "_" an upper word may
-- hold, as it may what a constructor's word looks like; nine results that
-- differ in the last, and arrays 52 deep that differ in their element,
-- both past the bytes a name was cut to. None of these pairs compiled, and
-- the pointer to the buffer's name was written past the compiler's own.
type A = rec x int
type A_B = rec y byte
type B_C = rec z bool, w int
type C = rec v byte, u int
type A_opt_B = rec s int
type Abcdefghijklmnopqrstuvwxyz012340 = rec x0 int
type Abcdefghijklmnopqrstuvwxyz012341 = rec x1 int
type Abcdefghijklmnopqrstuvwxyz012342 = rec x2 int
type Abcdefghijklmnopqrstuvwxyz012343 = rec x3 int
type Abcdefghijklmnopqrstuvwxyz012344 = rec x4 int
type Abcdefghijklmnopqrstuvwxyz012345 = rec x5 int
type Abcdefghijklmnopqrstuvwxyz012346 = rec x6 int
type Abcdefghijklmnopqrstuvwxyz012347 = rec x7 int
type Abcdefghijklmnopqrstuvwxyz012348 = rec x8 int
type Abcdefghijklmnopqrstuvwxyz012349 = rec x9 int
global ints arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 int
global bytes arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 byte
fn one n int -> A_B, C = A_B { 7 }, C { 1, n }
fn two n int -> A, B_C = A { n }, B_C { true, n + 1 }
fn three n int -> A_opt_B, C = A_opt_B { n }, C { 6, 0 }
fn four n int -> A, opt B_C = A { n }, B_C { false, 8 }
fn eight n int -> Abcdefghijklmnopqrstuvwxyz012340, Abcdefghijklmnopqrstuvwxyz012341, Abcdefghijklmnopqrstuvwxyz012342,
  Abcdefghijklmnopqrstuvwxyz012343, Abcdefghijklmnopqrstuvwxyz012344, Abcdefghijklmnopqrstuvwxyz012345,
  Abcdefghijklmnopqrstuvwxyz012346, Abcdefghijklmnopqrstuvwxyz012347, Abcdefghijklmnopqrstuvwxyz012348 =
  Abcdefghijklmnopqrstuvwxyz012340 { n + 0 }, Abcdefghijklmnopqrstuvwxyz012341 { n + 1 },
  Abcdefghijklmnopqrstuvwxyz012342 { n + 2 }, Abcdefghijklmnopqrstuvwxyz012343 { n + 3 },
  Abcdefghijklmnopqrstuvwxyz012344 { n + 4 }, Abcdefghijklmnopqrstuvwxyz012345 { n + 5 },
  Abcdefghijklmnopqrstuvwxyz012346 { n + 6 }, Abcdefghijklmnopqrstuvwxyz012347 { n + 7 },
  Abcdefghijklmnopqrstuvwxyz012348 { n + 8 }
fn nine n int -> Abcdefghijklmnopqrstuvwxyz012340, Abcdefghijklmnopqrstuvwxyz012341, Abcdefghijklmnopqrstuvwxyz012342,
  Abcdefghijklmnopqrstuvwxyz012343, Abcdefghijklmnopqrstuvwxyz012344, Abcdefghijklmnopqrstuvwxyz012345,
  Abcdefghijklmnopqrstuvwxyz012346, Abcdefghijklmnopqrstuvwxyz012347, Abcdefghijklmnopqrstuvwxyz012349 =
  Abcdefghijklmnopqrstuvwxyz012340 { n + 0 }, Abcdefghijklmnopqrstuvwxyz012341 { n + 1 },
  Abcdefghijklmnopqrstuvwxyz012342 { n + 2 }, Abcdefghijklmnopqrstuvwxyz012343 { n + 3 },
  Abcdefghijklmnopqrstuvwxyz012344 { n + 4 }, Abcdefghijklmnopqrstuvwxyz012345 { n + 5 },
  Abcdefghijklmnopqrstuvwxyz012346 { n + 6 }, Abcdefghijklmnopqrstuvwxyz012347 { n + 7 },
  Abcdefghijklmnopqrstuvwxyz012349 { n + 9 }
fn main = {
  let a, b = one 2
  let c, d = two 3
  print "parts " a.y " " b.v " " b.u " " c.x " " d.z " " d.w "\n"
  let e, f = three 5
  let g, h = four 7
  let i = try h
  print "words " e.s " " f.v " " g.x " " i.w "\n"
  let a0, a1, a2, a3, a4, a5, a6, a7, a8 = eight 1
  let b0, b1, b2, b3, b4, b5, b6, b7, b9 = nine 2
  print "long " a0.x0 " " a7.x7 " " a8.x8 " " b0.x0 " " b7.x7 " " b9.x9 "\n"
  let deep = buffer arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 arr 1 int
  print "deep " ints.len " " bytes.len " " deep.len "\n"
  exit 0
}

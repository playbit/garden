-- expect: E024 main:1 NotFlat M holds view byte
-- A refused message names the first reference in it. The walk to it takes
-- each type once, however often the types before it use one another.
type T0 = rec n byte
type T1 = rec a T0, b T0
type T2 = rec a T1, b T1
type T3 = rec a T2, b T2
type T4 = rec a T3, b T3
type T5 = rec a T4, b T4
type T6 = rec a T5, b T5
type T7 = rec a T6, b T6
type T8 = rec a T7, b T7
type T9 = rec a T8, b T8
type T10 = rec a T9, b T9
type T11 = rec a T10, b T10
type T12 = rec a T11, b T11
type T13 = rec a T12, b T12
type T14 = rec a T13, b T13
type T15 = rec a T14, b T14
type T16 = rec a T15, b T15
type T17 = rec a T16, b T16
type T18 = rec a T17, b T17
type T19 = rec a T18, b T18
type T20 = rec a T19, b T19
type T21 = rec a T20, b T20
type T22 = rec a T21, b T21
type T23 = rec a T22, b T22
type T24 = rec a T23, b T23
type T25 = rec a T24, b T24
type T26 = rec a T25, b T25
type T27 = rec a T26, b T26
type T28 = rec a T27, b T27
type T29 = rec a T28, b T28
type T30 = rec a T29, b T29
type T31 = rec a T30, b T30
type M = rec x T31, v view byte
fn main = {
  let w, r = channel M 1
  drop w
  drop r
}

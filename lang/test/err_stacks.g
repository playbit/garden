-- expect: E026 ?:0 Stacks 65 globals on stacks, the limit is 64
-- Globals hold their data stacks for the life of the cell, so more than the
-- 64 a cell has can never run (lang.md 3, "Fixed limits"). Other values claim
-- theirs as the program runs: src/tests/live_full.g.
global g0 buffer int
global g1 buffer int
global g2 buffer int
global g3 buffer int
global g4 buffer int
global g5 buffer int
global g6 buffer int
global g7 buffer int
global g8 buffer int
global g9 buffer int
global g10 buffer int
global g11 buffer int
global g12 buffer int
global g13 buffer int
global g14 buffer int
global g15 buffer int
global g16 buffer int
global g17 buffer int
global g18 buffer int
global g19 buffer int
global g20 buffer int
global g21 buffer int
global g22 buffer int
global g23 buffer int
global g24 buffer int
global g25 buffer int
global g26 buffer int
global g27 buffer int
global g28 buffer int
global g29 buffer int
global g30 buffer int
global g31 buffer int
global g32 buffer int
global g33 buffer int
global g34 buffer int
global g35 buffer int
global g36 buffer int
global g37 buffer int
global g38 buffer int
global g39 buffer int
global g40 buffer int
global g41 buffer int
global g42 buffer int
global g43 buffer int
global g44 buffer int
global g45 buffer int
global g46 buffer int
global g47 buffer int
global g48 buffer int
global g49 buffer int
global g50 buffer int
global g51 buffer int
global g52 buffer int
global g53 buffer int
global g54 buffer int
global g55 buffer int
global g56 buffer int
global g57 buffer int
global g58 buffer int
global g59 buffer int
global g60 buffer int
global g61 buffer int
global g62 buffer int
global g63 buffer int
global g64 buffer int
fn main = {
  push g0 0
  push g1 1
  push g2 2
  push g3 3
  push g4 4
  push g5 5
  push g6 6
  push g7 7
  push g8 8
  push g9 9
  push g10 10
  push g11 11
  push g12 12
  push g13 13
  push g14 14
  push g15 15
  push g16 16
  push g17 17
  push g18 18
  push g19 19
  push g20 20
  push g21 21
  push g22 22
  push g23 23
  push g24 24
  push g25 25
  push g26 26
  push g27 27
  push g28 28
  push g29 29
  push g30 30
  push g31 31
  push g32 32
  push g33 33
  push g34 34
  push g35 35
  push g36 36
  push g37 37
  push g38 38
  push g39 39
  push g40 40
  push g41 41
  push g42 42
  push g43 43
  push g44 44
  push g45 45
  push g46 46
  push g47 47
  push g48 48
  push g49 49
  push g50 50
  push g51 51
  push g52 52
  push g53 53
  push g54 54
  push g55 55
  push g56 56
  push g57 57
  push g58 58
  push g59 59
  push g60 60
  push g61 61
  push g62 62
  push g63 63
  push g64 64
  exit 0
}

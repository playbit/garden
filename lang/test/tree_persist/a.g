-- A program whose roots are kept under their names relative to its
-- namespace, a, and under their full names outside it (lang.md 3, "Its
-- name"): a.n is n, a.sub.k is sub.k, lib.k is lib.k, and a.lib.k is
-- lib.k too, which is refused.

persist n int

fn main = {
  n = n + sub.k + lib.k + @lib.k
  commit n sub.k lib.k @lib.k
}

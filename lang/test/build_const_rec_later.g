-- expect: ok
-- build: E036 main:1 Prog CARD: a constant of a record, which no program reads yet
-- What check accepts and build refuses until a program needs it (lang.md
-- 5): a constant of a rec read in a program. The app index is what reads
-- one (docs/source.md 11).
type Card = rec name buffer 8 byte, n int;
const CARD Card = Card { name = "abc", n = 1 };
fn main = { let c = CARD; exit c.n; };

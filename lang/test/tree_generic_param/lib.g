-- A generic type's parameter is its letter in the type's fields, whatever
-- definition has the name: a reference to that definition keeps its
-- namespace there, in the short form too (docs/lang.md 2, "Definitions").

type Box T = rec v T, w lib.T
type T = rec x int

fn take b Box int -> int = b.w.x + b.v

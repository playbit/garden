-- expect: ok
-- build: E024 main:0 NotFlat Request holds view byte
-- What a program's entry argument may hold is checked with the program
-- (lang.md 4, "Cells"): no view of the starter's memory.
type Request = rec bytes view byte
fn main r Request = print r.bytes.len "\n"

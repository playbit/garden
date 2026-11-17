-- expect: E024 p:1 NotFlat View holds view byte
-- expect: E025 l:2 Schema wchan int holds a handle, which bytes cannot carry
-- expect: E026 m:2 Stacks store takes a fixed-size value, got arr byte
-- What bytes carry (lang.md 3, "Messages are flat"): encode and store take
-- a flat value, with no reference and no handle, which is a right rather
-- than bytes; store takes a fixed-size one.
type View = rec v view byte;
fn p v View = { let b = encode v; };
fn l = { let tx, rx = channel int; let b = encode tx; };
fn m b view byte = { let s = copy "abc"; store b 0 s; };

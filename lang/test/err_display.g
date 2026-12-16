-- expect: E008 notcap:1 Type expected cap Display, got int
-- expect: E005 notype:1 UnknownType "d" is not a type
-- expect: E009 notype:1 Arity std.display.info takes a type and a capability
-- expect: E008 memory:1 Type expected cap Display, got cap Memory
-- expect: E008 input:1 Type expected cap Display, got cap Input
-- expect: E008 started:1 Type spawn coro starts a function of the program
-- What the Display's builtins refuse (lang.md 2, "The ABI, generated"):
-- a number for the Display, a std.display.info without its type, and a Memory
-- capability or the Input where the Display goes.
type Mode = rec w u32, h u32
fn notcap -> opt Mode = std.display.info Mode 3
fn notype d cap Display -> opt Mode = std.display.info d
fn memory m cap Memory -> opt view byte = std.display.map m 0
fn input i cap Input -> opt view byte = std.display.map i 0
fn started d cap Display = { let _ = spawn coro std.display.present d 0 }

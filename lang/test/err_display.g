-- expect: E008 notcap:1 Type expected cap Display, got int
-- expect: E005 notype:1 UnknownType "d" is not a type
-- expect: E009 notype:1 Arity displayinfo takes a type and the Display
-- expect: E008 memory:1 Type expected cap Display, got cap Memory
-- expect: E008 input:1 Type expected cap Display, got cap Input
-- What the Display's builtins refuse (lang.md 2, "The ABI, generated"):
-- a number for the Display, a displayinfo without its type, and a Memory
-- capability or the Input where the Display goes.
type Mode = rec w u32, h u32;
fn notcap -> opt Mode = displayinfo Mode 3;
fn notype d cap Display -> opt Mode = displayinfo d;
fn memory m cap Memory -> opt view byte = displaymap m 0;
fn input i cap Input -> opt view byte = displaymap i 0;

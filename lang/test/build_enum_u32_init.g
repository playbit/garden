-- expect: ok
-- run: current:1 global later used before initialization
-- run: (a fault record)
type Shape = enum u32 Circle#100 | Rect#0x200
type Example = rec shape Shape
global early Shape = current ()
global later Example = Example { Rect }
fn current -> Shape = later.shape
fn main = { print (u32 early) "\n"; exit 0 }

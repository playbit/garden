-- expect: E009 mode:0 Missing Mode has no zero value
-- expect: E008 equal:1 Type == on Mode
type Mode = enum#u32 Live#5 | Empty#0 state State
type State = enum#u32 Ready#1
global mode Mode
fn equal x Mode, y Mode -> bool = x == y

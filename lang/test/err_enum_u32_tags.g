-- expect: E008 Collision:0 Type duplicate enum tag 512
-- expect: E009 empty:0 Missing Entry has no zero value
-- expect: E009 omitted:1 Arity Entry needs field shape: Shape has no zero value
-- expect: E008 fromint:1 Type expected Shape, got int
-- expect: E008 compare:1 Type expected Shape, got Other
type Collision = enum#u32 First#512 | Second#0x200
type Shape = enum#u32 Dot#101
type Other = enum#u32 Point#101
type Entry = rec shape Shape
global empty Entry
fn omitted -> Entry = Entry { }
fn fromint -> Shape = 101
fn compare -> bool = Dot == Point

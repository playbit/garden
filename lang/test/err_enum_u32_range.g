-- expect: E010 Shape:0 Literal 0x100000000 does not fit u32
type Shape = enum u32 Dot#0x100000000

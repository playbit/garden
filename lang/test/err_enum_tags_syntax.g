-- expect: E010 Small:0 Literal 256 does not fit byte
-- expect: E010 Mid:0 Literal 0x10000 does not fit u16
-- expect: E010 Wide:0 Literal 18446744073709551616 does not fit u64
-- expect: E001 Signed:0 Unexpected expected a tag type, one of byte, u16, u32 and u64, got "i32"
-- expect: E001 Named:0 Unexpected expected a tag type, one of byte, u16, u32 and u64, got "Tag"
-- expect: E001 Spaced:0 Unexpected expected a variant, got "u32"
-- expect: E001 Bare:0 Unexpected expected the end of the line or ";", got "#"
-- An explicitly tagged enum is "enum#T" with T one of the four unsigned
-- integer types, each tag a literal T holds; an ordinary enum writes no tag.
type Small = enum#byte Dot#256
type Mid = enum#u16 Dot#0x10000
type Wide = enum#u64 Dot#18446744073709551616
type Signed = enum#i32 Dot#1
type Tag = u16
type Named = enum#Tag Dot#1
type Spaced = enum u32 Dot#1
type Bare = enum Dot#1

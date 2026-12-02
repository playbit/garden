-- expect: E008 Twice:0 Type duplicate enum tag 18446744073709551615
-- expect: E008 wider:1 Type u32 takes a number, got Kind
-- expect: E008 compare:1 Type expected Kind, got Same
-- A tag type other than u32: a tag is its enum's alone whatever its type,
-- and it converts to its own type only.
type Twice = enum#u64 First#0xFFFFFFFFFFFFFFFF | Second#18446744073709551615
type Kind = enum#byte Move#1 | Stop#0
type Same = enum#byte Go#1 | Halt#0
fn wider k Kind -> u32 = u32 k
fn compare -> bool = Move == Go

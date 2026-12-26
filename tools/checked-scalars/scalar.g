-- One private, flat row per declaration. The name and both spans refer
-- only to the request bytes. A semicolon is outside both spans.
type Value = enum#byte Signed#1 number int | Unsigned#2 number u32
type Row = rec name int, stop int, declaration int, initializer int, end int, value Value, literal bool

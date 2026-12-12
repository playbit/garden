-- expect: E025 reject:1 Schema map requires plain elements, got bool
-- expect: E025 reject:2 Schema map requires plain elements, got Bad
-- expect: E025 reject:3 Schema map requires plain elements, got Color
-- expect: E025 reject:4 Schema map requires plain elements, got Limited
-- expect: E025 reject:5 Schema map requires plain elements, got Pointer
-- expect: E025 reject:6 Schema map requires plain elements, got Grant
-- expect: E025 reject:7 Schema map requires plain elements, got References
-- expect: E025 reject:8 Schema map requires plain elements, got arr u32
-- expect: E025 reject:9 Schema map requires plain elements, got bool
-- expect: E025 reject:10 Schema map requires plain elements, got view int
type References = rec field ref int
type Bad = rec a arr 2 opt u32
type Color = enum Red | White
type Limited = rec n buffer 8 u32
type Pointer = rec n link int
type Grant = rec m cap Memory
fn reject m cap Memory = {
  let _ = map bool m
  let _ = map Bad m
  let _ = map Color m
  let _ = map Limited m
  let _ = map Pointer m
  let _ = map Grant m
  let _ = map References m
  let _ = map arr u32 m
  let _ = map slice bool m
  let _ = map view int m
}

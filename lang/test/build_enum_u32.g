-- expect: ok
-- run: enum u32: ok
type Shape = enum u32
  Circle#100
  | Rect#0x200
  | Dot#101
  | Last#0xFFFFFFFF
type Mode = enum u32 Busy#9 | Idle#0
type Entry = rec lead byte, shape Shape, tail byte
global chosen Shape = Rect
global mode Mode
persist saved Mode
fn number s Shape -> int = match s { Dot => 1; Circle => 2; Last => 3; Rect => 4 }
fn main = {
  assert mode == Idle && saved == Idle && chosen == Rect
  let m = try memcreate 4096
  let b = try map m
  let e = Entry { 1, Rect, 2 }
  let bytes = encode e
  assert bytes.len == 12 && (load u32 bytes 4) == 512 && bytes[8] == 2
  store b 1 Last
  let last = try decode Shape b[1..5]
  assert (number last) == 3 && (u32 last) == 0xFFFFFFFF
  assert (number Rect) == 4 && (number Circle) == 2 && (number Dot) == 1
  store b 1 (u32 0x10064)
  if let bad = decode Shape b[1..5] then panic "unknown tag"
  if let bad = decode Shape b[1..2] then panic "short tag"
  assert Circle != Dot
  print "enum u32: ok\n"
  exit 0
}

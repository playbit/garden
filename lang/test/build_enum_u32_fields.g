-- expect: ok
-- run: enum u32 fields: ok
type Shape = enum u32 Circle#100 r float | Rect#0x200 w float, h float | Dot#101
type Flag = enum u32 Enabled#0x101 on bool | Disabled#1
type Mode = enum u32 Busy#9 | Idle#0 ticks int
type Pick = rec shape packed Shape
type Text = enum u32 Words#0xFFFFFFFF text arr byte | Number#0 n int
global mode Mode
persist saved Mode
fn area s Shape -> float = match s { Rect w h => w * h; Dot => 0; Circle r => r * r }
fn main = {
  let r = Rect { h = 3, w = 4 }
  let b = encode r
  assert b.len == 24 && (load u32 b 0) == 512
  assert (load float b 8) == 4.0 && (load float b 16) == 3.0
  assert (area r) == 12.0 && (area (Circle { 2 })) == 4.0
  let d = encode Dot
  assert d.len == 24 && (u32 Dot) == 101
  assert (match mode { Busy => 99; Idle n => n }) == 0
  assert (match saved { Busy => 99; Idle n => n }) == 0
  let m = try memcreate 4096
  let bytes = try map m
  store bytes 1 r
  assert (area (try decode Shape bytes[1..25])) == 12.0
  if let bad = decode Shape bytes[1..17] then panic "short shape"
  store bytes 1 (u32 0x10065)
  if let bad = decode Shape bytes[1..25] then panic "unknown shape"
  store bytes 1 (u32 0x101)
  store bytes 5 (byte 2)
  if let bad = decode Flag bytes[1..9] then panic "invalid active bool"
  store bytes 1 (u32 1)
  let flag = try decode Flag bytes[1..9]
  assert (u32 flag) == 1
  var p = Pick { Dot }
  assert (u32 p.shape) == 101
  p = Pick { Circle { 3 } }
  assert (match p.shape { Dot => 0.0; Circle n => n; Rect w h => w }) == 3.0
  let words = Words { copy "hello" }
  assert (u32 words) == 0xFFFFFFFF
  assert (match words { Words s => s.len; Number n => n }) == 5
  print "enum u32 fields: ok\n"
  exit 0
}

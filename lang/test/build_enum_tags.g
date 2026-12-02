-- expect: ok
-- run: enum tags: ok
-- The tag of an explicitly tagged enum is of the type after "enum#"
-- (lang.md 2, "Explicit enum tags"): its size and alignment in the layout,
-- the conversion that reads it, a packed value's extent and decode's check.
type Kind = enum#byte Move#1 | Button#2 | Key#255
type Op = enum#u16 Load#0x100 addr u32 | Halt#0 | Jump#0xFFFF to byte
type Id = enum#u64 Zero#0 | Big#0xFFFFFFFFFFFFFFFF n int | Small#1 b byte
type Frame = rec kind Kind, op packed Op
global op Op
fn main = {
  assert (encode Move).len == 1 && (byte Key) == 255 && Move != Button
  let l = encode (Load { 7 })
  assert l.len == 8 && (load u16 l 0) == 0x100 && (load u32 l 4) == 7
  assert (u16 (Jump { 9 })) == 0xFFFF && (match op { Halt => 1; Load _ => 2; Jump _ => 3 }) == 1
  let big = Big { 5 }
  let b = encode big
  assert b.len == 16 && (load u64 b 0) == 0xFFFFFFFFFFFFFFFF && (load int b 8) == 5
  assert (u64 big) == 0xFFFFFFFFFFFFFFFF && (u64 Zero) == 0
  assert (match big { Zero => 0; Big n => n; Small s => int s }) == 5
  var f = Frame { Key, Halt }
  assert (byte f.kind) == 255 && (u16 f.op) == 0
  f = Frame { Move, Jump { 4 } }
  assert (match f.op { Halt => 0; Load a => int a; Jump to => int to }) == 4
  let m = try memcreate 4096
  let bytes = try map m
  store bytes 1 (byte 2)
  assert (try decode Kind bytes[1..2]) == Button
  store bytes 1 (byte 3)
  if let _ = decode Kind bytes[1..2] then panic "unknown kind"
  store bytes 1 (Jump { 6 })
  assert (u16 (try decode Op bytes[1..9])) == 0xFFFF
  store bytes 1 (u16 0x101)
  if let _ = decode Op bytes[1..9] then panic "unknown op"
  store bytes 1 (Small { 8 })
  assert (u64 (try decode Id bytes[1..17])) == 1
  store bytes 5 (u32 1)
  if let _ = decode Id bytes[1..17] then panic "unknown id"
  print "enum tags: ok\n"
  exit 0
}

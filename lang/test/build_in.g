-- expect: ok
-- run: in: 1 2 3, 8192 bytes, 7 7
-- An in field (lang.md 2, "Binding and references"): a Memory object kept
-- mapped with its handle in a record, made by a function, kept in a table
-- reached through a ref and put back after each use, written through its
-- view, and dropped with the table; the object is mapped once.
type Mapped = rec mem cap Memory, bytes view byte in mem;
type Caps = rec rings arr 2 opt Mapped, n int;

fn keep m cap Memory -> opt Mapped = if let v = map m then Some Mapped { mem = m, bytes = v } else None;

fn bump c ref Caps, k int, i int = {
  if let r = c.rings[k] then { r.bytes[i] = r.bytes[i] + byte (i + 1); c.rings[k] = Some r; };
};

fn main = {
  var c = Caps { };
  c.rings[0] = keep (try memcreate 4096);
  let m = try memcreate 8192;
  let v = try map m;
  store v 4096 (u32 7);
  c.rings[1] = Some Mapped { bytes = v, mem = m };
  for i in 0..3 { bump c 0 i; };
  if let r = c.rings[0] then { print "in: " r.bytes[0] " " r.bytes[1] " " r.bytes[2]; c.rings[0] = Some r; };
  if let r = c.rings[1] then { print ", " r.bytes.len " bytes, " (load u32 r.bytes 4096) " " r.bytes[4096] "\n"; c.rings[1] = Some r; };
  exit 0;
};

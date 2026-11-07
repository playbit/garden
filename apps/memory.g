-- apps/memory.g: the twin of apps/memory.c (docs/m1.md 5, docs/lang_plan.md
-- A5). One cell creates a 1 MiB Memory object, maps it as a view of its
-- bytes, writes a pattern over every byte and reads every byte back, then
-- maps the same handle again and reads the same bytes through the second
-- mapping. What the C app also does has no form in the language and stays
-- in apps/memory.c: the handle and the address are not printable, since a
-- capability is opaque and a view has no address, and the refusals (a size
-- that is not whole pages, more than the pool holds, a stale handle, handle
-- 0) need an error result that memcreate and map do not have: a failure
-- ends the cell (lang.md 2, "The ABI, generated").
-- run: memory: 1048576 bytes mapped
-- run: memory: wrote and read back every byte
-- run: memory: the second mapping of the handle reads the same bytes
-- run: memory: ok
fn main = {
  let m = memcreate 1048576;
  let bytes = map m;
  print "memory: " bytes.len " bytes mapped\n";
  var v = bytes[0];
  for i in 0..bytes.len { bytes[i] = v; v = v + 7; if v >= 240 then v = v - 240; };
  v = bytes[0];
  for i in 0..bytes.len {
    if bytes[i] != v then panic "memory: read back the wrong value\n";
    v = v + 7;
    if v >= 240 then v = v - 240;
  };
  print "memory: wrote and read back every byte\n";
  let again = map m;
  if again.len != bytes.len then panic "memory: the second mapping has another size\n";
  for i in 0..again.len {
    if again[i] != bytes[i] then panic "memory: the second mapping reads other bytes\n";
  };
  print "memory: the second mapping of the handle reads the same bytes\n";
  print "memory: ok\n";
  exit 0;
};

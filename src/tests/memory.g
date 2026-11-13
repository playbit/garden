-- tests.memory: the twin of tests/memory.c (docs/m1.md 5, docs/lang_plan.md
-- A5). One cell creates a 1 MiB Memory object, maps it as a view of its
-- bytes, writes a pattern over every byte and reads every byte back, then
-- maps the same handle again and reads the same bytes through the second
-- mapping. Then the refusals, which the program meets as None (lang.md 2,
-- "The ABI, generated"): a size that is not whole pages, more than the
-- pool holds, and a mapping its window region has no room for, reached by
-- mapping one object of 32 MiB through clone after clone, since a
-- mapping's addresses are not given back. What the C app also does has no
-- form in the language and stays in tests/memory.c: the handle and the
-- address are not printable, since a capability is opaque and a view has
-- no address, and a stale handle and handle 0 cannot be written.
-- run: memory: 1048576 bytes mapped
-- run: memory: wrote and read back every byte
-- run: memory: the second mapping of the handle reads the same bytes
-- run: memory: memcreate refused a size that is not whole pages, and the pool's
-- run: memory: map refused after 15 mappings of 32 MiB
-- run: memory: ok

fn main = {
  let m = try memcreate 1048576;
  let bytes = try map m;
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
  let again = try map m;
  if again.len != bytes.len then panic "memory: the second mapping has another size\n";
  for i in 0..again.len {
    if again[i] != bytes[i] then panic "memory: the second mapping reads other bytes\n";
  };
  print "memory: the second mapping of the handle reads the same bytes\n";
  if let x = memcreate 1048577 then panic "memory: memcreate took a size that is not whole pages\n";
  if let x = memcreate 536870912 then panic "memory: memcreate took more than the pool has left\n";
  print "memory: memcreate refused a size that is not whole pages, and the pool's\n";
  let big = try memcreate 33554432;
  var maps = 0;
  var refused = false;
  while !refused {
    if maps > 32 then panic "memory: map was never refused\n";
    let c = clone big;
    if let window = map c then maps = maps + 1 else refused = true;
  };
  print "memory: map refused after " maps " mappings of 32 MiB\n";
  print "memory: ok\n";
  exit 0;
};

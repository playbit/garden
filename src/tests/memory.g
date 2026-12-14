-- tests.memory: the twin of tests/memory.c (docs/m1.md 5, docs/lang_plan.md
-- A5). One cell creates a 1 MiB Memory object, maps it as a view of its
-- bytes, writes a pattern over every byte and reads every byte back, then
-- maps the same handle again and reads the same bytes through the second
-- mapping. Then the refusals, which the program meets as None (lang.md 2,
-- "The ABI, generated"): a size that is not whole pages, and more than its
-- slot's share of memory holds, 256 GiB. Then an object of a block and
-- sixteen pages: bytes stored on either side of where the two
-- meet, and at both ends, read back through a second mapping of a clone.
-- Last, the third refusal, a mapping the cell's window region has no
-- room for: 256 GiB of addresses, handed out once, so an object of
-- 128 MiB mapped through clone after clone, each dropped, is refused at
-- the 2,048th; the object wants a share of 131 MiB, which a machine of
-- 2,048 MiB gives. What the C app also does has no form in the language
-- and stays in tests/memory.c: the handle and the address are not
-- printable, since a capability is opaque and a view has no address, and
-- a stale handle and handle 0 cannot be written.
-- run: memory: 1048576 bytes mapped
-- run: memory: wrote and read back every byte
-- run: memory: the second mapping of the handle reads the same bytes
-- run: memory: memcreate refused a size that is not whole pages, and one past its share
-- run: memory: 2162688 bytes, a block and 16 pages, stored across the boundary and read back
-- run: memory: map refused after 2047 mappings of 128 MiB
-- run: memory: ok

type Sample = rec text str

-- Copy an inline field, then overlap in both directions across a page.
fn main = {
  let m = try memcreate 1048576
  let bytes = try map m
  print "memory: " bytes.len " bytes mapped\n"
  var v = bytes[0]
  for i in 0..bytes.len {
    bytes[i] = v
    v = v + 7
    if v >= 240 then v = v - 240
  }
  v = bytes[0]
  for i in 0..bytes.len {
    if bytes[i] != v then panic "memory: read back the wrong value\n"
    v = v + 7
    if v >= 240 then v = v - 240
  }
  print "memory: wrote and read back every byte\n"
  let again = try map m
  if again.len != bytes.len then panic "memory: the second mapping has another size\n"
  for i in 0..again.len {
    if again[i] != bytes[i] then panic "memory: the second mapping reads other bytes\n"
  }
  print "memory: the second mapping of the handle reads the same bytes\n"
  let sample = Sample { "abc" }
  std.blit bytes[4094..4097] sample.text
  std.blit bytes[4097..4097] ""
  let last = bytes[4125]
  std.blit bytes[4095..4127] bytes[4094..4126]
  assert bytes[4095] == 97 && bytes[4097] == 99 && bytes[4126] == last
  std.blit bytes[4094..4126] bytes[4095..4127]
  assert bytes[4094] == 97 && bytes[4096] == 99 && bytes[4125] == last
  if let _ = memcreate 1048577 then panic "memory: memcreate took a size that is not whole pages\n"
  if let _ = memcreate 274877906944 then panic "memory: memcreate took more than its share holds\n"
  print "memory: memcreate refused a size that is not whole pages, and one past its share\n"
  let big = try memcreate 2162688
  let w = try map big
  w[0] = 11
  w[2097151] = 22
  w[2097152] = 33
  w[w.len - 1] = 44
  let other = clone big
  let r = try map other
  if r.len != 2162688 then panic "memory: the clone's mapping has another size\n"
  if r[0] != 11 then panic "memory: the block's first byte reads wrong\n"
  if r[2097151] != 22 then panic "memory: the block's last byte reads wrong\n"
  if r[2097152] != 33 then panic "memory: the first page's first byte reads wrong\n"
  if r[r.len - 1] != 44 then panic "memory: the last byte reads wrong\n"
  print "memory: " r.len " bytes, a block and 16 pages, stored across the boundary and read back\n"
  let wide = try memcreate 134217728
  var maps = 0
  var refused = false
  while !refused {
    if maps > 4096 then panic "memory: map was never refused\n"
    let c = clone wide
    if let _ = map c then maps = maps + 1 else refused = true
    drop c
  }
  print "memory: map refused after " maps " mappings of 128 MiB\n"
  print "memory: ok\n"
  exit 0
}

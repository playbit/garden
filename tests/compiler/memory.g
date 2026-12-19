-- run: memory 4096 1024 512 42
type Pair = rec a opt cap Memory, b cap Memory

-- Returning an owner inside Some transfers it before local cleanup.
fn pair -> int, opt Pair = {
  let item = Pair { memcreate 4096, try memcreate 8192 }
  return 42, Some item
}

-- A result can point into the very mapping its block releases.
type Row = rec n int, digest arr 32 byte

fn digest early bool -> arr 32 byte = {
  let memory = try memcreate 20480
  let rows = try map Row memory
  rows[2].digest[1] = 37
  if early then return rows[2].digest
  rows[2].digest[1] = 42
  rows[2].digest
}

-- Borrow the caller's row despite dropping a different local owner.
fn row a slice arr 4 byte -> str = {
  let m = try memcreate 4096
  assert memsize m == 4096
  a[0]
}

-- A second copy in the callee would exceed the cell stack.
fn large a view arr 524288 byte, m cap Memory -> arr 524288 byte = {
  let local = Pair { memcreate 4096, try memcreate 4096 }
  assert memsize local.b == memsize m
  if a.len > 0 then {
    let _ = memcreate 4096
    a[0]
  } else a[1]
}

-- The implicit Some is formed after the body yields its array.
fn maybe -> opt arr 32 byte = {
  let m = try memcreate 4096
  let a = try map arr 32 byte m
  a[0][1] = 42
  a[0]
}

-- The inlined body returns an array even though its caller returns str.
fn mapped visit (fn -> byte) -> arr 32 byte = {
  let m = try memcreate 4096
  let a = try map arr 32 byte m
  a[0][1] = visit ()
  a[0]
}

fn outer -> str = {
  let d = mapped { byte 42 }
  assert d[1] == 42
  "ok"
}

-- A read-only clone maps to a slice. A typed writable map needs
-- both rights and a whole number of elements.
fn main = {
  assert (outer ()).len == 2
  let value = try maybe ()
  assert value[1] == 42
  assert (digest true)[1] == 37
  assert (digest false)[1] == 42
  let m = try memcreate 4096
  let rows = try map arr 4 byte m
  let first = row rows
  assert memwrite m 0 "abcd"
  assert first[1] == 98
  let big = try memcreate 524288
  let blocks = try map arr 524288 byte big
  blocks[0][1] = 7
  assert (large blocks (try memcreate 4096))[1] == 7
  let n = memsize m
  let words = try map u32 m
  words[0] = 42
  let other = clone m
  if let _ = map u32 other then panic "writable clone"
  let read = map slice u64 other
  assert read[0] == 42
  assert (map slice arr 3 byte other).len == 0
  assert memwrite m 1024 "abcd"
  assert !(memwrite other 1024 "xxxx")
  var dst = arr 4 byte
  assert memread other 1024 dst
  assert dst[0] == 97 && dst[3] == 100
  assert !(memread m 4094 dst) && !(memread m (-1) dst)
  print "memory " n " " words.len " " read.len " " read[0] "\n"
  let transient = try memcreate 4096
  drop transient
  let answer, next = pair ()
  let p = try next
  assert answer == 42 && memsize p.b == 8192
  drop p
  exit 0
}

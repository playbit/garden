-- expect: ok
-- run: typed map ok
type Sample = f32
type Padded T = rec kind byte, value T
type Pixel = rec channel arr 4 u16, weight f32, len u32
type Tile = rec memory cap Memory, pixels view Pixel in memory
type Rows = rec data slice arr 4 byte

fn row a slice arr 4 byte -> str = a[0]
fn second bytes str -> byte = bytes[1]
fn copied a slice arr 4 byte -> byte = second (copy a)[0]
fn part a slice arr 4 byte -> str = a[0][1..3]

fn tile m cap Memory -> Tile = {
  let p = try map Pixel m
  Tile { memory = m, pixels = p }
}

fn put n ref u16 = { n = 17 }
fn index ids slice int, p view Pixel -> u32 = p[ids[0]].len

-- One element fills the native stack. Copy it directly to the data stack.
fn firstbyte pixels view arr 1048576 byte -> byte = {
  let b = copy pixels
  b[0][0]
}

fn main = {
  let m = try memcreate 4096
  let ids = try map int m
  ids[0] = 255
  let temperature = try map (Padded Sample) m
  assert temperature.len == 512
  temperature[1].value = 3.25
  assert temperature[1].value == 3.25
  assert load f32 (try map m) 12 == 3.25
  let t = tile (try memcreate 4096)
  let p = t.pixels
  assert p.len == 256
  p[255] = Pixel { len = 9, weight = 1.5 }
  put p[255].channel[2]
  let r = ref p[255]
  let last = copy r
  assert last.channel[2] == 17 && last.weight == 1.5
  assert index ids p == 9
  assert (match p[255].len { 8 => 0; 9 => 1; _ => 2 }) == 1
  let c = clone t.memory
  if let _ = map Pixel c then panic "writable clone"
  let s = map slice Pixel c
  assert s.len == p.len
  let pair = s[255].channel[1..3]
  assert pair[1] == 17
  let saved = copy s[254..256]
  p[255].len = 8
  assert saved[1].len == 9 && s[255].len == 8
  var total = u32 0
  for v in s[254..256] { total = total + v.len }
  assert total == 8
  let rows = try map arr 4 u16 t.memory
  assert rows.len == 512 && rows[510][2] == 17
  let bytes = try map arr 8 byte t.memory
  store bytes[1] 4 (u32 37)
  assert p[0].len == 37
  let small = try map arr 4 byte t.memory
  let shared = map slice arr 4 byte c
  let sub = part shared
  let held = Rows { data = shared[0..1] }
  let private = part held.data
  small[0][1] = 23
  assert copied shared == 23
  var i = 0
  var sum = 0
  for x in small[i] {
    sum = sum + int x
    i = 1
    small[0][2] = 7
  }
  assert sum == 30
  var first = small[0][0..2]
  sum = 0
  for x in first {
    sum = sum + int x
    first = small[1][0..2]
  }
  assert sum == 23
  let two = Rows { data = shared[0..2] }
  var selected = two.data
  sum = 0
  for x in selected[0] {
    sum = sum + int x
    selected = two.data[1..2]
  }
  assert sum == 30 && selected.len == 1
  sum = 0
  for x in shared[0] {
    sum = sum + int x
    small[0][3] = 9
  }
  assert sum == 39
  assert sub[0] == 23 && (row shared)[1] == 23
  assert private[0] == 0 && (row held.data)[1] == 0
  if let _ = map arr 3 byte t.memory then panic "partial element"
  assert (map slice arr 3 byte c).len == 0
  let big = try memcreate 1048576
  let pixels = try map arr 1048576 byte big
  pixels[0][0] = 17
  assert firstbyte pixels == 17
  print "typed map ok\n"
}

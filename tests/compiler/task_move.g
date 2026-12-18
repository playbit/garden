-- run: moved view: 42
type Mapped = rec owner cap Memory, bytes view byte in owner
type Result = enum#u32 Wrong#0 | Right#7

fn look arg opt Mapped, xs arr 2 int -> Result = {
  let m = try arg
  let value = int m.bytes[9] + xs[1]
  print "moved view: " value "\n"
  if value == 42 then Right else Wrong
}

type Wide = rec status Result, values arr 16 int

fn wide a arr 2 int -> Wide = {
  var r = Wide { status = Right }
  r.values[15] = a[1]
  r
}

fn main = {
  let owner = try memcreate 4096
  let bytes = try map owner
  bytes[9] = 21
  var xs = arr 2 int
  xs[1] = 21
  let worker = spawn coro look (Some Mapped { owner, bytes }) xs
  xs[1] = 7
  assert (try await worker) == Right
  let other = spawn coro wide xs
  yield ()
  let r = try await other
  assert r.status == Right && r.values[15] == 7
}

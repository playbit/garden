-- tests.await_numbers: an awaited result of every number and enum tag size.
-- Each is wrong if it is read from where another size is kept in an option.
-- "at once" results come from coroutines that never wait, "later" ones from
-- coroutines that do.
-- run: at once: -7 -8 9 -300 60000 -70000 4000000000 9000000000000000000 1.5 -2.25 true
-- run: later: -7 -8 9 -300 60000 -70000 4000000000 9000000000000000000 1.5 -2.25 true
-- run: at once: tags 200 50000 3000000000 8000000000000000000
-- run: later: tags 200 50000 3000000000 8000000000000000000
-- run: await_numbers: ok

type Tag8 = enum#byte Low8#1 | High8#200
type Tag16 = enum#u16 Low16#1 | High16#50000
type Tag32 = enum#u32 Low32#1 | High32#3000000000
type Tag64 = enum#u64 Low64#1 | High64#8000000000000000000

fn main = {
  print "at once: "
  numbers 0
  print "later: "
  numbers 2
  print "at once: tags "
  tags 0
  print "later: tags "
  tags 2
  for waits in 0..3 {
    chosen waits
    several waits
    again waits
  }
  print "await_numbers: ok\n"
}

fn pause waits int = for _ in 0..waits { yield () }

fn as_int waits int, n int -> int = {
  pause waits
  n
}

fn as_i8 waits int, n int -> i8 = {
  pause waits
  i8 n
}

fn as_byte waits int, n int -> byte = {
  pause waits
  byte n
}

fn as_i16 waits int, n int -> i16 = {
  pause waits
  i16 n
}

fn as_u16 waits int, n int -> u16 = {
  pause waits
  u16 n
}

fn as_i32 waits int, n int -> i32 = {
  pause waits
  i32 n
}

fn as_u32 waits int, n int -> u32 = {
  pause waits
  u32 n
}

fn as_u64 waits int, n int -> u64 = {
  pause waits
  u64 n
}

fn as_f32 waits int, n int -> f32 = {
  pause waits
  f32 n / 4.0
}

fn as_float waits int, n int -> float = {
  pause waits
  float n / 4.0
}

fn as_bool waits int, n int -> bool = {
  pause waits
  n > 0
}

fn as_tag8 waits int -> Tag8 = {
  pause waits
  High8
}

fn as_tag16 waits int -> Tag16 = {
  pause waits
  High16
}

fn as_tag32 waits int -> Tag32 = {
  pause waits
  High32
}

fn as_tag64 waits int -> Tag64 = {
  pause waits
  High64
}

-- The option in a variable, then its value.
fn numbers waits int = {
  let t0 = spawn coro as_int waits (-7)
  let t1 = spawn coro as_i8 waits (-8)
  let t2 = spawn coro as_byte waits 9
  let t3 = spawn coro as_i16 waits (-300)
  let t4 = spawn coro as_u16 waits 60000
  let t5 = spawn coro as_i32 waits (-70000)
  let t6 = spawn coro as_u32 waits 4000000000
  let t7 = spawn coro as_u64 waits 9000000000000000000
  let t8 = spawn coro as_f32 waits 6
  let t9 = spawn coro as_float waits (-9)
  let t10 = spawn coro as_bool waits 1
  let a = await t0
  let b = await t1
  let c = await t2
  let d = await t3
  let e = await t4
  let f = await t5
  let g = await t6
  let h = await t7
  let i = await t8
  let j = await t9
  let k = await t10
  print (try a) " " (try b) " " (try c) " " (try d) " " (try e) " " (try f) " "
  print (try g) " " (try h) " " (try i) " " (try j) " " (try k) "\n"
}

fn tags waits int = {
  let t0 = spawn coro as_tag8 waits
  let t1 = spawn coro as_tag16 waits
  let t2 = spawn coro as_tag32 waits
  let t3 = spawn coro as_tag64 waits
  let a = await t0
  let b = await t1
  let c = try await t2
  let d = if let x = await t3 then x else Low64
  print (byte (try a)) " " (u16 (try b)) " " (u32 c) " " (u64 d) "\n"
}

-- The option tested where it is made: by try, if let and match.
fn chosen waits int = {
  let t0 = spawn coro as_i8 waits (-8)
  let t1 = spawn coro as_byte waits 9
  let t2 = spawn coro as_i16 waits (-300)
  let t3 = spawn coro as_u16 waits 60000
  let t4 = spawn coro as_i32 waits (-70000)
  let t5 = spawn coro as_u32 waits 4000000000
  let t6 = spawn coro as_f32 waits 6
  assert try await t0 == -8 && try await t1 == 9
  assert try await t2 == -300 && try await t3 == 60000
  assert try await t4 == -70000 && try await t5 == 4000000000
  assert try await t6 == 1.5
  let u0 = spawn coro as_i8 waits 8
  let u1 = spawn coro as_byte waits 10
  let u2 = spawn coro as_i16 waits 301
  let u3 = spawn coro as_u16 waits 60001
  let u4 = spawn coro as_i32 waits 70001
  let u5 = spawn coro as_u32 waits 4000000001
  let u6 = spawn coro as_f32 waits (-7)
  if let x = await u0 then assert x == 8 else panic "i8"
  if let x = await u1 then assert x == 10 else panic "byte"
  if let x = await u2 then assert x == 301 else panic "i16"
  if let x = await u3 then assert x == 60001 else panic "u16"
  if let x = await u4 then assert x == 70001 else panic "i32"
  if let x = await u5 then assert x == 4000000001 else panic "u32"
  if let x = await u6 then assert x == -1.75 else panic "f32"
  let v2 = spawn coro as_i16 waits (-2)
  let v5 = spawn coro as_u32 waits 5
  let v6 = spawn coro as_f32 waits 1
  let v8 = spawn coro as_tag16 waits
  match await v2 {
    Some x => { assert x == -2 }
    None => panic "i16"
  }
  match await v5 {
    Some x => { assert x == 5 }
    None => panic "u32"
  }
  match await v6 {
    Some x => { assert x == 0.25 }
    None => panic "f32"
  }
  match await v8 {
    Some x => { assert x == High16 }
    None => panic "tag"
  }
}

-- Options of different sizes side by side in one tuple.
fn several waits int = {
  let t0 = spawn coro as_i16 waits (-300)
  let t1 = spawn coro as_f32 waits 6
  let t2 = spawn coro as_byte waits 9
  let t3 = spawn coro as_u32 waits 4000000000
  let t4 = spawn coro as_int waits (-7)
  let t5 = spawn coro as_u16 waits 60000
  let t6 = spawn coro as_i32 waits (-70000)
  let t7 = spawn coro as_i8 waits (-8)
  let a, b, c, d, e, f, g, h = await t0, t1, t2, t3, t4, t5, t6, t7
  assert try a == -300 && try b == 1.5 && try c == 9 && try d == 4000000000
  assert try e == -7 && try f == 60000 && try g == -70000 && try h == -8
  let u0 = spawn coro as_tag8 waits
  let u1 = spawn coro as_tag32 waits
  let u2 = spawn coro as_tag16 waits
  let u3 = spawn coro as_tag64 waits
  let i, j, k, l = await u0, u1, u2, u3
  assert try i == High8 && try j == High32 && try k == High16 && try l == High64
}

-- A result is there once.
fn again waits int = {
  let t = spawn coro as_u32 waits 4000000000
  let u = spawn coro as_i16 waits (-300)
  assert try await t == 4000000000 && try await u == -300
  if let _ = await t then panic "u32 twice"
  if let _ = await u then panic "i16 twice"
}

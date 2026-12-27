-- tests.live_full: 65 functions that hold a buffer over the next call. The
-- 65th claim ends the cell and names its place.
-- run: live_full: before
-- run: stacks: all 64 hold a value at f64, statement 1
-- run: (a fault record)

fn main = {
  print "live_full: before\n"
  assert f0 0 == 65
  panic "not reached"
}

fn f0 n int -> int = {
  var b = buffer int
  push b n
  let below = f1 n
  below + b.len
}

fn f1 n int -> int = {
  var b = buffer int
  push b n
  let below = f2 n
  below + b.len
}

fn f2 n int -> int = {
  var b = buffer int
  push b n
  let below = f3 n
  below + b.len
}

fn f3 n int -> int = {
  var b = buffer int
  push b n
  let below = f4 n
  below + b.len
}

fn f4 n int -> int = {
  var b = buffer int
  push b n
  let below = f5 n
  below + b.len
}

fn f5 n int -> int = {
  var b = buffer int
  push b n
  let below = f6 n
  below + b.len
}

fn f6 n int -> int = {
  var b = buffer int
  push b n
  let below = f7 n
  below + b.len
}

fn f7 n int -> int = {
  var b = buffer int
  push b n
  let below = f8 n
  below + b.len
}

fn f8 n int -> int = {
  var b = buffer int
  push b n
  let below = f9 n
  below + b.len
}

fn f9 n int -> int = {
  var b = buffer int
  push b n
  let below = f10 n
  below + b.len
}

fn f10 n int -> int = {
  var b = buffer int
  push b n
  let below = f11 n
  below + b.len
}

fn f11 n int -> int = {
  var b = buffer int
  push b n
  let below = f12 n
  below + b.len
}

fn f12 n int -> int = {
  var b = buffer int
  push b n
  let below = f13 n
  below + b.len
}

fn f13 n int -> int = {
  var b = buffer int
  push b n
  let below = f14 n
  below + b.len
}

fn f14 n int -> int = {
  var b = buffer int
  push b n
  let below = f15 n
  below + b.len
}

fn f15 n int -> int = {
  var b = buffer int
  push b n
  let below = f16 n
  below + b.len
}

fn f16 n int -> int = {
  var b = buffer int
  push b n
  let below = f17 n
  below + b.len
}

fn f17 n int -> int = {
  var b = buffer int
  push b n
  let below = f18 n
  below + b.len
}

fn f18 n int -> int = {
  var b = buffer int
  push b n
  let below = f19 n
  below + b.len
}

fn f19 n int -> int = {
  var b = buffer int
  push b n
  let below = f20 n
  below + b.len
}

fn f20 n int -> int = {
  var b = buffer int
  push b n
  let below = f21 n
  below + b.len
}

fn f21 n int -> int = {
  var b = buffer int
  push b n
  let below = f22 n
  below + b.len
}

fn f22 n int -> int = {
  var b = buffer int
  push b n
  let below = f23 n
  below + b.len
}

fn f23 n int -> int = {
  var b = buffer int
  push b n
  let below = f24 n
  below + b.len
}

fn f24 n int -> int = {
  var b = buffer int
  push b n
  let below = f25 n
  below + b.len
}

fn f25 n int -> int = {
  var b = buffer int
  push b n
  let below = f26 n
  below + b.len
}

fn f26 n int -> int = {
  var b = buffer int
  push b n
  let below = f27 n
  below + b.len
}

fn f27 n int -> int = {
  var b = buffer int
  push b n
  let below = f28 n
  below + b.len
}

fn f28 n int -> int = {
  var b = buffer int
  push b n
  let below = f29 n
  below + b.len
}

fn f29 n int -> int = {
  var b = buffer int
  push b n
  let below = f30 n
  below + b.len
}

fn f30 n int -> int = {
  var b = buffer int
  push b n
  let below = f31 n
  below + b.len
}

fn f31 n int -> int = {
  var b = buffer int
  push b n
  let below = f32 n
  below + b.len
}

fn f32 n int -> int = {
  var b = buffer int
  push b n
  let below = f33 n
  below + b.len
}

fn f33 n int -> int = {
  var b = buffer int
  push b n
  let below = f34 n
  below + b.len
}

fn f34 n int -> int = {
  var b = buffer int
  push b n
  let below = f35 n
  below + b.len
}

fn f35 n int -> int = {
  var b = buffer int
  push b n
  let below = f36 n
  below + b.len
}

fn f36 n int -> int = {
  var b = buffer int
  push b n
  let below = f37 n
  below + b.len
}

fn f37 n int -> int = {
  var b = buffer int
  push b n
  let below = f38 n
  below + b.len
}

fn f38 n int -> int = {
  var b = buffer int
  push b n
  let below = f39 n
  below + b.len
}

fn f39 n int -> int = {
  var b = buffer int
  push b n
  let below = f40 n
  below + b.len
}

fn f40 n int -> int = {
  var b = buffer int
  push b n
  let below = f41 n
  below + b.len
}

fn f41 n int -> int = {
  var b = buffer int
  push b n
  let below = f42 n
  below + b.len
}

fn f42 n int -> int = {
  var b = buffer int
  push b n
  let below = f43 n
  below + b.len
}

fn f43 n int -> int = {
  var b = buffer int
  push b n
  let below = f44 n
  below + b.len
}

fn f44 n int -> int = {
  var b = buffer int
  push b n
  let below = f45 n
  below + b.len
}

fn f45 n int -> int = {
  var b = buffer int
  push b n
  let below = f46 n
  below + b.len
}

fn f46 n int -> int = {
  var b = buffer int
  push b n
  let below = f47 n
  below + b.len
}

fn f47 n int -> int = {
  var b = buffer int
  push b n
  let below = f48 n
  below + b.len
}

fn f48 n int -> int = {
  var b = buffer int
  push b n
  let below = f49 n
  below + b.len
}

fn f49 n int -> int = {
  var b = buffer int
  push b n
  let below = f50 n
  below + b.len
}

fn f50 n int -> int = {
  var b = buffer int
  push b n
  let below = f51 n
  below + b.len
}

fn f51 n int -> int = {
  var b = buffer int
  push b n
  let below = f52 n
  below + b.len
}

fn f52 n int -> int = {
  var b = buffer int
  push b n
  let below = f53 n
  below + b.len
}

fn f53 n int -> int = {
  var b = buffer int
  push b n
  let below = f54 n
  below + b.len
}

fn f54 n int -> int = {
  var b = buffer int
  push b n
  let below = f55 n
  below + b.len
}

fn f55 n int -> int = {
  var b = buffer int
  push b n
  let below = f56 n
  below + b.len
}

fn f56 n int -> int = {
  var b = buffer int
  push b n
  let below = f57 n
  below + b.len
}

fn f57 n int -> int = {
  var b = buffer int
  push b n
  let below = f58 n
  below + b.len
}

fn f58 n int -> int = {
  var b = buffer int
  push b n
  let below = f59 n
  below + b.len
}

fn f59 n int -> int = {
  var b = buffer int
  push b n
  let below = f60 n
  below + b.len
}

fn f60 n int -> int = {
  var b = buffer int
  push b n
  let below = f61 n
  below + b.len
}

fn f61 n int -> int = {
  var b = buffer int
  push b n
  let below = f62 n
  below + b.len
}

fn f62 n int -> int = {
  var b = buffer int
  push b n
  let below = f63 n
  below + b.len
}

fn f63 n int -> int = {
  var b = buffer int
  push b n
  let below = f64 n
  below + b.len
}

fn f64 n int -> int = {
  var b = buffer int
  push b n
  let below = n
  below + b.len
}

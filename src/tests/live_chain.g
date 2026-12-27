-- tests.live_chain: 65 functions that build a buffer after the next call
-- returned need one stack.
-- run: live_chain: ok

fn main = {
  assert f0 0 == 65
  print "live_chain: ok\n"
}

fn f0 n int -> int = {
  let below = f1 n
  var b = buffer int
  push b below
  below + b.len
}

fn f1 n int -> int = {
  let below = f2 n
  var b = buffer int
  push b below
  below + b.len
}

fn f2 n int -> int = {
  let below = f3 n
  var b = buffer int
  push b below
  below + b.len
}

fn f3 n int -> int = {
  let below = f4 n
  var b = buffer int
  push b below
  below + b.len
}

fn f4 n int -> int = {
  let below = f5 n
  var b = buffer int
  push b below
  below + b.len
}

fn f5 n int -> int = {
  let below = f6 n
  var b = buffer int
  push b below
  below + b.len
}

fn f6 n int -> int = {
  let below = f7 n
  var b = buffer int
  push b below
  below + b.len
}

fn f7 n int -> int = {
  let below = f8 n
  var b = buffer int
  push b below
  below + b.len
}

fn f8 n int -> int = {
  let below = f9 n
  var b = buffer int
  push b below
  below + b.len
}

fn f9 n int -> int = {
  let below = f10 n
  var b = buffer int
  push b below
  below + b.len
}

fn f10 n int -> int = {
  let below = f11 n
  var b = buffer int
  push b below
  below + b.len
}

fn f11 n int -> int = {
  let below = f12 n
  var b = buffer int
  push b below
  below + b.len
}

fn f12 n int -> int = {
  let below = f13 n
  var b = buffer int
  push b below
  below + b.len
}

fn f13 n int -> int = {
  let below = f14 n
  var b = buffer int
  push b below
  below + b.len
}

fn f14 n int -> int = {
  let below = f15 n
  var b = buffer int
  push b below
  below + b.len
}

fn f15 n int -> int = {
  let below = f16 n
  var b = buffer int
  push b below
  below + b.len
}

fn f16 n int -> int = {
  let below = f17 n
  var b = buffer int
  push b below
  below + b.len
}

fn f17 n int -> int = {
  let below = f18 n
  var b = buffer int
  push b below
  below + b.len
}

fn f18 n int -> int = {
  let below = f19 n
  var b = buffer int
  push b below
  below + b.len
}

fn f19 n int -> int = {
  let below = f20 n
  var b = buffer int
  push b below
  below + b.len
}

fn f20 n int -> int = {
  let below = f21 n
  var b = buffer int
  push b below
  below + b.len
}

fn f21 n int -> int = {
  let below = f22 n
  var b = buffer int
  push b below
  below + b.len
}

fn f22 n int -> int = {
  let below = f23 n
  var b = buffer int
  push b below
  below + b.len
}

fn f23 n int -> int = {
  let below = f24 n
  var b = buffer int
  push b below
  below + b.len
}

fn f24 n int -> int = {
  let below = f25 n
  var b = buffer int
  push b below
  below + b.len
}

fn f25 n int -> int = {
  let below = f26 n
  var b = buffer int
  push b below
  below + b.len
}

fn f26 n int -> int = {
  let below = f27 n
  var b = buffer int
  push b below
  below + b.len
}

fn f27 n int -> int = {
  let below = f28 n
  var b = buffer int
  push b below
  below + b.len
}

fn f28 n int -> int = {
  let below = f29 n
  var b = buffer int
  push b below
  below + b.len
}

fn f29 n int -> int = {
  let below = f30 n
  var b = buffer int
  push b below
  below + b.len
}

fn f30 n int -> int = {
  let below = f31 n
  var b = buffer int
  push b below
  below + b.len
}

fn f31 n int -> int = {
  let below = f32 n
  var b = buffer int
  push b below
  below + b.len
}

fn f32 n int -> int = {
  let below = f33 n
  var b = buffer int
  push b below
  below + b.len
}

fn f33 n int -> int = {
  let below = f34 n
  var b = buffer int
  push b below
  below + b.len
}

fn f34 n int -> int = {
  let below = f35 n
  var b = buffer int
  push b below
  below + b.len
}

fn f35 n int -> int = {
  let below = f36 n
  var b = buffer int
  push b below
  below + b.len
}

fn f36 n int -> int = {
  let below = f37 n
  var b = buffer int
  push b below
  below + b.len
}

fn f37 n int -> int = {
  let below = f38 n
  var b = buffer int
  push b below
  below + b.len
}

fn f38 n int -> int = {
  let below = f39 n
  var b = buffer int
  push b below
  below + b.len
}

fn f39 n int -> int = {
  let below = f40 n
  var b = buffer int
  push b below
  below + b.len
}

fn f40 n int -> int = {
  let below = f41 n
  var b = buffer int
  push b below
  below + b.len
}

fn f41 n int -> int = {
  let below = f42 n
  var b = buffer int
  push b below
  below + b.len
}

fn f42 n int -> int = {
  let below = f43 n
  var b = buffer int
  push b below
  below + b.len
}

fn f43 n int -> int = {
  let below = f44 n
  var b = buffer int
  push b below
  below + b.len
}

fn f44 n int -> int = {
  let below = f45 n
  var b = buffer int
  push b below
  below + b.len
}

fn f45 n int -> int = {
  let below = f46 n
  var b = buffer int
  push b below
  below + b.len
}

fn f46 n int -> int = {
  let below = f47 n
  var b = buffer int
  push b below
  below + b.len
}

fn f47 n int -> int = {
  let below = f48 n
  var b = buffer int
  push b below
  below + b.len
}

fn f48 n int -> int = {
  let below = f49 n
  var b = buffer int
  push b below
  below + b.len
}

fn f49 n int -> int = {
  let below = f50 n
  var b = buffer int
  push b below
  below + b.len
}

fn f50 n int -> int = {
  let below = f51 n
  var b = buffer int
  push b below
  below + b.len
}

fn f51 n int -> int = {
  let below = f52 n
  var b = buffer int
  push b below
  below + b.len
}

fn f52 n int -> int = {
  let below = f53 n
  var b = buffer int
  push b below
  below + b.len
}

fn f53 n int -> int = {
  let below = f54 n
  var b = buffer int
  push b below
  below + b.len
}

fn f54 n int -> int = {
  let below = f55 n
  var b = buffer int
  push b below
  below + b.len
}

fn f55 n int -> int = {
  let below = f56 n
  var b = buffer int
  push b below
  below + b.len
}

fn f56 n int -> int = {
  let below = f57 n
  var b = buffer int
  push b below
  below + b.len
}

fn f57 n int -> int = {
  let below = f58 n
  var b = buffer int
  push b below
  below + b.len
}

fn f58 n int -> int = {
  let below = f59 n
  var b = buffer int
  push b below
  below + b.len
}

fn f59 n int -> int = {
  let below = f60 n
  var b = buffer int
  push b below
  below + b.len
}

fn f60 n int -> int = {
  let below = f61 n
  var b = buffer int
  push b below
  below + b.len
}

fn f61 n int -> int = {
  let below = f62 n
  var b = buffer int
  push b below
  below + b.len
}

fn f62 n int -> int = {
  let below = f63 n
  var b = buffer int
  push b below
  below + b.len
}

fn f63 n int -> int = {
  let below = f64 n
  var b = buffer int
  push b below
  below + b.len
}

fn f64 n int -> int = {
  let below = n
  var b = buffer int
  push b below
  below + b.len
}

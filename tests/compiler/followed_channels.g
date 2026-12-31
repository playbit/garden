-- run: returned: 4 5 6
-- Bedrock carries a record on, so it has to know the channel inside. Each case
-- has a channel of its own, since any other path that takes the channel to
-- Bedrock would hide a lost one.
type Port = rec n int, out wchan int
fn sent p Port -> int = {
  let tx, rx = channel Port 1
  if !send tx p then return -1
  let got = try recv rx
  got.n
}
fn main = {
  print "returned: " (early 0) " " (inner 0) " " (nested 0) "\n"
}
-- A plain return in a trailing block gives the value to the block, not to the
-- function around it.
fn with n int, body (fn int -> Port) -> Port = body n
fn early n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  sent (with n {
    if it == 0 then return Port { 4, clone a }
    Port { 1, clone b }
  })
}
fn inner n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  sent (with n {
    let k = {
      if it == 0 then return Port { 5, clone a }
      1
    }
    Port { k, clone b }
  })
}
fn nested n int -> int = {
  let a, _ = channel int
  let b, _ = channel int
  sent (with n {
    let p = with it { k =>
      if k == 0 then return Port { 6, clone a }
      Port { 1, clone b }
    }
    p
  })
}

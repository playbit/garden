-- The boot harness alone receives init's private domain key. Expose two
-- genuine fs sessions to a separate guest; its negative root chooses B.
fn route input rchan std.fs.Attach, left wchan std.fs.Attach, right wchan std.fs.Attach -> int = {
  for attachment in input {
    var a = attachment
    if a.scope < 0 then {
      a.scope = -a.scope
      try send right a
    } else try send left a
  }
  0
}

-- Charge the destination's fixed tables for the capacity boundary boots.
-- run installs the final permanent root binding.
fn peer rx rchan std.fs.Attach, domain std.fs.Digest, filesystem arr 16 byte, epoch std.fs.Epoch, first int, last int = {
  use sys.fs
  var m = fs.Mount { root = rx, copydomain = domain, filesystem = filesystem, epoch = epoch, first = first, last = last }
  m.filesystem[0] = m.filesystem[0] ^ 1
  m.epoch[0] = m.epoch[0] ^ 1
  if first == 9460 then { for _ in 0..fs.GENERATIONS { push fs.history fs.Saved { } } }
  if first == 9461 then {
    for _ in 1..fs.tree.BINDINGS { push fs.tree.bindings fs.tree.Binding { } }
  }
  fs.run m std.fs.Ok
}

fn main = {
  let _, rx = endpoint sys.fs.Mount
  var m = try recv rx
  let left, a = channel std.fs.Attach 1
  let right, b = channel std.fs.Attach 1
  let _ = try spawn cell peer b m.copydomain m.filesystem m.epoch m.first m.last
  let _ = spawn coro route (clone m.root) left right
  m.root = a
  let ready = sys.fs.mount m
  sys.fs.sessions m ready
}

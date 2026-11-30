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
  if first == 9460 then { for i in 0..fs.GENERATIONS { push fs.history fs.Saved { } } }
  if first == 9461 then {
    for i in 1..fs.tree.BINDINGS { push fs.tree.bindings fs.tree.Binding { } }
  }
  fs.run m std.fs.Ok
}

fn main = {
  let boot, rx = endpoint sys.fs.Mount
  var m = try recv rx
  let owned = m.archive
  let archive = try owned
  assert recordmount archive == 0
  let left, a = channel std.fs.Attach 1
  let right, b = channel std.fs.Attach 1
  let other = try spawn peer b m.copydomain m.filesystem m.epoch m.first m.last
  var local = sys.fs.Mount { root = a, copydomain = m.copydomain, filesystem = m.filesystem, epoch = m.epoch, first = m.first, last = m.last }
  let forwarding = go route (clone m.root) left right
  sys.fs.run local std.fs.Ok
}

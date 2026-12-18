-- A retiring membership and its successor can overlap. Reuse the same
-- slot and even the same visible label for an unrelated replacement.
-- run: instances: overlap, movement, replacement, account change and sign-out passed
fn main = {
  use sys.home sys.ap.instances std.account
  var local = arr 16 byte
  local[0] = 1
  var names = instances.Names { }
  names.ids[0][0] = 2
  names.ids[1] = names.ids[0]
  names.ids[2] = local
  let first = instances.project names local 1
  assert first.count == 2
  home.data.live = true
  home.members first
  home.selectmachine 1
  let old = home.here ()
  names.ids[0] = arr 16 byte
  home.members (instances.project names local 1)
  assert home.same old (home.here ())
  names.ids[0][0] = 3
  home.members (instances.project names local 1)
  assert home.selmachine == 2 && home.same old (home.here ())
  names.ids[1][15] = 9
  home.members (instances.project names local 1)
  assert home.selected == home.PageInstances
  home.visit old
  assert home.selected == home.PageInstances
  home.selectmachine 2
  let prior = home.here ()
  home.members (instances.project names local 2)
  home.visit prior
  assert home.selected == home.PageInstances
  home.accountreply (account.packet account.STATUS 0 "alice")
  home.selectmachine 1
  let remote = home.here ()
  home.sign_in.generation = 2
  home.accountreply (account.packet account.STATUS 1 "")
  assert home.same remote (home.here ())
  home.accountreply (account.packet account.STATUS 2 "")
  assert home.data.nmachines == 1 && home.selected == home.PageInstances
  home.visit remote
  assert home.selected == home.PageInstances
  print "instances: overlap, movement, replacement, account change and sign-out passed\n"
}

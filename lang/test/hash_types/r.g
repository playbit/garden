-- at inside a generic function: the type written is a variable, which
-- only the instance's check resolves, so the hash takes the type the
-- checker left on the node.

fn peek a int, x T -> T = {
  let r = at a T
  copy r
}

fn read -> int = peek 4096 1

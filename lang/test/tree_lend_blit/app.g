fn copyout tx wchan cap Memory, m cap Memory = {
  std.blit (try map m)[0..3] (if send tx (lend m) then "abc" else "def")
}

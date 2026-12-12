-- expect: E019 temporary:1 Place lend takes a binding that owns cap Memory
-- expect: E019 part:1 Place lend takes a binding that owns cap Memory
-- expect: E019 borrowed:1 Place lend takes a binding that owns cap Memory
-- expect: E019 wrong:1 Place lend takes a binding that owns cap Memory
-- expect: E019 mixed:1 Place await a lent Memory binding on its own
type Job = rec m cap Memory
fn temporary tx wchan cap Memory = { try send tx (lend (try memcreate 4096)) }
fn part tx wchan cap Memory, j Job = { try send tx (lend j.m) }
fn borrowed tx wchan cap Memory, m ref cap Memory = { try send tx (lend m) }
fn wrong tx wchan int, x int = { try send tx (lend x) }
fn mixed m cap Memory, t task int = { let _, _ = await m, t }

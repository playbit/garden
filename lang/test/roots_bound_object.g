-- expect: ok
persist items buffer int in shared
persist total int in stats
fn observe = { print items.len total }
fn main = { let c = try spawn observe "chess" in shared stats }

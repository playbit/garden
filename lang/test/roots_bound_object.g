-- expect: ok
persist items buffer int in shared
persist total int in stats
fn observe = { print items.len total }
fn main = { let _ = try spawn cell observe "chess" in shared stats }

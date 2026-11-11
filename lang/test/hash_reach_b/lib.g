-- hash_reach_a and hash_reach_b differ only in the body of f: one.main,
-- which reaches it, has two code hashes, two.main one.

fn f x int -> int = x + 2;
fn g x int -> int = x * 2;

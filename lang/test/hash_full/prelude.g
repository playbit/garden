-- hash_full: what the full form writes with @ and what it leaves bare. nop
-- is a builtin's name, and here a root definition, which a caller's full
-- form writes as @nop.

fn id x T -> T = x;
fn nop -> int = 7;

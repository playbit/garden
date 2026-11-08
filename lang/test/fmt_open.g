-- fmt: same
-- An if is open to the right: its branches are statements, which take a
-- comma list, so one that is a field of a construction or an item before
-- a comma is parenthesized, and the rendering parses as it was written.
type Pair = rec a int, b int;
fn pick c bool -> Pair = Pair { (if c then 1 else 2), 3 };
fn both c bool -> int, int = { (if c then 1 else 2), 3; };
fn named c bool -> Pair = Pair { a = (if c then 1 else 2), b = 3 };
fn last c bool -> Pair = Pair { 3, (if c then 1 else 2) };

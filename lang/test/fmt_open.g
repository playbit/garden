-- fmt: same
-- An if is open to the right: its branches are statements, which take a
-- comma list, so one that is a field of a construction or an item before
-- a comma is parenthesized, and the rendering parses as it was written;
-- so is a block after an upper-case name, Some or a constant, which would
-- begin a construction, and one that begins the argument after it.
type Pair = rec a int, b int;
fn pick c bool -> Pair = Pair { (if c then 1 else 2), 3 };
fn both c bool -> int, int = { (if c then 1 else 2), 3; };
fn named c bool -> Pair = Pair { a = (if c then 1 else 2), b = 3 };
fn last c bool -> Pair = Pair { 3, (if c then 1 else 2) };
fn some c bool -> opt int = Some ({ let n = if c then 1 else 2; n + 1; });
fn first xs arr int -> opt int = Some ({ xs; })[0];
const N int = 3;
fn each n int, f (fn int -> bool) = { for i in 0..n { let k = f i; }; };
fn after = { each N ({ i => i > 0; }); };

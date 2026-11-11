-- hash_move_a and hash_move_b are one tree but for the namespace of Pair
-- and sum, lib there and util here: app.main's code hash is one.

type Pair = rec a int, b int;

fn sum p Pair -> int = p.a + p.b;

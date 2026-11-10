-- expect: E006 it:0 Duplicate it is a block's parameter
-- it is the implicit parameter of a block with one, so no definition has
-- the name: inside a block the two would be told apart only by types.
global it int = 7;
fn run f (fn -> int) -> int = f ();

-- A second program, and two definitions that no program reaches.

fn main = exit 0;

-- Checked as every definition is, though nothing calls it.
fn spare x int -> int = x * 3;

-- A function with an untyped parameter is checked where it is used, and
-- nothing uses this one: it is held to its syntax and no more.
fn unused x -> int = x.nofield + nothere;

-- A declaration is fine until a program reaches it.
fn later x int -> int;

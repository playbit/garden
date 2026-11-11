const FACTOR int = 3;

type Shape = enum Circle r int | Dot;

global count int = 0;

-- Its own namespace: FACTOR is lib.FACTOR.
fn scale x int -> int = x * FACTOR;

-- The parameter lib hides the namespace of lib.scale in the full form.
fn weigh lib int -> int = scale lib;

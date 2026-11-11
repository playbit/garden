-- hash_types: the code hash of a type is its structure. A and B, E and F,
-- N, P and Q, R1 and R2 have one code hash each; C, G, M and the pairs
-- A1 B1 and A2 B2 differ.

type A = rec id int, w float;
type A1 = rec x opt link A1, y opt link B1;
type A2 = rec x opt link B2, y opt link A2;
type B = rec key int, weight float;
type B1 = rec z opt link A1, w int;
type B2 = rec z opt link A2, w int;
type C = rec w float, id int;
type E = enum Up dx int | Down;
type F = enum Rise by int | Fall;
type G = enum Climb dx byte | Sink;
type M = rec n opt link M, v byte;
type N = rec n opt link N, v int;
type P = rec n opt link Q, v int;
type Q = rec n opt link P, v int;
type R1 = rec id int, w int;
type R2 = rec w int, id int;

-- A field read by name in a template: its instances read different
-- positions.
fn first x T -> int = x.id;

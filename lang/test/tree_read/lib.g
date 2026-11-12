-- A library. It has a namespace under it,
-- lib.deep.

const FACTOR int = 3;

-- A shape! Its second sentence.
type Shape = enum Circle r int | Dot;

global count int = 0;

-- Scaling
--
-- A heading's second paragraph, which a listing keeps.

-- Scales x by the factor, a sentence that
-- takes two lines. And one more.
fn scale x int -> int = x * FACTOR;

-- A record of more than three fields, which a file breaks and a listing
-- does not
type Wide = rec
  a int,
  b int,
  c int,
  d Shape;

fn widen s Shape -> Wide = Wide { a = 1, b = 2, c = scale 3, d = s };

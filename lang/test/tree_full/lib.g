const FACTOR int = 3;

type Shape = enum Circle r int | Dot;

global total Pair = Pair { 3, 4 };

fn scale x int -> int = x * FACTOR;

-- hash_rename_a and hash_rename_b are one tree but for the names Point and
-- Vec, y and yy, Box and Rect: their text hashes differ, their code hashes
-- do not.

type Point = rec x int, y int;
type Shape = enum Dot | Box w int, h int;

fn area p Point, s Shape -> int = match s { Box w h => w * h + p.x; Dot => p.y; };

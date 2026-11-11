-- hash_rename_a and hash_rename_b are one tree but for the names Point and
-- Vec, y and yy, Box and Rect: their text hashes differ, their code hashes
-- do not.

type Shape = enum Dot | Rect w int, h int;
type Vec = rec x int, yy int;

fn area p Vec, s Shape -> int = match s { Rect w h => w * h + p.x; Dot => p.yy; };

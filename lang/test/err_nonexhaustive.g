-- expect: E012 area:1 NonExhaustive Shape missing Dot
-- expect: E012 pick:1 NonExhaustive opt int missing None
-- Exhaustive match (lang.md 4): every variant has an arm.
type Shape = enum Circle r float | Rect w float, h float | Dot;
fn area s Shape -> float = match s { Circle r => 3.14 * r * r; Rect w h => w * h; };
fn pick o opt int -> int = match o { Some x => x; };

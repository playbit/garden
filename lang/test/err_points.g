-- expect: E008 sum:1 Type Mono + Mono has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 twice:1 Type Mono * int has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 ratio:1 Type Mono / Mono has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 less:1 Type Duration - Mono has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 opposite:1 Type - on Mono: a point has no opposite
-- expect: E008 apart:1 Type Mono - Wall has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 before:1 Type Mono < Wall has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 timeout:1 Type expected Mono, got Duration
-- expect: E008 moment:1 Type expected Duration, got Mono
-- expect: E008 number:1 Type expected Mono, got int
-- expect: E008 plain:1 Type Mono + int has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 count:1 Type Mono + Count has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 late:1 Type Mono < Duration has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E010 unit:1 Literal START is no unit: it is a Mono, a point, which has none
-- expect: E008 zero:1 Type Duration - Mono has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 arms:1 Type expected Mono, got Duration
-- expect: E008 Bare:0 Type a point is of a named number that is no point, got int
-- expect: E008 Deep:0 Type a point is of a named number that is no point, got Mono
-- expect: E008 Word:0 Type a point is of a named number that is no point, got str
-- expect: E008 gap:1 Type expected Mono, got Duration
-- expect: E008 back:1 Type Duration - Mono has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 single:1 Type Duration - Mono has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 rest:1 Type Mono % Duration has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 made:1 Type expected Mono, got Duration
-- expect: E008 lessmade:1 Type expected Mono, got Duration
-- expect: E008 negmade:1 Type expected Mono, got Duration
-- expect: E008 armmade:1 Type expected Mono, got Duration
-- expect: E008 passed:1 Type expected Mono, got Duration
-- expect: E008 compared:1 Type Mono < Duration has no type: a point takes its span, Duration, added or taken away, and another of it taken away or compared
-- expect: E008 SOON:1 Type expected Mono, got Duration
-- What a point refuses (lang.md 2, "Points"): two added, one scaled or
-- divided, a span with a point taken from it, a point's opposite, two
-- points of two lines apart or compared, a span where a point is wanted,
-- which is a timeout handed to a deadline, and back, a plain number as
-- one, a number that is no literal or another quantity added, a point
-- compared with a span, a point as a unit, zero less a point, a point and
-- a span as the arms of one if, a point of a plain number, of a point and
-- of no number, the difference of two returned as a point, literals with
-- a point taken from them where a point is expected of the whole, and a
-- point's remainder; and a span made a point by literals to its left where
-- a point is wanted: a sum, a difference, under a minus, an if, as an
-- argument, beside a comparison and in a constant.
type Mono = point Duration
type Wall = point Duration
type Count = int
const START Mono = 0
fn wantmono t Mono -> Mono = t
fn sum a Mono, b Mono -> Mono = a + b
fn twice a Mono -> Mono = a * 2
fn ratio a Mono, b Mono -> int = a / b
fn less a Mono -> Duration = 10sec - a
fn opposite a Mono -> Mono = -a
fn apart a Mono, w Wall -> Duration = a - w
fn before a Mono, w Wall -> bool = a < w
fn timeout a Mono -> Mono = wantmono 10sec
fn moment a Mono -> Duration = a
fn number n int -> Mono = n
fn plain a Mono, n int -> Mono = a + n
fn count a Mono, k Count -> Mono = a + k
fn late a Mono, d Duration -> bool = a < d
fn unit = { let x = 5START; }
fn zero a Mono -> Mono = 0 - a
fn arms a Mono, c bool, d Duration -> Mono = if c then a else d
type Bare = point int
type Deep = point Mono
type Word = point str
fn gap a Mono, b Mono -> Mono = a - b
fn back a Mono -> Mono = ((1 + 2) - a) + a
fn single a Mono -> Mono = (3 - a) + a
fn rest a Mono -> Mono = a % 2
fn made d Duration -> Mono = (1 + 1) + d
fn lessmade d Duration -> Mono = (5 - 3) - d
fn negmade d Duration -> Mono = -(0 + 0) + d
fn armmade d Duration, c bool -> Mono = (if c then 1 else 2) + d
fn passed d Duration -> Mono = wantmono ((1 + 1) + d)
fn compared d Duration, a Mono -> bool = a < (1 + 1) + d
const SOON Mono = (1 + 1) + 3sec

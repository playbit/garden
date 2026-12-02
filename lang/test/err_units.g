-- expect: E010 OVER:1 Literal 200tiny does not fit Tiny
-- expect: E017 A:1 Recursion A -> B -> A
-- expect: E010 part:1 Literal 46.2px is not whole: Px is int
-- expect: E010 small:1 Literal 0.5nm is not whole: Length is int
-- expect: E010 digits:1 Literal 99999999999999999999mm has more digits than a unit takes: 64 bits of them, 18 after the point
-- expect: E010 wide:1 Literal 9223372036854775807cm does not fit Length
-- expect: E008 into:1 Type expected Px, got int
-- expect: E008 other:1 Type expected Px, got Length
-- expect: E008 square:1 Type Length * Length has no type: one side is a number
-- expect: E008 under:1 Type a number / Length has no type
-- expect: E008 over:1 Type a number / Length has no type
-- expect: E008 two:1 Type expected Length, got Duration
-- expect: E008 plain:1 Type expected Length, got int
-- expect: E008 bare:1 Type cm is a unit, named after a number: 1cm
-- expect: E008 call:1 Type cm is not a function
-- expect: E007 none:1 Unresolved furlong (pending)
-- expect: E010 fun:1 Literal wantint is no unit: a unit is a constant of a number
-- expect: E010 word:1 Literal NAME is no unit: a unit is a constant of a number
-- expect: E010 count:1 Literal a count from 1 to 4294967295 takes no unit: a literal or a constant
-- expect: E010 depth:1 Literal a count from 1 to 65535 takes no unit: a literal or a constant
-- expect: E010 long:1 Literal 0.1000000000000000000001mm has more digits than a unit takes: 64 bits of them, 18 after the point
-- expect: E008 cond:1 Type a number / Length has no type
-- expect: E008 neg:1 Type a number / Length has no type
-- expect: E008 arm:1 Type a number / Length has no type
-- expect: E008 leave:1 Type a number / Length has no type
-- expect: E008 iflet:1 Type expected Length, got int
-- expect: E008 shift:1 Type expected Length, got int
-- expect: E008 sum:1 Type expected Length, got int
-- expect: E008 opted:1 Type expected opt Length, got int
-- expect: E008 joined:1 Type expected Px, got int
-- expect: E008 mirror:1 Type expected int, got Px
-- expect: E008 laundered:1 Type expected int, got Length
-- expect: E011 bound:1 Generic T is Px and int
-- expect: E013 comma:1 Discarded the values after a comma: a call's arguments are separated by spaces, statements by ";"
-- What a unit and a quantity refuse (lang.md 2, "Units"): a fraction of an
-- integer's step, a product past its range and a number of more digits
-- than a unit takes; a number where a quantity is wanted, and
-- another quantity's; the product of two, a number over one, its literals
-- in a branch, under a minus, in a match's arms or beside a return too,
-- also where a quantity is what is expected of the whole; a product of
-- literals and a plain number where a quantity is expected, which is no
-- quantity for the literals in it; and a sum with another quantity or a plain number; a
-- unit named with no number, or called; a name after a number that is
-- nothing, a function or a constant of no number; a count with a unit,
-- and a channel's depth with one; a comma after a number with a unit, which is told the
-- rule and no call to write instead; and a unit that is its own value.
type Px = int
const px Px = 1
type Tiny = i8
const tiny Tiny = 1
const OVER Tiny = 200tiny
const NAME str = "x"
const KB int = 1024
const A Length = 2B
const B Length = 3A
fn wantint n int -> int = n
fn wantpx p Px -> Px = p
fn part = { let a = 46.2px; }
fn small = { let a = 0.5nm; }
fn digits = { let a = 99999999999999999999mm; }
fn wide = { let a = 9223372036854775807cm; }
fn into n int = { let _ = wantpx n; }
fn other = { let _ = wantpx 4cm; }
fn square = { let a = 2cm * 3cm; }
fn under = { let a = 2 / 1cm; }
fn over n int = { let a = n / 1cm; }
fn two = { let _ = 1cm + 1ms; }
fn plain n int = { let _ = 1cm + n; }
fn bare = { let a = cm; }
fn call = { let a = cm 5; }
fn none = { let a = 5furlong; }
fn fun = { let a = 5wantint; }
fn word = { let a = 5NAME; }
fn count = { let xs = arr 4mm int; }
fn depth = { let tx, rx = channel int 4KB; drop tx; drop rx; }
fn long = { let a = 0.1000000000000000000001mm; }
fn cond c bool = { let a = (if c then 2 else 5) / 1cm; }
fn neg t Length -> Length = -(1 + 2) / t * 1mm
fn arm o opt int, t Length -> Length = (match o { Some _ => 10; None => 20 }) / t * 1mm
fn leave c bool, t Length -> Length = (if c then 2 else return 0mm) / t * 1mm
fn iflet o opt int, n int -> Length = (if let _ = o then 2 else 3) * n
fn shift n int -> Length = (1 + 4) * n
fn sum n int -> Length = ((1 + 2) + n) * 2
fn opted n int -> opt Length = n + 3
fn joined c bool, n int, k Px -> Px = if c then k else n
fn mirror c bool, n int, k Px -> Px = if c then n else k
fn laundered t Length, c bool, n int, u Length -> Length = t * (if c then n else u)
fn same a T, b T -> T = a
fn bound n int, k Px -> Px = same k n
fn comma = { print 5mm, 2cm; }

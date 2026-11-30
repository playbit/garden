-- expect: ok
-- run: 46 35 7 500
-- run: 6 4096 -5 2500000
-- run: 0.75 3600 8
-- run: 15000 true 3
-- run: 7 5 2000 18
-- run: -3600 7 2 true
-- run: 24 7 4096 1024 200
-- Units (lang.md 2, "Units"): a constant of a number directly after a
-- number is that many of it, folded. A named number is a quantity: the
-- prelude's Length counts nanometres, so 12.2cm and 122.0mm are one value
-- and an inch and a foot whole ones, a number scales a Length, two Lengths
-- divide into a number, and this text's Px, a Length, a Duration and a
-- FileSize are four types. What scales
-- a quantity is a number wherever its literals stand, in a branch or a
-- block too, and such a branch scaled by a literal is still the named
-- number its place expects, a Count. So are a match's arms and a minus
-- over parentheses, beside a quantity and with no quantity near, where
-- numbers that are no named ones are typed as they were before units.
-- A sum of literals beside a named number inside a product is that
-- named number, and literals where an opt of one is expected are it.
-- A float unit takes any digits. A constant of
-- a plain number is a unit too, KB, and one of a float multiplies as floats
-- do. A local named like a unit hides nothing after a number.
type Px = int
const px Px = 1
type Angle = float
const turn Angle = 1
const quad Angle = 0.25turn
const KB int = 1024
const PAGE int = 4KB
const HOUR Duration = 60 * 60 * 1sec
const FRAME Duration = 2.5ms
fn area w Length, h Length -> int = (w / 1mm) * (h / 1mm)
fn half d Length -> Length = d / 2
fn later t Duration, d Duration -> Duration = t + d
fn part t Duration, c bool -> Duration = t / (if c then 2 else 5) + (if c then 2 else 3) * 1ms
type Count = int
const FAR Angle = 100000000000000000000turn
fn pick c bool, n Count -> Count = (if c then 2 else 3) * 4 + (if c then n else 3) * { 2 }
const BACK Duration = -(60 * 60) * 1sec
fn sums k Count, c bool -> Count = ((1 + 2) + k) * 2 + 2 * ((if c then 7 else 8) + k)
fn maybe c bool -> opt Count = if c then 2 * 3 + 1 else None
fn arms o opt int, t Duration -> Duration = t / (match o { Some v => 2; None => 5 }) + (match o { Some v => 2; None => 5 }) * 1ms
fn tenth o opt int -> Count = 10 / (match o { Some v => 2; None => 5 }) + -(1 + 2) * 1
fn plain c bool, o opt int -> bool = (if c then 1.5 else 2.5) < (match o { Some v => 2; None => 5 }) && { 1.5 } < -(1 - 3)
fn asint n int -> int = n
fn doubled k Count -> int = k * 2
fn main = {
  assert 12.2cm == 122.0mm
  assert 1inch == 2.54cm
  assert 1500us == 1.5ms
  let w = 46px
  let d = 3 * 1cm + 5mm
  let n = 7
  let total = n * 1cm
  print (int w) " " (d / 1mm) " " (total / 1cm) " " (half 1m / 1mm) "\n"
  print (area 2mm 3mm) " " PAGE " " (-5mm / 1mm) " " (int FRAME) "\n"
  print (float 3quad) " " (HOUR / 1sec) " " (trunc (2turn / 1quad)) "\n"
  let ms = 3
  let deadline = later 5sec (10 * 1sec)
  print (deadline / 1ms) " " (deadline > 14sec && deadline % 1sec == 0ns) " " ms "\n"
  print (part 10ms true / 1ms) " " (part 10ms false / 1ms) " " (1ms * { 2 } / 1us) " " (int (pick true 5)) "\n"
  print (BACK / 1sec) " " (arms None 10ms / 1ms) " " (int (tenth (Some 1))) " " (plain true None) "\n"
  assert 1foot == 304.8mm
  assert 1km == 1000000000000nm
  assert 1.5hour == 90minute
  -- A quantity is read as the number it is where a number is wanted: an
  -- argument, an index, a result.
  var cells = arr 4 int
  cells[2px] = asint 46px
  assert cells[2] == 46 && doubled 4 == 8
  -- byte is the prelude's unit after a number, and the type and the
  -- conversion everywhere else.
  var two = arr 2 byte
  two[0] = byte (2byte / 1byte + 63)
  assert two[0] == 65
  if let m = maybe true then print (int (sums 1 true)) " " (int m) " " (4KiB / 1byte) " " (1TiB / 1GiB) " " (2m / 1cm) "\n"
  exit 0
}

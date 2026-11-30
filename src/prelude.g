-- The root namespace, the prelude: the definitions every program has
-- (docs/lang.md 2, "Namespaces and files"), which are the printers that
-- print expands to, the App record, Duration, Length and FileSize with
-- their units, and MonoTime.

-- The size of print's buffer. Decision: a page, SYS_PAGE_SIZE of
-- cell/sys.h, since one WRITE carries up to a page from RAM and cell_write
-- bounces more through a page anyway.
const PRINT_PAGE int = 4096

fn digit d int -> byte = "0123456789"[d]
fn printbool b bool = if b then printbytes "true" else printbytes "false"

-- print's buffer (docs/lang_plan.md 2, A6e). The definitions of the root
-- namespace are the prelude, the library every program has: a name resolves
-- here from every namespace (docs/lang.md 2). print evaluates its
-- arguments, then formats each into printbuf, a string or view appended as
-- it is, a number or bool through printint, printuint, printfloat or
-- printbool by the argument's type, widened in the emitted C
-- (lang/ccall.c), and ends with printflush: one write of the text, so one
-- WRITE and one doorbell for the whole print, whose output is one piece
-- (lang.md 4). A print of literals alone never comes here: it is a write
-- of their one literal. A fixed-size global is static data in RAM
-- (lang.md 3), so the write takes its address straight. Nothing in the
-- printers needs a data stack: a digit buffer is an arr n byte, and a string
-- literal indexed is the digit table.
global printbuf arr PRINT_PAGE byte

-- A text longer than the buffer is written a page at a time as the buffer
-- fills, a loop bounded by the text's length: nothing is lost or cut.
fn printbyte c byte = {
  if printlen == PRINT_PAGE then printflush ()
  printbuf[printlen] = c
  printlen = printlen + 1
}

fn printbytes s str = { for c in s { printbyte c } }

-- Decision: a float prints with six decimals, trailing zeros trimmed to
-- one, when its magnitude is below 9e12, its integer part alone below
-- 9e18, and as "big" beyond that; "nan" for a NaN.
fn printfloat x float = {
  if x != x then {
    printbytes "nan"
    return
  }
  var y = x
  if y < 0 then {
    printbytes "-"
    y = -y
  }
  if y < 9000000000000 then {
    let scaled = trunc (y * 1000000)
    printint (scaled / 1000000)
    printfrac scaled
    return
  }
  if y < 9000000000000000000 then {
    printint (trunc y)
    return
  }
  printbytes "big"
}

fn printflush = {
  if printlen > 0 then {
    write printbuf[0..printlen]
    printlen = 0
  }
}

-- The six decimals of a float below 9e12: the scaled integer's low digits,
-- zero-padded, trailing zeros trimmed to one.
fn printfrac scaled int = {
  var buf = arr 6 byte
  var f = scaled % 1000000
  var i = 6
  loop {
    i = i - 1
    buf[i] = digit (f % 10)
    f = f / 10
    if i == 0 then break
  }
  var n = 6
  while n > 1 && buf[n - 1] == 48 { n = n - 1 }
  printbytes "."
  printbytes buf[0..n]
}

fn printint n int = {
  var buf = arr 20 byte
  var i = 20
  var m = n
  if n < 0 then printbytes "-"
  loop {
    let d = m % 10
    i = i - 1
    buf[i] = digit (if d < 0 then -d else d)
    m = m / 10
    if m == 0 then break
  }
  printbytes buf[i..20]
}

global printlen int

fn printuint n u64 = {
  var buf = arr 20 byte
  var i = 20
  var m = n
  loop {
    i = i - 1
    buf[i] = udigit (m % 10)
    m = m / 10
    if m == 0 then break
  }
  printbytes buf[i..20]
}

-- A u64 digit is not an int, so it is matched rather than indexed.
fn udigit d u64 -> byte = if d == 0 then 48 else if d == 1 then 49 else if d == 2 then 50 else if d == 3 then 51 else if d == 4 then 52 else if d == 5 then 53 else if d == 6 then 54 else if d == 7 then 55 else if d == 8 then 56 else 57

-- An app: a program a person or an agent picks from a list (docs/source.md
-- 11), a compositor's client, and what the list shows of it. A constant of
-- this type names one; the graph's app index holds each, folded.
type App = rec name buffer 64 byte, about buffer 256 byte, main prog std.scene.Msg

-- A span of time in nanoseconds, the step of clock and walltime. A number
-- becomes a Duration by its unit, 5ms or n * 1ns, and leaves it by a
-- division, t / 1ms (docs/lang.md 2, "Units"). The name Time is left for a
-- point in time.
type Duration = int

const ns Duration = 1
const us Duration = 1000ns
const ms Duration = 1000us
const sec Duration = 1000ms
const minute Duration = 60sec
const hour Duration = 60minute

-- A reading of the cell's own clock: a moment on a line that never goes
-- back and whose start is not said, so it means something only beside
-- another reading of the same cell. Two readings differ by a Duration, and
-- a Duration from a reading is a reading: a deadline is now + 10sec, and
-- due when now >= deadline (docs/lang.md 2, "Points"). What is stored or
-- sent to another cell is no MonoTime.
type MonoTime = point Duration

-- A length in nanometres, so that an inch and a foot are whole: an int
-- reaches 9.2 million kilometres.
type Length = int

const nm Length = 1
const um Length = 1000nm
const mm Length = 1000um
const cm Length = 10mm
const m Length = 1000mm
const km Length = 1000m
const inch Length = 25.4mm
const foot Length = 12inch

-- The size of a file or of memory in bytes. The units are the binary ones,
-- 1024 of the one before.
type FileSize = int

const byte FileSize = 1
const KiB FileSize = 1024byte
const MiB FileSize = 1024KiB
const GiB FileSize = 1024MiB
const TiB FileSize = 1024GiB

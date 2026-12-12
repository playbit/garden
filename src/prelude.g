-- The root namespace, the prelude: the definitions every program has
-- (docs/lang.md 2, "Namespaces and files"), which are the printers that
-- print expands to, the App record, Duration, Length and FileSize with
-- their units, MonoTime, and the declarations of the builtins.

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
    let scaled = int (y * 1000000)
    printint (scaled / 1000000)
    printfrac scaled
    return
  }
  if y < 9000000000000000000 then {
    printint (int y)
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
fn udigit d u64 -> byte = match d {
  0 => 48
  1 => 49
  2 => 50
  3 => 51
  4 => 52
  5 => 53
  6 => 54
  7 => 55
  8 => 56
  _ => 57
}

-- An app: a program a person or an agent picks from a list (docs/source.md
-- 11), a compositor's client, and what the list shows of it. A constant of
-- this type names one; the graph's app index holds each, folded.
type App = rec name buffer 64 byte, about buffer 256 byte, main prog std.scene.Msg

-- A span of time in nanoseconds, the step of a MonoTime and of walltime. A
-- number becomes a Duration by its unit, 5ms or n * 1ns, and leaves it by a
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

-- The compiler checks root builtin declarations against its signature
-- table in lang/sys.c. A namespace may define a function with the same
-- name. Device functions are declared in their standard namespaces.
-- For special forms and numeric conversions, see docs/lang.md section 2,
-- "The ABI, generated".

-- Writes bytes to the console.
fn write bytes str

-- Ends this cell with the status code. It does not return.
fn exit code int

-- The monotonic clock: a reading of this cell's own clock, whose start is
-- not said. Subtract two readings for the Duration between them, and add a
-- Duration to one for a deadline. It does not say the date: walltime does.
fn monotime -> MonoTime

-- The wall clock from the supervisor, in nanoseconds since 1970 UTC. It can
-- step when the host's clock is set.
fn walltime -> int

-- Fills dst, 1 to 256 bytes, with cryptographic random bytes.
-- False leaves dst untouched.
fn randombytes dst view byte -> bool

-- Does nothing in the supervisor and gives 0. Reading the result makes the
-- call synchronous.
fn nop -> int

-- The architectural counter, read from its register. It counts cpuHz () a
-- second.
fn cpuTicks -> int

-- The architectural timer frequency in ticks per second.
fn cpuHz -> int

-- Makes a Memory object of size bytes, a positive whole number of pages.
-- None for a size that is not one, or when memory, the cell's share or its
-- capability slots are used up.
fn memcreate size int -> opt cap Memory

-- The size of the Memory object in bytes, without mapping it. A negative
-- supervisor error for a handle that is not valid.
fn memsize m cap Memory -> int

-- Copy up to 65536 bytes at offset without mapping the object. False on a
-- refused range or insufficient rights. A refused copy leaves its target intact.
fn memread m cap Memory, offset int, dst view byte -> bool

fn memwrite m cap Memory, offset int, src str -> bool

-- Map the Memory object's bytes. Calls on one handle reuse its window.
-- map T m asks for writable plain elements and returns opt view T.
-- map slice T m borrows them read-only and returns an empty slice on failure.
-- Both typed forms require a whole number of elements.
fn map m cap Memory -> opt view byte

-- Sends bytes on a channel to another cell, with None or a gift: a
-- Memory capability, of which a READ clone goes, or a channel's sending
-- handle, passed bare, which moves, so that the message brings the place
-- its answer goes to. False when the direction is closed, the peer's
-- queue is full, a device write failed, a port was sent an empty message
-- or sv will not carry the handle. Also false when a new pending send
-- would exceed the cell's limit.
fn sendraw ch cap Channel, bytes str, gift opt cap Any -> bool

-- The bytes of a flat value without handles, copied: the inverse of decode.
fn encode v T -> arr byte

-- Writes the flat value v, which holds no handles, into bytes at offset
-- off. Out of bounds ends the cell.
fn store bytes view byte, off int, v T

-- Poll incoming events and let ready coroutines run.
fn yield

-- Takes a Space capability with READ, WRITE and DUPLICATE as the archive the
-- record calls below use. 0, or a negative error that leaves the archive as
-- it was.
fn recordmount space cap Space -> int

-- Makes the one unpublished record of the archive, the stage: size zero
-- bytes, up to 512 MiB. 0 or a negative error.
fn recordstage size int -> int

-- Write a range to private growable edit slot 0..33. A refused write can
-- poison that edit. Discard it with recordadopt slot 0.
fn recordedit slot int, off int, bytes str -> int

-- Read a range of a private edit before adoption. 0 or a negative error.
fn recordeditread slot int, off int, dst view byte -> int

-- Move an edit into the single stage at the given logical record size.
-- A positive size must include every byte written to the edit.
-- Size zero abandons the edit and retires its checkpointed extents.
fn recordadopt slot int, size int -> int

-- Copies bytes into the stage at offset off. 0 or a negative error.
fn recordwrite off int, bytes str -> int

-- Copies into dst from offset off of the stage, for an empty key, or of the
-- record with the 32-byte key. The record's length or a negative error.
fn recordread key str, off int, dst view byte -> int

-- The SHA-256 of size bytes at offset off of the stage or of a record, named
-- as recordread names it, after the record's length or a negative error.
fn recordhash key str, off int, size int -> int, arr 32 byte

-- Hash up to one block per call. Start with 40 zero bytes. The result is
-- the cumulative byte count, with the final SHA-256 in state[0..32].
fn recordhashstep slot int, key str, off int, size int, state view byte -> int

-- Ends the stage. A 32-byte key publishes it and its index entry under
-- that key with a commit that is durable when the call returns, and gives
-- the commit's generation, which is above 0, or a negative error for a
-- duplicate key or a failure of the store. An empty key discards the stage
-- and gives 0. The stage is gone in each of these cases. A key of another
-- length, or a call with no stage, gives a negative error and leaves the
-- stage as it was.
fn recordfinish key str -> int

-- As recordfinish, with an ordinary local commit, which is not yet durable
-- when the call returns: the commit's generation, above 0, for a 32-byte
-- key, 0 for an empty one, or a negative error.
fn recordpublish key str -> int

-- Synchronously retire the record and its owned extents. Another live grant
-- returns Busy. Its key can be sealed again after retirement.
fn recorddrop key str -> int

-- Preserve a record primitive on a disk reservation refusal (-9) while enabled.
-- Restore the returned mode before yielding.
fn recordretry enable int -> int

-- A capability for another cell to map the record with the 32-byte key
-- through, with READ and TRANSFER alone, after the record's size, which is
-- negative for a record kept as extents. With no capability, a negative
-- error.
fn recordgrant key str -> int, opt cap Space

-- Maps the record that space names, as recordgrant gave it with size: its
-- bytes from byte 64 on, read-only, loaded as they are read and shared with
-- every cell that maps them. They stay mapped until the cell ends, and the
-- call takes the capability. 0 and the bytes, or a negative error and none.
fn recordmap space cap Space, size int -> int, str

-- The SHA-256 of bytes.
fn sha256 bytes str -> arr 32 byte

-- Sends v on the channel and waits until a receiver takes it or a buffer
-- has room, including across cells. False when the direction is closed,
-- the supervisor refuses the message or its handles, or a new pending
-- send would exceed the cell's limit. A canceled coroutine sends only
-- if it can complete immediately (docs/lang.md 4, "Channels across cells").
fn send ch wchan T, v T -> bool

-- Waits for the next value of the channel. None once the last writer has
-- dropped its end and what was buffered is read. In a cancelled coroutine
-- it gives None without waiting, and a value can still arrive for a later
-- recv (docs/lang.md 4).
fn recv ch rchan T -> opt T

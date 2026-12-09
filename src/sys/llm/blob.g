-- sys.llm.blob: the model's bytes, read from its blob in Garden's
-- filesystem (docs/llm_plan.md, steps 10 and 11). open takes a session
-- of the blob, as init's payload grant gives one (fsclient= with
-- fspayload=). A read is served from a window of the blob held here; one
-- outside it fills the window anew from the read's offset on, with one
-- std.fs.maprange and memreads of CHUNK bytes. The header is read in
-- order and the weights in runs of a window, so the window moves forward
-- and each byte comes from sys.fs about once. A cell reads one blob: the
-- session and the window are globals.

-- memread's bytes at most a call.
const CHUNK int = 65536

-- The window: the blob's bytes from start on, count of them, at most a
-- range's, std.fs.WINDOW.
global window arr std.fs.WINDOW byte

global start int
global count int

-- The blob's length in bytes, as the last range's descriptor says.
global length int

-- The session the reads go over, which open took.
global session std.fs.Session

-- Takes a session of a blob and fills the window with its first bytes.
-- sys.fs checks the blob's descriptor at the open and the store checks
-- each block where it is read, so the first range comes without a pass
-- over the whole blob. The range's status: Ok, or why the blob cannot be
-- read.
fn open s std.fs.Session -> std.fs.Status = {
  session = s
  length = 0
  fill 0
}

-- The blob's length in bytes.
fn size -> int = length

-- The bytes of the window from offset on, which a read there is given
-- without the window filled anew; 0 for an offset outside it. A reader
-- of a long run reads this many next, so that each byte comes from sys.fs
-- once.
fn held offset int -> int = if offset < start || offset >= start + count then 0 else start + count - offset

-- The blob's bytes from offset on, n of them, n at most std.fs.WINDOW: a
-- slice of the window, valid until the next read, which may fill the
-- window anew. A read outside the blob, or one sys.fs refuses, ends the
-- cell.
fn read offset int, n int -> str = {
  if offset < 0 || n < 0 || n > std.fs.WINDOW || offset > length - n then fail "a read outside the blob" offset
  if offset < start || offset - start > count - n then {
    if fill offset != std.fs.Ok || count < n then fail "a range sys.fs refused" offset
  }
  window[offset - start..offset - start + n]
}

-- Little-endian numbers at an offset of the blob.
fn u32at offset int -> u32 = load u32 (read offset 4) 0

fn u64at offset int -> u64 = load u64 (read offset 8) 0
fn i32at offset int -> i32 = load i32 (read offset 4) 0
fn f32at offset int -> f32 = load f32 (read offset 4) 0

-- Fills the window with the blob's bytes from offset on, as many as one
-- range holds, and gives the range's status. The window is empty until
-- the range is in it.
fn fill offset int -> std.fs.Status = {
  use std.fs
  count = 0
  var r = fs.maprange (ref session) (fs.any ()) offset fs.WINDOW
  if r.status != fs.Ok then return r.status
  length = load int r.info.descriptor 8
  if let m = r.memory then {
    var p = 0
    while p < r.count {
      let end = if r.count - p < CHUNK then r.count else p + CHUNK
      if !memread m p window[p..end] then return fs.Damaged
      p = end
    }
  }
  start = offset
  count = r.count
  fs.Ok
}

-- Ends the cell with why and the offset of the read.
fn fail why str, offset int = {
  print "sys.llm.blob: " why " at " offset " of " length " bytes\n"
  panic why
}

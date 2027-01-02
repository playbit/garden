-- One cell per document. The caller chooses the file and delegates a
-- session rooted there. Names never participate in a read or a save.
-- The texts here grow with the file.
const LIMIT int = std.ui.edit.TEXT

global target std.fs.FileRef
-- The field's text, with room after it for what is typed next (room).
global text buffer byte

global field std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }
global loaded bool
global saved Kept
global revision std.fs.Token

-- A rejected body also has a revision. Wait from that version so a
-- repair can wake us without repeatedly reading the rejected bytes.
global seen opt std.fs.Token

-- Keep the version offered for comparison separate from both the
-- editable field and the base used by Save.
global incoming Kept

global newer std.fs.Token
global changed bool
global offer int

-- The file can have several saved versions, and none of them is its text.
-- Whoever showed them to a person gives the one to begin from, and the
-- revision that has exactly those. joins says that the text on offer is such
-- a one, and joined that the field began from it. Only a save settles the
-- versions, so an untouched text is a draft too until then.
type Version = rec revision std.fs.Token, size int, text opt cap Memory

global joins bool
global joined bool

-- A text that another takes the place of. Its memory grows and stays, since a
-- block that the kit calls may not shrink what it did not make.
type Kept = rec len int, bytes buffer byte

fn put k ref Kept, s str = {
  for i in 0..s.len { if i < k.bytes.len then k.bytes[i] = s[i] else push k.bytes s[i] }
  k.len = s.len
}

fn of k ref Kept -> str = k.bytes[0..k.len]

-- Room for a text of n bytes, or of LIMIT.
fn room n int = { while text.len < n && text.len < LIMIT { push text 0 } }

-- Another number after each change of the text.
fn stamp -> int = std.ui.edit.edits + int field.version

-- Whether the text is another than saved. It is asked several times a frame,
-- so the texts are compared once after a change. saved's changes set compared
-- to -1.
global compared int = -1

global differs bool

fn dirty -> bool = {
  if !loaded || joined then return loaded
  if compared != stamp () then {
    differs = !std.ap.equal (of (ref saved)) text[0..field.len]
    compared = stamp ()
  }
  differs
}

-- Where the text on offer first differs from the draft.
fn apart -> int = {
  let n = std.ui.min incoming.len field.len
  for i in 0..n { if incoming.bytes[i] != text[i] then return i }
  n
}

fn take version ref Version -> std.fs.Status = {
  use std.fs
  let size = version.size
  let held = version.text
  let text = if let memory = held then memory else return fs.Invalid
  if size < 0 || size > LIMIT then return fs.Full
  var bytes = zeros size
  if !copied text bytes then return fs.Unavailable
  if !plain bytes then return fs.Invalid
  offered version.revision bytes
  joins = true
  changed = true
  if !loaded then accept ()
  fs.Ok
}

-- The most bytes thpos one memread or memwrite copies.
const PIECE int = 65536

fn copied memory cap Memory, data view byte -> bool = {
  var pos = 0
  while pos < data.len {
    let end = std.ui.min data.len (pos + PIECE)
    if !memread memory pos data[pos..end] then return false
    pos = end
  }
  true
}

fn zeros n int -> buffer byte = {
  var bytes = buffer byte
  for _ in 0..n { push bytes 0 }
  bytes
}

fn offered revision std.fs.Token, bytes str = {
  offer = offer + 1
  newer = revision
  put (ref incoming) bytes
}

-- Check each line against the kit's text rules before ui.set. This
-- works even before a multi-line field is bound for the first time.
fn plain data str -> bool = {
  var start = 0
  for i in 0..data.len {
    if data[i] == 10 then {
      if !std.ui.edit.holds data[start..i] then return false
      start = i + 1
    }
  }
  std.ui.edit.holds data[start..data.len]
}

-- Two people can save the same bytes. That leaves one text. The file's own
-- description can be of any of its heads, so every head is compared.
fn alone s ref std.fs.Session, file std.fs.Result -> std.fs.Status = {
  var i = 0
  loop {
    use std.fs
    let status, head = fs.head s file.file i
    if status == fs.End then return fs.Ok
    if status != fs.Ok then return status
    if !std.ap.equal head.descriptor[32..64] file.info.descriptor[32..64] then return fs.Conflict
    i = i + 1
  }
}

fn read s ref std.fs.Session, file std.fs.Result, data view byte -> std.fs.Status = {
  use std.fs
  let info = file.info
  if info.file != target.file || !std.ap.equal info.filesystem target.filesystem then return fs.CrossFilesystem
  if info.alias then return fs.Invalid
  if !fs.hasblob info then return fs.Invalid
  let one = alone s file
  if one != fs.Ok then return one
  var offset = 0
  while offset < data.len {
    let n = std.ui.min (data.len - offset) fs.WINDOW
    var part = fs.maprange s file.file offset n
    if part.status != fs.Ok then return part.status
    let held = part.memory
    let memory = if let m = held then m else return fs.Damaged
    if part.count <= 0 || part.count > n || !copied memory data[offset..offset + part.count] then return fs.Damaged
    offset = offset + part.count
  }
  if plain data then fs.Ok else fs.Invalid
}

-- A merge can publish a revision before its bytes. Check retries
-- those bytes. Keep watching for the next revision in the meantime.
-- Only the first load is unconditional. The window must process
-- input queued against the old field before replacing its text.
fn refresh s ref std.fs.Session -> std.fs.Status = {
  use std.fs
  seen = None
  let file = fs.lookup s target.file
  if file.status == fs.Unavailable && file.info.file == target.file && std.ap.equal file.info.filesystem target.filesystem && !fs.same file.info.revision (fs.any ()) then seen = Some file.info.revision
  if file.status != fs.Ok then return file.status
  seen = Some file.info.revision
  if joins && fs.same newer file.info.revision then return (fs.close s file.file 0 { }).status
  let size = load int file.info.descriptor 8
  let fits = size >= 0 && size <= LIMIT
  var bytes = zeros (if fits then size else 0)
  let status = if size < 0 then fs.Damaged else if !fits then fs.Full else read s file bytes
  let closed = fs.close s file.file 0 { }
  if status != fs.Ok then return status
  if closed.status != fs.Ok then return closed.status
  offered file.info.revision bytes
  joins = false
  changed = !fs.same revision newer
  if !loaded then accept ()
  fs.Ok
}

-- How many times saved became a text that was read from the file.
global taken int

-- After comparison, keeping the draft advances the conditional base
-- only to the version shown. A third writer can still win the race.
fn keep = {
  taken = taken + 1
  revision = newer
  put (ref saved) (of (ref incoming))
  compared = -1
  joined = joins
  changed = false
}

fn accept = {
  keep ()
  room saved.len
  assert std.ui.set (ref field) text (of (ref saved))
  loaded = true
}

-- The text as the body of the file that is being written.
fn body s ref std.fs.Session, file std.fs.Token -> std.fs.Status = {
  use std.fs
  if field.len == 0 then return fs.Ok
  let made = memcreate ((std.ui.min field.len PIECE + 4095) / 4096 * 4096)
  let memory = if let m = made then m else return fs.Unavailable
  var offset = 0
  while offset < field.len {
    let n = std.ui.min (field.len - offset) PIECE
    if !memwrite memory 0 text[offset..offset + n] then return fs.Unavailable
    let status, count = fs.writememory s file offset (clone memory) n
    if status != fs.Ok then return status
    if count != n then return fs.Damaged
    offset = offset + n
  }
  fs.Ok
}

fn save s ref std.fs.Session -> std.fs.Status = {
  use std.fs
  if !loaded then return fs.Invalid
  if changed then return fs.Conflict
  if !dirty () then return fs.Ok
  let id = std.session.request ()
  if id.client == 0 then return fs.Unavailable
  let writer = fs.replace s target revision
  if writer.status != fs.Ok then return writer.status
  let wrote = body s writer.file
  if wrote != fs.Ok then {
    let _ = fs.close s writer.file fs.DISCARD ({ })
    return wrote
  }
  let result = fs.close s writer.file fs.SYNC id
  if result.status != fs.Ok then return result.status
  revision = result.info.revision
  seen = Some revision
  joins = false
  joined = false
  put (ref saved) text[0..field.len]
  compared = -1
  fs.Ok
}

-- One cell per document. The caller chooses the file and delegates a
-- session rooted there. Names never participate in a read or a save.
const LIMIT int = 4096

global target std.fs.FileRef
global text arr LIMIT byte
global field std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI }
global loaded bool
global saved buffer LIMIT byte
global revision std.fs.Token

-- A rejected body also has a revision. Wait from that version so a
-- repair can wake us without repeatedly reading the rejected bytes.
global seen opt std.fs.Token

-- Keep the version offered for comparison separate from both the
-- editable field and the base used by Save.
global incoming buffer LIMIT byte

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

fn dirty -> bool = loaded && (joined || !std.ap.equal saved text[0..field.len])

fn take version ref Version -> std.fs.Status = {
  use std.fs
  var bytes = arr LIMIT byte
  let size = version.size
  let held = version.text
  let text = if let memory = held then memory else return fs.Invalid
  if size < 0 || size > LIMIT then return fs.Full
  if size > 0 && !memread text 0 bytes[0..size] then return fs.Unavailable
  if !plain bytes[0..size] then return fs.Invalid
  offered version.revision bytes[0..size]
  joins = true
  changed = true
  if !loaded then accept ()
  fs.Ok
}

fn offered revision std.fs.Token, bytes str = {
  offer = offer + 1
  newer = revision
  trim incoming
  for b in bytes { push incoming b }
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
    let status, count = fs.read s file.file offset data[offset..data.len]
    if status != fs.Ok then return status
    if count <= 0 then return fs.Damaged
    offset = offset + count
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
  var bytes = arr LIMIT byte
  let status = if size < 0 then fs.Damaged else if size > LIMIT then fs.Full else read s file bytes[0..size]
  let closed = fs.close s file.file 0 { }
  if status != fs.Ok then return status
  if closed.status != fs.Ok then return closed.status
  offered file.info.revision bytes[0..size]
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
  saved = incoming
  joined = joins
  changed = false
}

fn accept = {
  keep ()
  assert std.ui.set (ref field) text saved
  loaded = true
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
  var offset = 0
  while offset < field.len {
    let status, count = fs.write s writer.file offset text[offset..field.len]
    if status != fs.Ok || count <= 0 || count > field.len - offset then {
      let _ = fs.close s writer.file fs.DISCARD ({ })
      return if status == fs.Ok then fs.Damaged else status
    }
    offset = offset + count
  }
  let result = fs.close s writer.file fs.SYNC id
  if result.status != fs.Ok then return result.status
  revision = result.info.revision
  seen = Some revision
  joins = false
  joined = false
  trim saved
  for b in text[0..field.len] { push saved b }
  fs.Ok
}

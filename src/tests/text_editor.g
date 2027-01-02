-- A second program receives the selected file and two test channels.
-- The supplier keeps a separate session and can change the namespace.
const CLOCK str = "Settings/Clock"

const INITIAL str = "offset_minutes = 60\n"
const OTHER str = "offset_minutes = 120\n"
const DRAFT str = "offset_minutes = -30\n"
const BROKEN str = "offset_minutes = ?\n"
const ICON str = "Weather station/display/icon.svg"
const ORANGE str = "<svg xmlns=\"http://www.w3.org/2000/svg\"><circle r=\"9\" fill=\"#f80\"/></svg>"
const BLUE str = "<svg xmlns=\"http://www.w3.org/2000/svg\"><circle r=\"9\" fill=\"#08f\"/></svg>"

type Client = rec child opt cell, command wchan guest.Step, done rchan bool

fn open root ref std.fs.Root, file std.fs.FileInfo, outside int -> Client = {
  let command, input = channel guest.Step
  let reply, done = channel bool
  let grant = fs_namespace.delegated root file.file
  let target = std.fs.FileRef { file.filesystem, file.file }
  let child = try spawn prog guest.main guest.Start { grant, target, outside, input, reply }
  Client { Some child, command, done }
}

fn step c ref Client, action guest.Step = {
  try send c.command action
  assert try recv c.done
}

const LONG int = 3000000

fn letter i int -> byte = if i % 80 == 79 then 10 else byte (97 + i % 7)

fn fill s ref std.fs.Session, file std.fs.Token, size int = {
  use std.fs
  let memory = try memcreate 1048576
  let bytes = try map memory
  var offset = 0
  while offset < size {
    let n = std.ui.min (size - offset) bytes.len
    for i in 0..n { bytes[i] = letter (offset + i) }
    let status, count = fs.writememory s file offset (clone memory) n
    assert status == fs.Ok && count == n
    offset = offset + n
  }
}

fn finish running Client = {
  var c = running
  let child = c.child
  drop c
  assert try await try child == 0
}

-- An edit after comparison must win even if the editor keeps its draft.
fn main tx wchan std.fs.Attach = {
  use std.fs std.ap
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let clock = fs_client.save (ref s) CLOCK INITIAL 1
  let icon = fs_client.save (ref s) ICON ORANGE 2
  var art = open (ref root) icon clock.file
  step (ref art) guest.Paint
  let image = fs_moves.reader (ref s) ICON
  assert image.info.file == icon.file && !fs.same image.info.revision icon.revision
  var bytes = arr fs.CHUNK byte
  let status, n = fs.read s image.file 0 bytes
  assert status == fs.Ok && ap.equal bytes[0..n] BLUE
  assert ap.equal image.info.descriptor[32..64] (sha256 BLUE)
  fs_namespace.release (ref s) image.file
  fs_client.save (ref s) ICON "bad\r\n" 10
  step (ref art) guest.InvalidText
  let large = fs_client.opened (ref s) ICON fs.WRITE (fs.any ())
  fill (ref s) large sys.text_editor.document.LIMIT
  fs_client.put (ref s) large sys.text_editor.document.LIMIT "!"
  fs_client.closeok (ref s) large fs.SYNC 11
  step (ref art) guest.TooBig
  finish art
  print "text editor: Weather station icon replaced by identity, refused CRLF and 4194305 bytes\n"
  let long = fs_client.opened (ref s) "Long" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  fill (ref s) long LONG
  let made = fs_client.closeok (ref s) long fs.SYNC 12
  var writer = open (ref root) made icon.file
  step (ref writer) guest.Large
  let whole = fs_moves.reader (ref s) "Long"
  assert load int whole.info.descriptor 8 == LONG + 1
  for part in 0..3 {
    let start = part * (LONG / 2 - 2)
    var near = arr 4 byte
    let _, count = fs.read s whole.file start near
    assert count >= 4 || part == 2
    for i in 0..count { assert near[i] == (if start + i == LONG / 2 then 120 else letter (start + i - (if start + i > LONG / 2 then 1 else 0))) }
  }
  fs_namespace.release (ref s) whole.file
  finish writer
  print "text editor: a file of 3000000 bytes opened, took a letter in its middle, was cut and pasted whole and saved\n"
  var editor = open (ref root) clock icon.file
  step (ref editor) guest.Draft
  let w = fs_client.opened (ref s) CLOCK fs.WRITE clock.revision
  fs_client.put (ref s) w 0 OTHER
  fs_client.closeok (ref s) w fs.SYNC 3
  step (ref editor) guest.Conflict
  fs_client.body (ref s) CLOCK OTHER
  fs_client.save (ref s) CLOCK INITIAL 7
  step (ref editor) guest.Malformed
  let pinned = fs_moves.reader (ref s) CLOCK
  fs_client.reads (ref s) pinned.file BROKEN
  step (ref editor) guest.Repair
  fs_client.body (ref s) CLOCK INITIAL
  fs_client.reads (ref s) pinned.file BROKEN
  fs_namespace.release (ref s) pinned.file
  print "text editor: stale save refused, malformed Clock repaired, old reader pinned\n"
  let source = fs_moves.reader (ref s) CLOCK
  let folder = fs_moves.reader (ref s) "Settings"
  let moved = fs.move s source folder "Renamed" fs.EXCLUSIVE (fs_client.id 4)
  assert moved.status == fs.Ok && moved.info.file == clock.file
  fs_namespace.release (ref s) source.file
  fs_namespace.release (ref s) folder.file
  step (ref editor) guest.Renamed
  let renamed = fs_moves.reader (ref s) "Settings/Renamed"
  fs_client.reads (ref s) renamed.file DRAFT
  assert (fs.delete s renamed.file (fs_client.id 5)).status == fs.Ok
  fs_namespace.release (ref s) renamed.file
  let replacement = fs_client.save (ref s) "Settings/Renamed" INITIAL 6
  assert replacement.file != clock.file
  step (ref editor) guest.Recreated
  finish editor
  fs_client.body (ref s) "Settings/Renamed" INITIAL
  print "text editor: followed rename, preserved draft across deletion and name reuse\n"
}

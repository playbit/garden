-- A fault before a program reports readiness ends its spawner. Start it
-- here so Home can keep serving other windows. A closed reply without a
-- Cell means startup failed. On success Home owns the only child handle.
--
-- Without a program this opens the target in the text editor. Taking its
-- two sessions here costs Home no coroutine stacks, which its open drawings
-- can have used up. Both are rooted at that file and the second only reads, to
-- wait for changes with. The editor never sees the root.
type Request = rec
  program opt cap prog std.start.Grants,
  root opt wchan std.fs.Attach,
  view std.fs.Digest,
  target std.fs.FileRef,
  name buffer 255 byte,
  check opt cap prog compiler.constants.Start,
  path buffer 255 byte,
  slot int,
  begin text_editor.document.Version,
  reply wchan Started

type Started = rec
  child opt cell,
  down opt wchan std.scene.Msg,
  up opt rchan std.scene.host.Up,
  asks opt wchan text_editor.Ask,
  status std.fs.Status

fn main supplied Request = {
  var request = supplied
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  let output = if let tx = drawings.output out then tx else return
  if let program = request.program then {
    let grants = std.start.Grants { sceneout = Some output, scenein = Some inbox }
    if let child = spawn prog program grants then {
      let _ = send request.reply Started { child = Some child, down = Some down, up = Some up }
    }
  } else {
    let status, access, observer = if let root = request.root then scoped root request.view request.target else return
    if status != std.fs.Ok then {
      let _ = send request.reply Started { status = status }
      return
    }
    let grant = try access
    let watch = try observer
    let ask, asks = channel text_editor.Ask 1
    let begin = ref request.begin
    if !std.fs.same begin.revision (std.fs.any ()) then {
      let _ = send ask text_editor.Ask { false, text_editor.document.Version { begin.revision, begin.size, begin.text } }
    }
    let file = text_editor.Open { grant, watch, request.target, request.name, output, inbox, asks, request.check, request.path }
    if let child = editor request.slot file then {
      let _ = send request.reply Started { child = Some child, down = Some down, up = Some up, asks = Some ask }
    }
  }
}

-- An editor starts the check, so it has a name, which no two open ones can
-- share and the source has to spell out. Each window has its own.
fn editor slot int, file text_editor.Open -> opt cell = {
  match slot {
    0 => spawn prog text_editor.main "editor-1" file
    1 => spawn prog text_editor.main "editor-2" file
    2 => spawn prog text_editor.main "editor-3" file
    3 => spawn prog text_editor.main "editor-4" file
    4 => spawn prog text_editor.main "editor-5" file
    5 => spawn prog text_editor.main "editor-6" file
    _ => None
  }
}

-- Attach to the file and check the filesystem as well as the numeric ID.
fn scoped given wchan std.fs.Attach, view std.fs.Digest, target std.fs.FileRef -> std.fs.Status, opt std.fs.Session, opt std.fs.Session = {
  use std.fs
  var root = fs.Root { given }
  let status, access = fs.connect (ref root) fs.Ordinary view target.file
  if let session = access then {
    var s = session
    let file = fs.lookup (ref s) target.file
    if file.status != fs.Ok then return file.status, None, None
    let closed = fs.close (ref s) file.file 0 { }
    if closed.status != fs.Ok then return closed.status, None, None
    if file.info.file != target.file || !std.ap.equal file.info.filesystem target.filesystem then return fs.Conflict, None, None
    let waiting, observer = fs.connect (ref root) fs.ReadOnly view target.file
    return waiting, Some s, observer
  }
  status, None, None
}

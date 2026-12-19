-- A window program owns one presentation. Its only grants are the
-- two scene endpoints. File sessions have their own owners and views.
type Window = rec
  scene u32,
  title buffer 64 byte,
  hash arr 32 byte,
  child opt cell

global windows arr files.VIEWS Window
global control opt wchan std.scene.host.Boot
global job opt task bool
global results opt rchan Prepared
global hash arr 32 byte
global title buffer 64 byte
global owner int
global closing int = -1

type Prepared = rec status int, entry opt cap prog std.start.Grants

fn request service wchan arr byte, entry arr 32 byte -> int, opt cap prog std.start.Grants = sys.prepare.ask service entry (sourceof std.start.Grants)

fn prepare service wchan arr byte, entry arr 32 byte, reply wchan Prepared -> bool = {
  let status, program = request service entry
  send reply Prepared { status, program }
}

fn start window int, entry arr 32 byte, label str = {
  if owner != 0 then return
  if let service = drawings.writer (ref drawings.preparer) then {
    let tx, rx = channel Prepared 1
    owner = window
    title = look.words label
    hash = entry
    results = Some rx
    job = Some (spawn coro prepare service entry tx)
    std.ui.again ()
  } else finder.note window "Preparation is unavailable in this Garden."
}

fn cancel = {
  job = None
  results = None
  owner = 0
  std.ui.again ()
}

fn ready answer opt Prepared = {
  let window = owner
  if window == 0 then return
  cancel ()
  if let value = answer then {
    var prepared = value
    if prepared.status != 0 then return finder.note window (look.num "Preparation failed. Check the program source. Status " prepared.status)
    if let program = prepared.entry then {
      var slot = -1
      for i in 0..files.VIEWS {
        if windows[i].scene == 0 then {
          slot = i
          break
        }
      }
      if slot >= 0 && drawings.room () then {
        if !open slot program then finder.note window "Could not open this window. Try again."
        return
      }
      return finder.note window "Close a window to make room, then try again."
    }
  }
  finder.note window "Preparation failed. Check the source and that the entry accepts std.start.Grants."
}

fn open i int, program cap prog std.start.Grants -> bool = {
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  let output = if let tx = drawings.output out then tx else return false
  let grants = std.start.Grants { sceneout = Some output, scenein = Some inbox }
  if let child = spawn prog program grants then {
    let id = drawings.sceneid ()
    select {
      send control std.scene.host.Boot { kind = u32 BootClient, cell = id, send = Some down, recv = Some up } ok => if !ok then return false
    }
    windows[i] = Window { id, title, hash, Some child }
    frame.open (frame.APP - i)
    return true
  }
  false
}

fn close i int = {
  let id = windows[i].scene
  if id == 0 then return
  windows[i] = Window { }
  select { send control std.scene.host.Boot { kind = u32 BootGone, cell = id } ok => assert ok }
  std.ui.again ()
}

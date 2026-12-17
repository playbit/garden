-- A local launcher for the packaged drawing experience. The filesystem
-- gets its own named store. Reserve a disjoint range on each mount.
type Disk = rec id arr 16 byte, next int

persist disk Disk

fn mount -> opt std.fs.Root = {
  var epoch = arr 16 byte
  if !randombytes epoch then return None
  if disk.next == 0 then {
    var id = arr 16 byte
    if !randombytes id then return None
    disk = Disk { id, 2 }
  }
  let first = disk.next
  if first > 9223372036854775807 - fs.tree.NODES then return None
  disk.next = first + fs.tree.NODES
  commit disk
  let tx, rx = channel std.fs.Attach 1
  if let child = spawn prog volume.main "files" volume.Start { rx, disk.id, first, try decode std.fs.Epoch epoch } then {
    service = Some child
    return Some std.fs.Root { tx }
  }
  None
}

global service opt cell

-- The caller supplies the same boot as Home. Only this entry starts
-- with a private filesystem and a drawing workspace.
-- As in the G desktop launcher, keep non-transferable grants local.
fn main boot rchan std.gateway.Boot = {
  var first = try recv boot
  let input = first.control
  let ready = first.ready
  let control = try input
  let display = try recv control
  let out, messages = channel std.scene.host.Boot 17
  let _ = spawn coro forward control (clone out)
  let requests, actions = channel files.Action 1
  let notify, answers = channel std.fs.Status 1
  let activate, activated = channel bool 1
  clicks = Some activate
  files.activated = Some activated
  let ask, queries = channel arr 32 byte 1
  let replies, answer = channel files.Binding 1
  query = Some ask
  resolution = Some answer
  files.queries = Some queries
  files.replies = Some replies
  files.requests = Some requests
  files.answers = Some answers
  files.visible = true
  files.code = try decode arr 32 byte (encode (prog sketch.window.main))
  if std.ap.equal pin.code files.code then files.source = pin.source
  let _ = spawn coro work actions notify out
  local boot messages (try ready) display
}

fn forward input rchan std.scene.host.Boot, out wchan std.scene.host.Boot = {
  for message in input { try send out message }
}

-- The supplied program must implement the selected source. Keep that
-- selection across ref moves. Never relabel a different program as it.
type Pin = rec source arr 32 byte, code arr 32 byte

-- Source identity of the declaration Home accepts. Check this against
-- "src hash main std.open_file.OpenFile" in tests/home-drawings.py.
-- A file or a moving ref must never choose the expected protocol.
const OPEN_FILE str = "ab92698d3d441b0018f8c146e7fc24083f65eddc2362e7e724579f7dce4676c0"

persist pin Pin

global query opt wchan arr 32 byte
global resolution opt rchan files.Binding

fn resolve hash arr 32 byte -> opt files.Binding = {
  select { send query hash ok => if !ok then return None }
  select { recv resolution reply => return reply }
}

fn work actions rchan files.Action, notify wchan std.fs.Status, out wchan std.scene.host.Boot = {
  if let mounted = mount () then {
    var root = mounted
    let status, access = std.fs.session (ref root)
    if let session = access then {
      serve actions notify out (ref root) session
      return
    }
    print "home: drawing mount failed " (u32 status) "\n"
  }
}

fn serve actions rchan files.Action, notify wchan std.fs.Status, out wchan std.scene.host.Boot, root ref std.fs.Root, session std.fs.Session = {
  var s = session
  var active = Active { }
  loop {
    use std.fs
    select {
      await active.service _ => {
        window = None
        if files.scene != 0 then detach (clone out)
        stop (ref active)
        files.unsaved = false
        files.committed = false
        files.lost = true
        if !files.busy then try send notify fs.Offline
      }
      recv actions request => {
        let action = try request
        let result = perform (ref active) root (ref s) (clone out) action
        if result != fs.Ok && files.scene == 0 && target.file != 0 then {
          let shown = reattach (ref active) (clone out)
          if shown != fs.Ok then print "home: cannot restore drawing view " (u32 shown) "\n"
        }
        try send notify result
      }
      await window _ => {
        window = None
        detach (clone out)
        if !files.busy then {
          files.committed = false
          try send notify fs.Stale
        }
      }
    }
  }
}

global window opt cell
global feeding opt wchan bool
global relay opt task int
global clicks opt wchan bool

type Active = rec
  views opt wchan std.open_file.View,
  saves opt wchan std.open_file.Save,
  service opt cell,
  revision std.fs.Token

global target std.fs.FileRef
global nextscene u32 = 0x80000000

-- Give the input stream its own end. The compositor keeps accepting
-- redraws until the view has finished the pointer messages preceding
-- Close. A buffered receive takes priority over the stop signal.
fn input feed rchan std.scene.Msg, down wchan std.scene.Msg, stop rchan bool -> int = {
  if let info = recv feed then { if !send down info then return 0 } else return 0
  loop {
    select {
      recv feed message => if let m = message then {
        if files.browsing && try std.scene.kind m == std.scene.MsgPointer then {
          let p = try decode std.scene.Pointer m
          if p.what == std.scene.PointerDown then select {
            send clicks true _ => { }
            default => { }
          }
        }
        if !send down m then return 0
      } else return 0
      recv stop _ => return 0
    }
  }
}

fn retire out wchan std.scene.host.Boot = {
  if files.scene == 0 then return
  feeding = None
  select { await window _ => window = None }
  detach out
}

fn detach out wchan std.scene.host.Boot = {
  feeding = None
  relay = None
  try send out std.scene.host.Boot { kind = u32 BootGone, cell = files.scene }
  files.scene = 0
}

fn saved active ref Active, reconnect opt std.fs.Session -> std.fs.Status = {
  if target.file == 0 then return std.fs.Ok
  let reply, result = channel std.open_file.Saved 1
  let retry = if let fresh = reconnect then fresh else std.fs.Session { }
  if let saves = active.saves then {
    active.saves = Some (clone saves)
    if send saves std.open_file.Save { retry, reply } then if let receipt = recv result then {
      active.revision = receipt.revision
      return receipt.status
    }
  }
  std.fs.Offline
}

fn finish active ref Active, out wchan std.scene.host.Boot -> std.fs.Status = {
  retire out
  let checked = saved active None
  files.unsaved = checked != std.fs.Ok
  checked
}

fn stop active ref Active = {
  active.views = None
  active.saves = None
  active.service = None
  target = std.fs.FileRef { }
  files.selected = files.Entry { }
}

-- The wire protocol has a byte sender (std.ui.windowon) and a
-- checked host.Up receiver. Transfer the sender through a Mailbox
-- slot exactly as a packaged client receives it.
fn present active ref Active, control wchan std.scene.host.Boot -> std.fs.Status = {
  use std.fs std.scene
  let down, inbox = channel scene.Msg 16
  let out, up = channel scene.host.Up 16
  let put, take = channel opt wchan scene.Msg 1
  var slot = arr 16 byte
  slot[0] = 1
  if !sendraw put slot out then return fs.Unavailable
  let output = try recv take
  let reply, result = channel std.open_file.Result 1
  if let views = active.views then {
    active.views = Some (clone views)
    if !send views std.open_file.View { try output, inbox, reply } then return fs.Offline
  } else return fs.Offline
  var response = if let r = recv result then r else return fs.Offline
  if response.status != fs.Ok then return response.status
  if let child = response.child then {
    let deliver, feed = channel scene.Msg 16
    let keep, stop = channel bool
    relay = Some (spawn coro input feed down stop)
    if !send control scene.host.Boot { kind = u32 BootClient, cell = nextscene, send = Some deliver, recv = Some up } then return fs.Offline
    feeding = Some keep
    window = Some child
    files.scene = nextscene
    nextscene = nextscene + 1
    return fs.Ok
  }
  fs.Full
}

fn reattach active ref Active, control wchan std.scene.host.Boot -> std.fs.Status = {
  if window then return std.fs.Ok
  present active control
}

fn launch active ref Active, root ref std.fs.Root, control wchan std.scene.host.Boot, selected std.session.Record, row files.Entry -> std.fs.Status = {
  use std.fs std.ap std.open_file
  if !ap.equal selected.target.filesystem disk.id then return fs.CrossFilesystem
  if target.file == selected.target.file && ap.equal target.filesystem selected.target.filesystem then {
    if !ap.equal selected.entry files.entry then return fs.Conflict
    if !fs.same active.revision selected.revision then {
      let checked = saved active None
      if checked != fs.Ok then return checked
      if !fs.same active.revision selected.revision then return fs.Conflict
    }
    let shown = reattach active (clone control)
    if shown == fs.Ok then {
      files.selected = row
      files.original = selected.target.file
    }
    return shown
  }
  let binding = if let b = resolve selected.entry then b else return fs.Offline
  if !ap.equal binding.argument (look.unhex OPEN_FILE) then return fs.Unavailable
  let opener = try decode prog open_file.OpenFile binding.code
  if target.file != 0 then {
    let checked = finish active (clone control)
    if checked != fs.Ok then return checked
  }
  let grant, access = fs.subtree root selected.target.file
  if grant != fs.Ok then return grant
  let views, requests = channel open_file.View
  let saves, checks = channel open_file.Save
  let ready, answers = channel fs.Status
  let args = open_file.OpenFile { try access, selected, ready, requests, checks }
  if let child = spawn prog opener args then {
    let status = if let reply = recv answers then reply else return fs.Offline
    if status != fs.Ok then return status
    var next = Active { Some views, Some saves, Some child, selected.revision }
    let shown = present (ref next) (clone control)
    if shown != fs.Ok then return shown
    active.views = next.views
    active.saves = next.saves
    active.service = next.service
    active.revision = selected.revision
    files.entry = selected.entry
    target = selected.target
    files.selected = row
    files.original = selected.target.file
    return fs.Ok
  }
  fs.Unavailable
}

fn folder desktop bool -> str = if desktop then "Desktop" else "Drawings"

fn path desktop bool, name str -> buffer 512 byte = {
  var p = buffer 512 byte
  data.addtext (ref p) (folder desktop)
  push p 47
  data.addtext (ref p) name
  p
}

fn list s ref std.fs.Session, desktop bool -> std.fs.Status = {
  use std.fs
  let parent = fs.open s (folder desktop) fs.READ (fs.any ())
  if parent.status == fs.Missing then return fs.Ok
  if parent.status != fs.Ok then return parent.status
  let it = fs.list s parent.file
  let _ = fs.close s parent.file 0 { }
  if it.status != fs.Ok then return it.status
  var status = fs.Ok
  loop {
    let row = fs.next s it.file
    if row.status == fs.End then break
    if row.status != fs.Ok then {
      status = row.status
      break
    }
    let closed = fs.close s row.file 0 { }
    if closed.status != fs.Ok then {
      status = closed.status
      break
    }
    if files.rows.len == files.LIMIT then {
      status = fs.Full
      break
    }
    var e = files.Entry { id = row.info.file, desktop = desktop }
    for b in row.data[0..row.count] { push e.name b }
    push files.rows e
  }
  let _ = fs.close s it.file 0 { }
  status
}

fn refresh s ref std.fs.Session -> std.fs.Status = {
  trim files.rows
  let status = list s false
  if status != std.fs.Ok then return status
  list s true
}

fn change s ref std.fs.Session, action files.Action, name str, request std.fs.RequestId, revision std.fs.Token -> std.fs.Status, std.fs.FileInfo = {
  use std.fs std.ap
  if action == files.Create then {
    let binding = if let b = resolve files.source then b else return fs.Offline, fs.FileInfo { }
    if !ap.equal binding.code files.code || !ap.equal binding.argument (look.unhex OPEN_FILE) then return fs.Unavailable, fs.FileInfo { }
    if !ap.equal pin.source files.source then {
      pin = Pin { files.source, files.code }
      commit pin
    }
    let status, created = std.session.create s (path false name) files.source request
    return status, fs.FileInfo { filesystem = created.target.filesystem, file = created.target.file, revision = created.revision }
  }
  if action == files.Alias then {
    let w = fs.open s (path true name) (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    if w.status != fs.Ok then return w.status, fs.FileInfo { }
    let set = fs.setinfo s w.file fs.Alias { Some target }
    if set.status != fs.Ok then {
      let _ = fs.close s w.file fs.DISCARD ({ })
      return set.status, fs.FileInfo { }
    }
    let created = fs.close s w.file fs.SYNC request
    return created.status, created.info
  }
  let rename = action == files.Rename
  let parent = fs.open s (folder (rename && files.selected.desktop)) fs.READ (fs.any ())
  if parent.status != fs.Ok then return parent.status, fs.FileInfo { }
  let src = fs.lookup s (if rename then files.selected.id else target.file)
  var result = src
  if src.status == fs.Ok then {
    if src.info.file != target.file || !ap.equal src.info.filesystem target.filesystem || !(rename && files.selected.desktop) && !fs.same src.info.revision revision then {
      result.status = fs.Conflict
    } else result = if rename then fs.move s src parent name fs.EXCLUSIVE request else fs.copyat s src parent name (fs.EXCLUSIVE + fs.COPY_SHALLOW) request
    let _ = fs.close s src.file 0 { }
  }
  let _ = fs.close s parent.file 0 { }
  result.status, result.info
}

-- A lost reply can follow publication. Consult the receipt under
-- the original grant before offering the operation again.
fn perform active ref Active, root ref std.fs.Root, s ref std.fs.Session, control wchan std.scene.host.Boot, action files.Action -> std.fs.Status = {
  use std.fs
  if action == files.Browse then return refresh s
  if action != files.Create && action != files.Open && target.file == 0 then return fs.Offline
  if action == files.Retry then {
    let grant, access = fs.subtree root target.file
    if grant != fs.Ok then return grant
    let retried = saved active access
    files.unsaved = retried != fs.Ok
    return retried
  }
  if action != files.Open && action != files.Alias && !(action == files.Rename && files.selected.desktop) then {
    let checked = finish active (clone control)
    if checked != fs.Ok then return checked
  }
  if action == files.Close then {
    stop active
    return fs.Ok
  }
  var row = files.choice
  var changedat = fs.any ()
  if action != files.Open then {
    let name = files.name
    if action != files.Rename && files.rows.len == files.LIMIT then return fs.Full
    let request = std.session.request ()
    if request.client == 0 then return fs.Unavailable
    let result, changed = change s action name request active.revision
    var receipt = changed
    if result == fs.Offline then {
      let status, fresh = fs.session root
      if status != fs.Ok then return status
      var session = try fresh
      s.tx = session.tx
      s.rx = session.rx
      s.busy = false
      let prior = fs.recover s request
      if prior.status == fs.Missing then return fs.Offline
      if prior.status != fs.Ok then return prior.status
      receipt = prior.info
    } else if result != fs.Ok then return result
    if !std.ap.equal receipt.filesystem disk.id then return fs.CrossFilesystem
    changedat = receipt.revision
    row = files.Entry { id = receipt.file, desktop = action == files.Alias || action == files.Rename && files.selected.desktop }
    if !row.desktop then stop active
    for b in name { push row.name b }
    files.committed = true
    let refreshed = refresh s
    if refreshed != fs.Ok then return refreshed
    if action == files.Alias then return fs.Ok
  }
  let file = fs.lookup s row.id
  if file.status != fs.Ok then return file.status
  let result, record = std.session.inspect s file
  let closed = fs.close s file.file 0 { }
  if result != fs.Ok then return result
  if closed.status != fs.Ok then return closed.status
  if !row.desktop && !fs.same changedat (fs.any ()) && !fs.same record.revision changedat then return fs.Conflict
  launch active root control record row
}

global history opt wchan volume.Request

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
  let ask, requests = channel volume.Request 1
  history = Some ask
  if let child = spawn prog volume.main "files" volume.Start { rx, disk.id, first, try decode std.fs.Epoch epoch, requests } then {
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
  workspace boot control (try ready) display { }
}

fn session start rchan Attempt = {
  let boot, control, ready, display, model = receive start
  workspace boot control ready display model
}

fn workspace boot rchan std.gateway.Boot, control rchan std.scene.host.Boot, ready wchan std.scene.host.Boot, display std.scene.host.Boot, model Model = {
  let out, messages = channel std.scene.host.Boot 17
  let _ = spawn coro forward control (clone out)
  let requests, actions = channel files.Action 1
  let notify, answers = channel files.Answer 1
  let ask, queries = channel arr 32 byte 1
  let replies, answer = channel files.Binding 1
  query = Some ask
  resolution = Some answer
  files.queries = Some queries
  files.replies = Some replies
  files.requests = Some requests
  files.answers = Some answers
  files.source = sourceof sketch.window.main
  let _ = spawn coro work actions notify out
  local boot messages ready display model
}

fn forward input rchan std.scene.host.Boot, out wchan std.scene.host.Boot = {
  for message in input { try send out message }
}

global query opt wchan arr 32 byte
global resolution opt rchan files.Binding

fn resolve hash arr 32 byte -> opt files.Binding = {
  select { send query hash ok => if !ok then return None }
  select { recv resolution reply => return reply }
}

fn work actions rchan files.Action, notify wchan files.Answer, out wchan std.scene.host.Boot = {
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

-- One scene belongs to Home. The remaining six can each have
-- an owner and a view. Watch both even while another is front.
fn serve actions rchan files.Action, notify wchan files.Answer, out wchan std.scene.host.Boot, root ref std.fs.Root, session std.fs.Session = {
  var s = session
  var live = arr files.VIEWS Active
  loop {
    let ended = select {
      await live[0].service _ => 0
      await live[1].service _ => 1
      await live[2].service _ => 2
      await live[3].service _ => 3
      await live[4].service _ => 4
      await live[5].service _ => 5
      await live[0].window _ => 6
      await live[1].window _ => 7
      await live[2].window _ => 8
      await live[3].window _ => 9
      await live[4].window _ => 10
      await live[5].window _ => 11
      recv actions request => {
        let action = try request
        let result = perform (ref live) root (ref s) (clone out) action
        let i = files.working
        if result != std.fs.Ok && i >= 0 && files.sheets[i].original != 0 && files.sheets[i].scene == 0 && (action == files.Close || action == files.Rename) then {
          let shown = reattach (ref live[i]) i (clone out)
          if shown != std.fs.Ok then print "home: cannot restore drawing view " (u32 shown) "\n"
        }
        try send notify files.Answer { status = result }
        continue
      }
    }
    let i = ended % files.VIEWS
    let active = ref live[i]
    active.window = None
    detach active i (clone out)
    let id = files.sheets[i].original
    if ended < files.VIEWS then stop active i
    try send notify files.Answer { interrupted = id }
  }
}

type Active = rec
  views opt wchan std.open_file.View,
  saves opt wchan std.open_file.Save,
  service opt cell,
  revision std.fs.Token,
  window opt cell,
  feeding opt wchan bool,
  relay opt task int

global nextscene u32 = 0x80000000

-- Give the input stream its own end. The compositor keeps accepting
-- redraws until the view has finished the pointer messages preceding
-- Close. A buffered receive takes priority over the stop signal.
fn input feed rchan std.scene.Msg, down wchan std.scene.Msg, stop rchan bool -> int = {
  if let info = recv feed then { if !send down info then return 0 } else return 0
  loop {
    select {
      recv feed message => if let m = message then { if !send down m then return 0 } else return 0
      recv stop _ => return 0
    }
  }
}

fn retire active ref Active, i int, out wchan std.scene.host.Boot = {
  if files.sheets[i].scene == 0 then return
  active.feeding = None
  select { await active.window _ => active.window = None }
  detach active i out
}

fn detach active ref Active, i int, out wchan std.scene.host.Boot = {
  active.feeding = None
  active.relay = None
  let scene = files.sheets[i].scene
  if scene != 0 then try send out std.scene.host.Boot { kind = u32 BootGone, cell = scene }
  files.sheets[i].scene = 0
}

fn saved active ref Active, reconnect opt std.fs.Session -> std.fs.Status = {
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

fn stop active ref Active, i int = {
  active.views = None
  active.saves = None
  active.service = None
  files.sheets[i] = files.Sheet { }
}

-- A regular desktop client also takes a scene. The compositor drains
-- departing clients before it admits the next one in boot order.
fn room -> bool = {
  for i in 0..std.scene.host.CLIENTS {
    let c = ref std.scene.host.clients[i]
    if !c.used || c.gone || c.leaving then return true
  }
  false
}

-- The wire protocol has a byte sender (std.ui.windowon) and a
-- checked host.Up receiver. Transfer the sender through a Mailbox
-- slot exactly as a packaged client receives it.
fn present active ref Active, i int, views wchan std.open_file.View, control wchan std.scene.host.Boot -> std.fs.Status = {
  use std.fs std.scene
  if !room () then return fs.Full
  let down, inbox = channel scene.Msg 16
  let out, up = channel scene.host.Up 16
  let put, take = channel opt wchan scene.Msg 1
  var slot = arr 16 byte
  slot[0] = 1
  if !sendraw put slot out then return fs.Unavailable
  let output = try recv take
  let reply, result = channel std.open_file.Result 1
  if !send views std.open_file.View { try output, inbox, reply } then return fs.Offline
  var response = if let r = recv result then r else return fs.Offline
  if response.status != fs.Ok then return response.status
  if !room () then return fs.Full
  if let child = response.child then {
    let deliver, feed = channel scene.Msg 16
    let keep, stop = channel bool
    active.relay = Some (spawn coro input feed down stop)
    if !send control scene.host.Boot { kind = u32 BootClient, cell = nextscene, send = Some deliver, recv = Some up } then return fs.Offline
    active.feeding = Some keep
    active.window = Some child
    files.sheets[i].scene = nextscene
    nextscene = nextscene + 1
    return fs.Ok
  }
  fs.Full
}

fn reattach active ref Active, i int, control wchan std.scene.host.Boot -> std.fs.Status = {
  if active.window then return std.fs.Ok
  if let views = active.views then {
    active.views = Some (clone views)
    return present active i views control
  }
  std.fs.Offline
}

-- Two replicas can independently write the same merge. Compare the
-- payloads, ignoring descriptor timestamps. Leave equal assignments
-- alone until a real edit supersedes the complete pinned selection.
fn alternatives s ref std.fs.Session, reader std.fs.Token, info std.fs.FileInfo -> std.fs.Status, int = {
  let second, _ = std.fs.head s reader 1
  if second == std.fs.End then return std.fs.Ok, 0
  if second != std.fs.Ok then return second, 0
  var different = false
  for i in 0..fs.GENERATIONS + 1 {
    let status, head = std.fs.head s reader i
    if status == std.fs.End then return std.fs.Ok, if different then i else 0
    if status != std.fs.Ok then return status, 0
    if !samebody info.descriptor head.descriptor then different = true
    if different && i >= 2 then return std.fs.Ok, 3
  }
  std.fs.Damaged, 0
}

fn samebody a std.fs.BlobInfo, b std.fs.BlobInfo -> bool = load int a 8 == load int b 8 && std.ap.equal a[32..64] b[32..64]

fn selection s ref std.fs.Session, id int -> std.fs.Status, std.session.Record = {
  use std.fs
  let file = fs.lookup s id
  if file.status != fs.Ok then return file.status, std.session.Record { }
  let checked, count = alternatives s file.file file.info
  if checked != fs.Ok || count != 0 then {
    let _ = fs.close s file.file 0 { }
    return (if checked == fs.Ok then fs.Conflict else checked), std.session.Record { }
  }
  let result, record = std.session.inspect s file
  let closed = fs.close s file.file 0 { }
  (if result == fs.Ok then closed.status else result), record
}

fn matches a std.session.Record, b std.session.Record -> bool = a.target.file == b.target.file && std.ap.equal a.target.filesystem b.target.filesystem && std.fs.same a.revision b.revision && std.ap.equal a.entry b.entry

-- Resolution can yield. Recheck the original row, including alias
-- resolution and competing assignments, before granting access.
fn launch live ref arr files.VIEWS Active, root ref std.fs.Root, s ref std.fs.Session, id int, control wchan std.scene.host.Boot, selected std.session.Record -> std.fs.Status = {
  use std.fs std.open_file std.ap
  if !ap.equal selected.target.filesystem disk.id then return fs.CrossFilesystem
  let existing = files.attached selected.target.file
  let i = if existing >= 0 then existing else files.vacant ()
  if i < 0 then return fs.Full
  let active = ref live[i]
  let sheet = ref files.sheets[i]
  files.working = i
  if existing >= 0 then {
    if !ap.equal selected.entry sheet.entry then return fs.Conflict
    if !fs.same active.revision selected.revision then {
      let checked = saved active None
      if checked != fs.Ok then return checked
      if !fs.same active.revision selected.revision then return fs.Conflict
    }
    return reattach active i (clone control)
  }
  if !room () then return fs.Full
  let binding = if let b = resolve selected.entry then b else return fs.Offline
  if binding.missing then files.offer = Some selected
  if !ap.equal binding.argument (sourceof open_file.OpenFile) then return fs.Unavailable
  let opener = try decode prog open_file.OpenFile binding.code
  let checked, fresh = selection s id
  if checked != fs.Ok then return checked
  if !matches fresh selected then return fs.Conflict
  let grant, access = fs.subtree root selected.target.file
  if grant != fs.Ok then return grant
  let views, requests = channel open_file.View
  let saves, checks = channel open_file.Save
  let ready, answers = channel fs.Status
  let args = open_file.OpenFile { try access, selected, ready, requests, checks }
  if let child = spawn prog opener args then {
    let status = if let reply = recv answers then reply else return fs.Offline
    if status != fs.Ok then return status
    let shown = present active i (clone views) (clone control)
    if shown != fs.Ok then return shown
    active.views = Some views
    active.saves = Some saves
    active.service = Some child
    active.revision = selected.revision
    sheet.entry = selected.entry
    sheet.original = selected.target.file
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
    var e = files.Entry { id = row.info.file, desktop = desktop }
    if let link = row.info.alias then {
      if std.ap.equal link.filesystem disk.id then e.target = link.file
    } else {
      let inspected, record = std.session.inspect s fs.Result { row.status, row.file, row.info }
      if inspected == fs.Ok then e.program = record.entry
      e.revision = row.info.revision
      let checked, count = alternatives s row.file row.info
      if checked != fs.Ok then {
        let _ = fs.close s row.file 0 { }
        status = checked
        break
      }
      e.conflict = count != 0
      e.pair = count == 2 && std.ap.equal row.info.kind std.session.KIND
    }
    let closed = fs.close s row.file 0 { }
    if closed.status != fs.Ok then {
      status = closed.status
      break
    }
    if files.catalog.len == files.LIMIT then {
      status = fs.Full
      break
    }
    for b in row.data[0..row.count] { push e.name b }
    push files.catalog e
  }
  let _ = fs.close s it.file 0 { }
  status
}

-- Keep the last complete listing, including entries being edited
-- in another browser. The next request must see the same catalog.
fn refresh s ref std.fs.Session -> std.fs.Status = {
  trim files.catalog
  for i in 0..2 {
    let status = list s (i == 1)
    if status != std.fs.Ok then {
      files.catalog = files.rows
      files.catalogvalid = false
      return status
    }
  }
  for i in 0..files.catalog.len {
    let row = ref files.catalog[i]
    if row.pair && recovery.reconcile s (copy row) files.Browse == std.fs.Ok then {
      row.conflict = false
      row.pair = false
      row.combined = true
    }
  }
  files.catalogvalid = true
  std.fs.Ok
}

fn change s ref std.fs.Session, action files.Action, target std.fs.FileRef, name str, request std.fs.RequestId, revision std.fs.Token -> std.fs.Status, std.fs.FileInfo = {
  use std.fs std.ap
  if action == files.Create then {
    let binding = if let b = resolve files.source then b else return fs.Offline, fs.FileInfo { }
    if !ap.equal binding.argument (sourceof std.open_file.OpenFile) then return fs.Unavailable, fs.FileInfo { }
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
  let parent = fs.open s (folder (rename && files.choice.desktop)) fs.READ (fs.any ())
  if parent.status != fs.Ok then return parent.status, fs.FileInfo { }
  let src = fs.lookup s (if rename then files.choice.id else target.file)
  var result = src
  if src.status == fs.Ok then {
    if src.info.file != target.file || !ap.equal src.info.filesystem target.filesystem || !(rename && files.choice.desktop) && !fs.same src.info.revision revision then {
      result.status = fs.Conflict
    } else result = if rename then fs.move s src parent name fs.EXCLUSIVE request else fs.copyat s src parent name (fs.EXCLUSIVE + fs.COPY_SHALLOW) request
    let _ = fs.close s src.file 0 { }
  }
  let _ = fs.close s parent.file 0 { }
  result.status, result.info
}

-- A lost reply can follow publication. Consult the receipt under
-- the original grant before offering the operation again.
-- Moving the original publishes a new file revision. Drain its
-- view before taking the revision to move, then reopen the receipt.
fn perform live ref arr files.VIEWS Active, root ref std.fs.Root, s ref std.fs.Session, control wchan std.scene.host.Boot, action files.Action -> std.fs.Status = {
  use std.fs
  let i = files.working
  if action == files.Review || action == files.Keep then {
    let result = recovery.reconcile s files.choice action
    if action == files.Review then return result
    let listed = refresh s
    return if result == fs.Ok then listed else result
  }
  var revision = fs.any ()
  var target = fs.FileRef { }
  if action == files.Create || action == files.Duplicate then {
    if files.vacant () < 0 || !room () then return fs.Full
  }
  if action != files.Browse && action != files.Create && action != files.Open then {
    if i < 0 || files.sheets[i].original == 0 then return fs.Offline
    let active = ref live[i]
    target = fs.FileRef { disk.id, files.sheets[i].original }
    if action == files.Retry then {
      let grant, access = fs.subtree root target.file
      if grant != fs.Ok then return grant
      let retried = saved active access
      files.sheets[i].unsaved = retried != fs.Ok
      return retried
    }
    if action == files.Close || action == files.Rename && !files.choice.desktop then retire active i (clone control)
    if action != files.Alias && !(action == files.Rename && files.choice.desktop) then {
      let checked = saved active None
      files.sheets[i].unsaved = checked != fs.Ok
      if checked != fs.Ok then return checked
      revision = active.revision
    }
    if action == files.Close then {
      stop active i
      return fs.Ok
    }
  }
  var row = files.choice
  var changedat = fs.any ()
  if action != files.Open && action != files.Browse then {
    let name = files.name
    if action != files.Rename && files.catalog.len == files.LIMIT then return fs.Full
    let request = std.session.request ()
    if request.client == 0 then return fs.Unavailable
    let result, changed = change s action target name request revision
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
    row = files.Entry { id = receipt.file, desktop = action == files.Alias || action == files.Rename && files.choice.desktop }
    if action == files.Rename && !row.desktop then stop (ref live[i]) i
    for b in name { push row.name b }
    files.committed = true
  }
  if action != files.Open then {
    let refreshed = refresh s
    if refreshed != fs.Ok then return refreshed
    if action == files.Browse || action == files.Alias then return fs.Ok
    files.choice = row
  }
  let expected = files.offer
  files.offer = None
  let result, record = selection s row.id
  if result != fs.Ok then return result
  if !row.desktop && !fs.same changedat (fs.any ()) && !fs.same record.revision changedat then return fs.Conflict
  if let prior = expected then { if !matches prior record then return fs.Conflict }
  launch live root s row.id control record
}

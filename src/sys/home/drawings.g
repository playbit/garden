type Service = rec tx opt wchan arr byte, entry opt cap prog std.open_file.OpenFile

global preparer Service
global history opt wchan volume.Request

-- A local launcher for the packaged drawing experience. The filesystem
-- gets its own named store. Reserve a disjoint range on each mount.
type Disk = rec id arr 16 byte, next int

persist disk Disk

-- A display index, never a file selection. Restore only the labels and
-- identities needed to browse until the private volume answers.
type Label = rec id int, desktop bool, name buffer 255 byte

type Index = rec volume arr 16 byte, items buffer files.LIMIT Label

persist index Index

fn remember = {
  var same = std.ap.equal index.volume disk.id && index.items.len == files.catalog.len
  if same then for i in 0..files.catalog.len {
    let r = ref files.catalog[i]
    let item = ref index.items[i]
    if item.id != r.id || item.desktop != r.desktop || !data.same item.name r.name then {
      same = false
      break
    }
  }
  if same then return
  index.volume = disk.id
  trim index.items
  for r in files.catalog { push index.items Label { r.id, r.desktop, r.name } }
  commit index
}

fn mount -> opt std.fs.Root = {
  var epoch = arr 16 byte
  if !randombytes epoch then return None
  if disk.next == 0 then {
    var id = arr 16 byte
    if !randombytes id then return None
    disk = Disk { id, 2 }
  }
  let first = disk.next
  if first > 9223372036854775807 - fs.tree.FILES then return None
  disk.next = first + fs.tree.FILES
  commit disk
  let tx, rx = channel std.fs.Attach 1
  let ask, requests = channel volume.Request 1
  history = Some ask
  let _, links = channel fs.peer.Ends 1
  if let child = spawn prog volume.main "files" volume.Start { rx, disk.id, first, try decode std.fs.Epoch epoch, false, requests, links } then {
    service = Some child
    return Some std.fs.Root { tx }
  }
  None
}

global service opt cell

-- The caller supplies the same boot as Home. Only this entry starts
-- with a private filesystem and a drawing workspace.
-- As in the G desktop launcher, keep non-transferable grants local.
-- Init connects this packaged entry to the management gateway. The
-- installed entry below only inspects. Leave other tools unchanged.
fn main boot rchan std.gateway.Boot = {
  running.manage = true
  data.management = true
  var first = try recv boot
  preparer.tx = first.gpusend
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
  let requests, actions = channel files.Action 2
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
  files.opening = true
  clock.link.busy = true
  appearance.sheets[appearance.OURS].link.busy = true
  if disk.next != 0 && std.ap.equal disk.id index.volume then {
    for r in index.items {
      push files.rows files.Entry { id = r.id, desktop = r.desktop, name = r.name }
    }
  }
  home.launch.control = Some (clone out)
  let _ = spawn coro work actions notify out
  local boot messages ready display model
}

-- Reserve ordinary clients before forwarding them. The compositor may
-- still be draining a departing view when Home queues its next window.
global clients arr files.VIEWS opt u32

fn forward input rchan std.scene.host.Boot, out wchan std.scene.host.Boot = {
  for message in input {
    let id = message.cell
    let gone = message.kind == u32 BootGone
    if message.kind == u32 BootClient && message.flags == 0 then {
      if !room () then {
        print "home: no scene available for client " id "\n"
        continue
      }
      for i in 0..files.VIEWS {
        if clients[i] then continue
        clients[i] = Some id
        break
      }
    }
    try send out message
    if gone then for i in 0..files.VIEWS {
      if let current = clients[i] then if current == id then clients[i] = None
    }
  }
}

global query opt wchan arr 32 byte
global resolution opt rchan files.Binding

fn resolve hash arr 32 byte -> opt files.Binding = {
  select { send query hash ok => if !ok then return None }
  select { recv resolution reply => return reply }
}

fn work actions rchan files.Action, notify wchan files.Answer, out wchan std.scene.host.Boot = {
  var root = if let mounted = mount () then mounted else {
    clock.link.busy = false
    appearance.sheets[appearance.OURS].link.busy = false
    return
  }
  files.stage = files.Connecting
  let status, access = std.fs.session (ref root)
  let session = if let mounted = access then mounted else {
    print "home: drawing mount failed " (u32 status) "\n"
    clock.link.busy = false
    appearance.sheets[appearance.OURS].link.busy = false
    return
  }
  files.stage = files.Reading
  document.start std.fs.Root { clone root.tx }
  document.begin (ref clock.link) document.CLOCK
  appearance.begin ()
  serve actions notify out (ref root) session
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
        if action == files.Thumbnails then {
          let loaded = pictures.collect (ref s)
          try send notify files.Answer { thumbnails = true, loaded = loaded }
          continue
        }
        if action == files.ReadFolder then {
          views.readfolder ()
          try send notify files.Answer { folder = true }
          continue
        }
        let result = perform (ref live) root (ref s) (clone out) action
        let i = files.working
        if result != std.fs.Ok && i >= 0 && files.sheets[i].original != 0 && files.sheets[i].scene == 0 && (action == files.Close || action == files.Rename || action == files.KeepTrial || action == files.DiscardTrial || action == files.Update) then {
          let shown = reattach (ref live[i]) i false (clone out)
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
    let id = files.owner i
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

fn sceneid -> u32 = {
  let id = nextscene
  nextscene = nextscene + 1
  id
}

-- Give the input stream its own end. The compositor keeps accepting
-- redraws until the view has finished the pointer messages preceding
-- Close. A buffered receive takes priority over the stop signal. A view
-- cannot start without the first message, so pass that on before stopping.
fn input feed rchan std.scene.Msg, down wchan std.scene.Msg, stop rchan bool -> int = {
  for info in feed {
    if !send down info then return 0
    break
  }
  loop {
    select {
      recv feed message => if message then { if !send down message then return 0 } else return 0
      recv stop _ => return 0
    }
  }
}

-- A trial runs editable code. Never publish its file on a timeout.
-- Leave the owner and its handle available for a retry or discard.
fn keepdeadline -> opt MonoTime = if files.pending == files.KeepTrial || files.pending == files.Update then Some (monotime () + 15sec) else None

fn retire active ref Active, i int, out wchan std.scene.host.Boot -> bool = {
  if files.sheets[i].scene == 0 then return true
  active.feeding = None
  select {
    await active.window _ => active.window = None
    until (keepdeadline ()) => return false
  }
  detach active i out
  true
}

fn detach active ref Active, i int, out wchan std.scene.host.Boot = {
  active.feeding = None
  active.relay = None
  let scene = files.sheets[i].scene
  if scene != 0 then try send out std.scene.host.Boot { kind = u32 BootGone, cell = scene }
  files.sheets[i].scene = 0
}

fn saved active ref Active, reconnect opt std.fs.Session -> std.fs.Status = {
  use std.fs
  let reply, result = channel std.open_file.Saved 1
  let retry = if let fresh = reconnect then fresh else fs.Session { }
  if let saves = active.saves then {
    active.saves = Some (clone saves)
    let deadline = keepdeadline ()
    select {
      send saves std.open_file.Save { retry, reply } ok => if !ok then return fs.Offline
      until deadline => return fs.Busy
    }
    let answer = select {
      recv result receipt => receipt
      until deadline => return fs.Busy
    }
    if let receipt = answer then {
      active.revision = receipt.revision
      return receipt.status
    }
  }
  fs.Offline
}

fn stop active ref Active, i int = {
  active.views = None
  active.saves = None
  active.service = None
  files.sheets[i] = files.Sheet { }
}

-- The local desktop always owns one scene. Count every other view at
-- enqueue time, including clients that have yet to reach host.attach.
fn room -> bool = {
  var used = 0
  for i in 0..files.VIEWS {
    if clients[i] then used = used + 1
    if files.sheets[i].scene != 0 then used = used + 1
    if home.launch.windows[i].scene != 0 then used = used + 1
  }
  used < files.VIEWS
}

-- The wire protocol has a byte sender (std.ui.windowon) and a
-- checked host.Up receiver. Transfer the sender through a Mailbox
-- slot exactly as a packaged client receives it.
fn output out wchan std.scene.host.Up -> opt wchan std.scene.Msg = {
  let put, take = channel opt wchan std.scene.Msg 1
  var slot = arr 16 byte
  slot[0] = 1
  if !sendraw put slot out then return None
  try recv take
}

-- A program's window. Its view can end while the program answers.
-- Closing asks for its window back when a save fails. That is no open.
fn present active ref Active, i int, view int, opening bool, given wchan std.open_file.View, control wchan std.scene.host.Boot -> std.fs.Status = {
  use std.fs std.scene.host
  if !room () then return fs.Full
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel host.Up 16
  let output = output out
  let reply, result = channel std.open_file.Result 1
  let deadline = monotime () + 15sec
  select {
    send given std.open_file.View { try output, inbox, reply } ok => if !ok then return fs.Offline
    until deadline => return fs.Busy
  }
  var response = select {
    recv result response => if let r = response then r else return fs.Offline
    until deadline => return fs.Busy
  }
  if response.status != fs.Ok then return response.status
  if opening && !views.granted view then return fs.Missing
  if !room () then return fs.Full
  if let child = response.child then {
    let deliver, feed = channel std.scene.Msg 16
    let keep, stop = channel bool
    active.relay = Some (spawn coro input feed down stop)
    let id = sceneid ()
    files.sheets[i].scene = id
    if !send control host.Boot { kind = u32 BootClient, cell = id, send = Some deliver, recv = Some up } then {
      files.sheets[i].scene = 0
      return fs.Offline
    }
    active.feeding = Some keep
    active.window = Some child
    return fs.Ok
  }
  fs.Full
}

fn reattach active ref Active, i int, opening bool, control wchan std.scene.host.Boot -> std.fs.Status = {
  if active.window then return std.fs.Ok
  if let held = active.views then {
    active.views = Some (clone held)
    return present active i files.sheets[i].view opening held control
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

fn inspect s ref std.fs.Session, file std.fs.Result -> std.fs.Status, std.session.Record = {
  let checked, count = alternatives s file.file file.info
  if checked != std.fs.Ok then return checked, std.session.Record { }
  if count != 0 then return std.fs.Conflict, std.session.Record { }
  std.session.inspect s file
}

fn selection s ref std.fs.Session, id int -> std.fs.Status, std.session.Record = {
  use std.fs
  let file = fs.lookup s id
  if file.status != fs.Ok then return file.status, std.session.Record { }
  let result, record = inspect s file
  let closed = fs.close s file.file 0 { }
  (if result == fs.Ok then closed.status else result), record
}

fn matches a std.session.Record, b std.session.Record -> bool = a.target.file == b.target.file && std.ap.equal a.target.filesystem b.target.filesystem && std.fs.same a.revision b.revision && std.ap.equal a.entry b.entry

-- Resolution can yield. Recheck the original row, including alias
-- resolution and competing assignments, before granting access.
-- Check the file to grant, then the chosen source of a nonblank trial.
-- The ordinary Open may be through an alias, so retain its lookup ID.
-- Init opens a saved program. When it keeps none and can build none, the
-- opener may have come with the boot. Nothing stands in for a program that
-- init refused for any other reason.
-- Preparation is complete. An edited opener might never answer
-- either half of the handshake. Do not strand the file worker.
-- The picker can move to a different branch while this sheet is open.
-- The view was fixed when the person chose Open. Its grant can end while
-- this yields, so ask again before joining an owner or starting one.
fn launch live ref arr files.VIEWS Active, view int, root ref std.fs.Root, s ref std.fs.Session, id int, control wchan std.scene.host.Boot, selected std.session.Record, requested files.Action -> std.fs.Status = {
  use std.fs std.ap std.open_file
  if !ap.equal selected.target.filesystem (views.filesystem view) then return fs.CrossFilesystem
  if !views.granted view then return fs.Missing
  let existing = files.attached views.Target { view, selected.target.file }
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
      if !views.granted view then return fs.Missing
    }
    return reattach active i true (clone control)
  }
  if !room () then return fs.Full
  let testing = requested == files.StartTrial
  let tested = testing || requested == files.Update
  let created = requested == files.Create || requested == files.Duplicate
  var binding = files.Binding { }
  if tested then {
    if !ap.equal selected.entry trial.hash then return fs.Conflict
  } else if created then {
    if !ap.equal selected.entry files.creating then return fs.Conflict
  } else {
    binding = if let b = resolve selected.entry then b else return fs.Offline
    if binding.missing then files.offer = Some files.Offer { view, selected }
    if !ap.equal binding.argument (sourceof open_file.OpenFile) then return fs.Unavailable
  }
  var program = if tested then take (ref preparer) else if created then files.takeprogram (ref files.prepared) else None
  if !tested && !created then {
    let status, kept = prepare selected.entry
    if status == sys.prepare.BUSY then return fs.Busy
    if status != 0 && status != sys.prepare.NOCOMPILER then return fs.Unavailable
    program = kept
  } else {
    let ready = if program then true else false
    if !ready then return fs.Unavailable
  }
  let count = if testing && trial.origin.id != 0 then 2 else 1
  for n in 0..count {
    let row = trial.origin
    let expected = if n == 0 then selected else std.session.Record { fs.FileRef { disk.id, row.id }, row.revision, row.program }
    let checked, fresh = selection s (if n == 0 then id else row.id)
    if checked != fs.Ok then return checked
    if !matches fresh expected then return fs.Conflict
  }
  if testing && trial.cancelled then return fs.Busy
  if !views.granted view then return fs.Missing
  let grant, access = fs.connect root fs.Ordinary (views.scope view) selected.target.file
  if grant != fs.Ok then return grant
  if !views.granted view then return fs.Missing
  if testing then {
    if trial.cancelled then return fs.Busy
    trial.starting = true
    std.ui.again ()
  }
  let given, requests = channel open_file.View
  let saves, checks = channel open_file.Save
  let ready, answers = channel fs.Status
  let args = open_file.OpenFile { try access, selected, ready, requests, checks }
  let launched = if let entry = program then {
    let child = spawn prog entry args
    if testing then preparer.entry = Some entry
    child
  } else spawn prog (try decode prog open_file.OpenFile binding.code) args
  if let child = launched then {
    let status = select {
      recv answers answer => if let reply = answer then reply else return fs.Offline
      until (monotime () + 15sec) => return fs.Busy
    }
    if status != fs.Ok then return status
    let shown = present active i view true (clone given) (clone control)
    if shown != fs.Ok then return shown
    active.views = Some given
    active.saves = Some saves
    active.service = Some child
    active.revision = selected.revision
    sheet.entry = selected.entry
    sheet.sketch = tested || requested == files.KeepTrial || programs.known selected.entry
    sheet.view = view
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

-- One directory entry as a row. An alias names a file in its own view.
fn describe s ref std.fs.Session, row ref std.fs.Reply, view int, desktop bool -> std.fs.Status, files.Entry = {
  use std.fs std.ap
  var e = files.Entry { view = view, id = row.info.file, desktop = desktop }
  for b in row.data[0..row.count] { push e.name b }
  if let link = row.info.alias then {
    if ap.equal link.filesystem (views.filesystem view) then e.target = link.file
    return fs.Ok, e
  }
  e.revision = row.info.revision
  if !fs.hasblob row.info then {
    e.folder = row.info.kind.len == 0
    return fs.Ok, e
  }
  let inspected, record = std.session.inspect s fs.Result { row.status, row.file, row.info }
  if inspected == fs.Ok then e.program = record.entry
  let checked, count = alternatives s row.file row.info
  e.conflict = count != 0
  e.pair = count == 2 && ap.equal row.info.kind std.session.KIND
  checked, e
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
    var row = fs.next s it.file
    if row.status == fs.End then break
    if row.status != fs.Ok then {
      status = row.status
      break
    }
    let checked, described = describe s (ref row) views.PERSONAL desktop
    if checked != fs.Ok then {
      let _ = fs.close s row.file 0 { }
      status = checked
      break
    }
    var e = described
    let closed = fs.close s row.file 0 { }
    if closed.status != fs.Ok then {
      status = closed.status
      break
    }
    if files.catalog.len == files.LIMIT then {
      status = fs.Full
      break
    }
    push files.catalog e
  }
  let _ = fs.close s it.file 0 { }
  status
}

-- Keep the last complete listing, including entries being edited
-- in another browser. The next request must see the same catalog.
fn refresh s ref std.fs.Session, combine bool -> std.fs.Status = {
  use std.fs
  trim files.catalog
  for i in 0..2 {
    let status = list s (i == 1)
    if status != fs.Ok then {
      files.catalog = files.rows
      files.catalogvalid = false
      return status
    }
  }
  for i in 0..files.catalog.len {
    let row = ref files.catalog[i]
    if combine && row.pair && recovery.reconcile s (copy row) files.Browse == fs.Ok then {
      let status, merged = selection s row.id
      if status != fs.Ok || merged.target.file != row.id then continue
      row.revision = merged.revision
      row.program = merged.entry
      row.conflict = false
      row.pair = false
      row.combined = true
    }
  }
  remember ()
  files.catalogvalid = true
  fs.Ok
}

-- A trial owner can still write after answering Save. Copy the checked
-- version under a fresh ID so a later write cannot reach the kept drawing.
-- Copy works on the physical directory entry. Recheck the shortcut,
-- then copy the target itself so the new file cannot be another alias.
fn change s ref std.fs.Session, action files.Action, target std.fs.FileRef, name str, request std.fs.RequestId, revision std.fs.Token -> std.fs.Status, std.fs.FileInfo = {
  use std.fs
  if action == files.Update then return adoption.replace s request trial.reviewed trial.hash
  if action == files.Create then {
    let status, created = std.session.create s (path false name) files.creating request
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
  if action == files.Duplicate && files.choice.desktop then {
    let status, resolved = selection s files.choice.id
    if status != fs.Ok then return status, fs.FileInfo { }
    if !matches resolved std.session.Record { target, revision, files.creating } then return fs.Conflict, fs.FileInfo { }
  }
  let parent = fs.open s (folder (rename && files.choice.desktop)) fs.READ (fs.any ())
  if parent.status != fs.Ok then return parent.status, fs.FileInfo { }
  let src = fs.lookup s (if rename then files.choice.id else target.file)
  var result = src
  if src.status == fs.Ok then {
    if src.info.file != target.file || !std.ap.equal src.info.filesystem target.filesystem || !(rename && files.choice.desktop) && !fs.same src.info.revision revision then {
      result.status = fs.Conflict
    } else if action == files.KeepTrial then {
      let checked, record = std.session.inspect s src
      if checked != fs.Ok || !std.ap.equal record.entry trial.hash then result.status = fs.Invalid
    } else if action == files.Duplicate then {
      let checked, record = inspect s src
      if checked != fs.Ok then result.status = checked else if !std.ap.equal record.entry files.creating then result.status = fs.Conflict
    }
    if result.status == fs.Ok then result = if rename then fs.move s src parent name fs.EXCLUSIVE request else fs.copyat s src parent name (fs.EXCLUSIVE + fs.COPY_SHALLOW) request
    let _ = fs.close s src.file 0 { }
  }
  let _ = fs.close s parent.file 0 { }
  result.status, result.info
}

-- A lost reply can follow publication. Consult the receipt under
-- the original grant before offering the operation again.
-- Moving the original publishes a new file revision. Drain its
-- view before taking the revision to move, then reopen the receipt.
-- The first drawing can start as a blank trial. Copy needs an
-- existing parent, unlike creating a session by path.
-- A trial copies a Personal drawing whatever was opened last.
fn perform live ref arr files.VIEWS Active, root ref std.fs.Root, s ref std.fs.Session, control wchan std.scene.host.Boot, requested files.Action -> std.fs.Status = {
  use std.fs
  if requested == files.UpdateDrawings || requested == files.CheckUpdate then {
    if requested == files.CheckUpdate && (!trial.owns trial.slot || !trial.canupdate ()) then return fs.Conflict
    let result = adoption.review s root (requested == files.UpdateDrawings)
    if result != fs.Ok || requested == files.CheckUpdate then return result
  }
  let action = match requested {
    files.ChooseTrial | files.Keep | files.CheckDrawings | files.UpdateDrawings => files.Browse
    files.StartTrial => files.Open
    _ => requested
  }
  let i = files.working
  if action == files.Update then {
    if !trial.owns trial.slot || !trial.canupdate () then return fs.Conflict
    if i < 0 && (files.vacant () < 0 || !room ()) then return fs.Full
  }
  if action == files.DiscardTrial then {
    let result = erase s SCRATCH trial.file
    if result == fs.Ok && i >= 0 && files.sheets[i].original == trial.file then {
      live[i].window = None
      detach (ref live[i]) i (clone control)
      stop (ref live[i]) i
    }
    return result
  }
  if requested == files.KeepTrial then {
    if i < 0 || files.sheets[i].original != trial.file then return fs.Offline
    if files.catalog.len == files.LIMIT then return fs.Full
    if files.catalog.len == 0 || files.catalog[0].desktop then {
      let created = fs.open s (folder false) (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
      if created.status == fs.Ok then {
        let closed = fs.close s created.file fs.SYNC (std.session.request ())
        if closed.status != fs.Ok then return closed.status
      } else if created.status != fs.Occupied then return created.status
    }
  }
  var reconciled = fs.Ok
  if requested == files.Review || requested == files.Keep then {
    reconciled = recovery.reconcile s files.choice requested
    if requested == files.Review then return reconciled
  }
  var revision = fs.any ()
  var target = fs.FileRef { }
  if action == files.Create || action == files.Duplicate then {
    if files.vacant () < 0 || !room () then return fs.Full
  }
  if action == files.Duplicate && i < 0 then {
    target = fs.FileRef { disk.id, (files.target files.choice).file }
    revision = files.choice.revision
  } else if action != files.Browse && action != files.Create && action != files.Open && !(action == files.Update && i < 0) then {
    if i < 0 || files.sheets[i].original == 0 then return fs.Offline
    let active = ref live[i]
    let owner = files.owner i
    target = fs.FileRef { views.filesystem owner.view, owner.file }
    if action == files.Close || action == files.Update || action == files.KeepTrial || action == files.Rename && !files.choice.desktop then {
      if !retire active i (clone control) then return fs.Busy
    }
    if action != files.Alias && !(action == files.Rename && files.choice.desktop) then {
      let retry = if action == files.Retry || requested == files.KeepTrial && files.sheets[i].unsaved then {
        var held = if owner.view == views.PERSONAL then Some fs.Root { clone root.tx } else views.root owner.view
        if let supplied = held then {
          var source = supplied
          let grant, access = fs.connect (ref source) fs.Ordinary (views.scope owner.view) target.file
          if grant != fs.Ok then return grant
          access
        } else return fs.Missing
      } else None
      let checked = saved active retry
      files.sheets[i].unsaved = checked != fs.Ok
      if checked != fs.Ok then return checked
      revision = active.revision
      if action == files.Close || action == files.Retry then {
        if owner.view == views.PERSONAL then for j in 0..files.catalog.len {
          let item = ref files.catalog[j]
          if item.id == target.file && !item.conflict then item.revision = revision
        }
        if action == files.Close then stop active i
        return fs.Ok
      }
      if action == files.Update && !fs.same revision trial.reviewed.revision then return fs.Conflict
    }
  }
  var row = files.choice
  var changedat = fs.any ()
  if action != files.Open && action != files.Browse then {
    let name = files.name
    if action != files.Rename && action != files.Update && files.catalog.len == files.LIMIT then return fs.Full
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
    if action == files.Update && receipt.file != trial.origin.id then return fs.Conflict
    changedat = receipt.revision
    row = files.Entry { id = receipt.file, desktop = action == files.Alias || action == files.Rename && files.choice.desktop }
    if action == files.Rename && !row.desktop || action == files.KeepTrial || action == files.Update && i >= 0 then stop (ref live[i]) i
    if action == files.KeepTrial then trial.cleanup = erase s SCRATCH trial.file
    for b in name { push row.name b }
    files.committed = true
  }
  if action != files.Open then {
    let refreshed = refresh s (requested != files.CheckDrawings && requested != files.UpdateDrawings)
    if reconciled != fs.Ok then return reconciled
    if refreshed != fs.Ok then return refreshed
    if action == files.Browse || action == files.Alias then return fs.Ok
    files.choice = row
  }
  let outside = requested != files.StartTrial && row.view != views.PERSONAL
  var base = fs.Root { clone root.tx }
  var own = fs.Session { }
  if outside then {
    let entered, supplied, access = views.enter row.view
    if entered != fs.Ok then return entered
    base = try supplied
    own = try access
    let resolved, done = views.inspect row (ref own)
    if resolved != fs.Ok || done then return resolved
  } else {
    own.tx = s.tx
    own.rx = s.rx
    own.busy = s.busy
  }
  let shown = openrow live (ref base) (ref own) row control requested changedat
  if !outside then {
    s.tx = own.tx
    s.rx = own.rx
    s.busy = own.busy
  }
  shown
}

-- The root and session belong to the row's view. Personal lends its own
-- session for the duration, so both kinds of view share this one path.
fn openrow live ref arr files.VIEWS Active, root ref std.fs.Root, s ref std.fs.Session, chosen files.Entry, control wchan std.scene.host.Boot, requested files.Action, changedat std.fs.Token -> std.fs.Status = {
  use std.fs
  var row = chosen
  var selected = std.session.Record { }
  if requested == files.StartTrial then {
    if files.vacant () < 0 || !room () then return fs.Full
    if trial.cancelled then return fs.Busy
    let clear = erase s SCRATCH 0
    if clear != fs.Ok then return clear
    let made, record = snapshot s
    if made != fs.Ok then return made
    row.view = views.PERSONAL
    row.id = record.target.file
    selected = record
  } else {
    let expected = files.offer
    files.offer = None
    let result, record = selection s row.id
    if result != fs.Ok then return result
    if !row.desktop && !fs.same changedat (fs.any ()) && !fs.same record.revision changedat then return fs.Conflict
    if let prior = expected then {
      if prior.view != row.view || !matches prior.record record then return fs.Conflict
    }
    selected = record
  }
  let shown = launch live row.view root s row.id control selected requested
  if requested == files.StartTrial && shown != fs.Ok then {
    let removed = erase s SCRATCH row.id
    if removed != fs.Ok then print "home: trial cleanup failed " (u32 removed) "\n"
  }
  shown
}

-- This path belongs to the private workspace, outside both user folders.
-- Only one trial can own it. A previous boot may have left a scratch file.
const SCRATCH str = "Trial"

fn erase s ref std.fs.Session, path str, expected int -> std.fs.Status = {
  use std.fs
  let r = fs.open s path fs.READ (fs.any ())
  if r.status == fs.Missing then return fs.Ok
  if r.status != fs.Ok then return r.status
  var result = fs.Conflict
  if expected == 0 || expected == r.info.file then {
    result = (fs.delete s r.file (std.session.request ())).status
  }
  let _ = fs.close s r.file 0 { }
  result
}

fn snapshot s ref std.fs.Session -> std.fs.Status, std.session.Record = {
  use std.fs std.session
  let id = session.request ()
  var source = fs.Result { }
  if trial.origin.id != 0 then {
    let r = fs.lookup s trial.origin.id
    if r.status != fs.Ok then return r.status, session.Record { }
    if !fs.same r.info.revision trial.origin.revision || r.info.file != trial.origin.id then {
      let _ = fs.close s r.file 0 { }
      return fs.Conflict, session.Record { }
    }
    source = r
  }
  let status, record = session.snapshot s SCRATCH trial.hash id (if trial.origin.id == 0 then None else Some source)
  if trial.origin.id != 0 then { let _ = fs.close s source.file 0 { } }
  status, record
}

fn request service wchan arr byte, entry arr 32 byte -> int, opt cap prog std.open_file.OpenFile = sys.prepare.ask service entry (sourceof std.open_file.OpenFile)
fn hold service wchan arr byte, entry arr 32 byte, op sys.prepare.Op -> int, opt cap prog std.open_file.OpenFile = sys.prepare.keep service entry (sourceof std.open_file.OpenFile) op

fn prepare hash arr 32 byte -> int, opt cap prog std.open_file.OpenFile = {
  let service = if let tx = writer (ref preparer) then tx else return sys.prepare.NOCOMPILER, None
  request service hash
}

fn take value ref Service -> opt cap prog std.open_file.OpenFile = {
  let entry = value.entry
  value.entry = None
  entry
}

fn writer value ref Service -> opt wchan arr byte = {
  if let tx = value.tx then {
    value.tx = Some (clone tx)
    return Some tx
  }
  None
}

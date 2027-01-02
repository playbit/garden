-- The launcher supplies this page only when it has a filesystem and
-- can attach views. At most one operation is outstanding. The two
-- coroutines exchange ownership of the request and list at each turn.
type Action = enum#u32 Browse#0 | Open#1 | Create#2 | Rename#3 | Alias#4 | Duplicate#5 | Close#6 | Retry#7 | Review#8 | Keep#9 | ChooseTrial#10 | StartTrial#11 | KeepTrial#12 | DiscardTrial#13 | CheckUpdate#14 | Update#15 | CheckDrawings#16 | UpdateDrawings#17 | Thumbnails#18 | ReadFolder#19 | OpenLink#20 | NewBranch#21 | RenameBranch#22 | CloseBranch#23 | NewProject#24 | KeepVersion#25 | ShareProject#26 | RenameGarden#27 | ForgetGarden#28 | NewTalk#29

type Entry = rec
  view int,
  name buffer 255 byte,
  id int,
  desktop bool,
  target int,
  program arr 32 byte,
  interrupted bool,
  revision std.fs.Token,
  conflict bool,
  pair bool,
  combined bool,
  folder bool

const LIMIT int = 128

-- Enumeration yields between files. Present only the last complete
-- reply so every visible entry has its measured label.
global catalogvalid bool

type Stage = enum#u32 Starting#0 | Connecting#1 | Reading#2

global stage Stage
global opening bool
global began MonoTime
global tick opt MonoTime

fn deadline -> opt MonoTime = {
  var log = cell.deadline ()
  if let poll = tests.due () then log = Some (if let t = log then if t < poll then t else poll else poll)
  if let look = projects.due then log = Some (if let t = log then if t < look then t else look else look)
  if let t = tick then {
    if let other = log then { if other < t then return Some other }
    return Some t
  }
  log
}

fn updateclock = {
  tick = Some (monotime () + 1sec)
  std.ui.again ()
}

-- Navigation is safe during the initial listing. File commands need
-- the live catalog and the worker's single request slot.
fn locked -> bool = busy && !opening

fn ready -> bool = !busy && !opening

global listed bool
global catalog buffer LIMIT Entry
global rows buffer LIMIT Entry
global name buffer 255 byte
global committed bool

-- A sheet belongs to the resolved file in the view it was opened in,
-- independent of the row used to reach it.
const VIEWS int = std.scene.host.CLIENTS - 1

type Sheet = rec
  view int,
  original int,
  scene u32,
  entry arr 32 byte,
  sketch bool,
  unsaved bool

global sheets arr VIEWS Sheet
global working int = -1

fn attached t views.Target -> int = {
  if t.file > 0 then for i in 0..VIEWS { if views.equal (owner i) t then return i }
  -1
}

fn owner i int -> views.Target = views.Target { sheets[i].view, sheets[i].original }

-- The browser row of an open sheet's own file.
fn rowof i int -> int = if sheets[i].view == views.PERSONAL then sheets[i].original else views.visit (owner i) ""

fn vacant -> int = {
  for i in 0..VIEWS { if sheets[i].original == 0 then return i }
  -1
}

fn target row Entry -> views.Target = views.Target { row.view, (if row.desktop then row.target else row.id) }

fn current pane ref Browser -> int = {
  if views.dynamic pane.place.id then return attached (target (views.node pane.place.id).entry)
  let i = findfile pane.place.id
  if i < 0 then -1 else attached (target rows[i])
}

fn personal id int -> views.Target = views.Target { views.PERSONAL, id }
fn duplicable t int -> bool = t >= 0 && !rows[t].conflict && !std.ap.equal rows[t].program (arr 32 byte)

fn unsaved pane ref Browser -> bool = {
  let i = current pane
  i >= 0 && sheets[i].unsaved
}

fn sheetname i int -> buffer 255 byte = {
  var name = buffer 255 byte
  if sheets[i].view != views.PERSONAL then {
    for b in views.caption (owner i) { push name b }
    return name
  }
  let j = findfile sheets[i].original
  for b in if trial.owns i then trial.title else if j >= 0 then rows[j].name else "Drawing" {
    if name.len < 255 then push name b
  }
  name
}

type Binding = rec code arr 32 byte, argument arr 32 byte, missing bool

-- Set only for an explicit Open. Keep the original selection until Add
-- finishes, even if the selected row is an alias.
type Offer = rec view int, record std.session.Record

global offer opt Offer
global queries opt rchan arr 32 byte
global replies opt wchan Binding
global requests opt wchan Action

type Answer = rec
  status std.fs.Status,
  interrupted views.Target,
  folder bool,
  thumbnails bool,
  loaded bool

global answers opt rchan Answer
global busy bool
global pending Action
global status std.fs.Status
global source arr 32 byte

-- Only the live desktop services the gateway and file replies.
fn available -> bool = if requests then data.live else opening && data.live

-- Prepare the exact opener before publishing a blank or a copy.
-- Each request owns its task and receiver so a late reply cannot
-- reach another drawing or trial.
type Prepared = rec status int, program opt cap prog std.open_file.OpenFile

global creating arr 32 byte
global preparation opt task bool
global preparing opt rchan Prepared
global prepared Prepared

fn takeprogram value ref Prepared -> opt cap prog std.open_file.OpenFile = {
  let program = value.program
  value.program = None
  program
}

fn prepare entry arr 32 byte, reply wchan Prepared -> bool = {
  let status, program = drawings.prepare entry
  send reply Prepared { status, program }
}

fn built result opt Prepared = {
  preparation = None
  preparing = None
  if let p = result then {
    var r = p
    if let program = r.program then {
      prepared.program = Some program
      return dispatch pending
    }
    if r.status == sys.prepare.BUSY then return done (Some std.fs.Busy)
  }
  done (Some std.fs.Unavailable)
}

fn retained result int, text str = {
  if pending == UpdateDrawings && (updates.get (bywindow requester)).stopped then return done (Some std.fs.Ok)
  if result != 0 || !real.starts text "ready locally" then return done (Some std.fs.Unavailable)
  if pending == StartTrial then {
    busy = false
    trial.prepare ()
  } else if pending == Create || pending == Duplicate || pending == UpdateDrawings then {
    let tx, rx = channel Prepared 1
    preparing = Some rx
    let entry = if pending == UpdateDrawings then (updates.get (bywindow requester)).target.hash else creating
    preparation = Some (spawn coro prepare entry tx)
    std.ui.again ()
  } else dispatch pending
}

-- Source reads the immutable closure. The declaration is checked before
-- supplying a grant even when a binary with this code hash is cached.
fn resolve hash arr 32 byte = {
  if !real.queue real.AskOpener 0 "std.open_file.OpenFile" (fs.shared.hex hash) "" then resolvedentry (-1) "" ""
}

-- An installed program with an incompatible argument cannot be
-- repaired by fetching it again.
fn resolvedentry result int, text str, hash str = {
  if result > 0 && pending == Open && real.queue real.AskStatus (-1) "" hash "" then return
  let answer = binding result text
  select { send replies answer _ => { } }
}

fn binding result int, text str -> Binding = {
  if result == 0 && text.len == 130 && text[64] == 32 && look.ishex text[0..64] && look.ishex text[65..129] then {
    return Binding { look.unhex text[0..64], look.unhex text[65..129], false }
  }
  Binding { }
}

fn checked result int, text str = {
  let missing = match devices.retention result text {
    devices.Missing | devices.Fetching | devices.Failed => true
    _ => false
  }
  select { send replies Binding { missing = missing } _ => { } }
}

fn dispatch action Action = {
  select {
    send requests action ok => if !ok then done None
    default => done None
  }
}

-- The running trial can outlive its Source pin. Retain the exact
-- tested opener again before the worker retires the original view.
fn trialrequest action Action = {
  if busy then return
  offer = None
  status = std.fs.Ok
  pending = action
  working = if action == Update then attached (personal trial.origin.id) else trial.slot
  busy = true
  committed = false
  std.ui.again ()
  if action == Update then {
    if !real.queue real.AskOnDemand (-1) "" (fs.shared.hex trial.hash) "" then done (Some std.fs.Unavailable)
  } else dispatch action
}

fn measure = {
  most = 1
  for i in 0..rows.len {
    var r = std.ui.latin.shaperun rows[i].name (std.ui.latin.medium ())
    let cost = panel.packets r 0 r.glyphs.len
    shorten[i] = cost > NAMEPACKETS || rows[i].name.len > 96
    most = look.max most (look.min cost NAMEPACKETS)
  }
}

fn branching action Action -> bool = action == NewBranch || action == NewTalk || action == RenameBranch || action == CloseBranch || action == KeepVersion || action == ShareProject

fn ask pane ref Browser, action Action = {
  if busy || opening && action != Browse then return
  if opening then {
    measure ()
    began = monotime ()
    updateclock ()
  }
  if branching action then return projects.submit pane action
  if action == NewProject then return projects.create pane
  if action == RenameGarden || action == ForgetGarden then return pair.submit pane
  requester = pane.window
  offer = None
  if action != Close then working = if action == CheckDrawings || action == UpdateDrawings then -1 else current pane
  if action == Review || action == Keep then {
    let i = original pane.place.id
    if i < 0 || !rows[i].pair || working >= 0 then return
    if action == Keep && !reviewing rows[i] then return
    keepsecond = std.fs.same pane.alternate rows[i].revision
    choice = rows[i]
  }
  if action == Duplicate then {
    let i = original pane.place.id
    if !duplicable i then return
    choice = rows[findfile pane.place.id]
    choice.revision = rows[i].revision
    creating = if working >= 0 then sheets[working].entry else rows[i].program
  }
  if action == Rename || action == Alias then {
    let i = findfile pane.place.id
    if working < 0 || i < 0 then return
    choice = rows[i]
  }
  if action == OpenLink then {
    status = std.fs.Ok
    if let s = links.unseen pane then return projects.seek pane s
    trim pane.note
    status = links.open pane
    pending = Open
    if status != std.fs.Ok then return std.ui.again ()
  }
  pending = if action == OpenLink then Open else action
  committed = false
  busy = true
  status = std.fs.Ok
  std.ui.again ()
  if action == Create || action == Duplicate || action == Rename || action == Alias then {
    trim name
    for b in pane.input[0..pane.field.len] {
      if b == 47 || b < 32 then {
        done (Some std.fs.Invalid)
        return
      }
      push name b
    }
    if name.len == 0 || data.same name "." || data.same name ".." then {
      done (Some std.fs.Invalid)
      return
    }
  }
  if action == UpdateDrawings then {
    if !real.queue real.AskOnDemand (-1) "" (fs.shared.hex (updates.get pane).target.hash) "" then done (Some std.fs.Unavailable)
    return
  }
  if action == Create then creating = (programs.current ()).hash
  if action == Create || action == Duplicate then {
    if std.ap.equal creating (arr 32 byte) || !real.queue real.AskOnDemand (-1) "" (fs.shared.hex creating) "" then done (Some std.fs.Unavailable)
  } else dispatch pending
}

-- An exit can arrive during an unrelated request. Keep it on the
-- original file until a successful Open, without completing that request.
fn answer result opt Answer = {
  use std.ui
  let pane = bywindow frame.FILES
  let reply = if let r = result then r else return done None
  if reply.thumbnails then {
    pictures.pending = false
    if !reply.loaded then return
    pictures.sending = true
    replaceimage = true
    return ui.again ()
  }
  if reply.folder then return ui.again ()
  if reply.interrupted.file == 0 then return done (Some reply.status)
  if reply.interrupted.view != views.PERSONAL then {
    let row = views.place reply.interrupted
    if row != 0 then (views.node row).entry.interrupted = true
    return ui.again ()
  }
  if reply.interrupted.file == trial.file then trial.interrupted ()
  let i = findfile reply.interrupted.file
  if i >= 0 then {
    rows[i].interrupted = true
    checkeditors ()
    if !busy && pane.editing == Browse && status == std.fs.Ok then {
      reveal pane reply.interrupted.file
      frame.open frame.FILES
    }
  }
  ui.again ()
}

-- Show the failure first, but let the person return to the live
-- drawing to finish a stroke before retrying.
-- A name field may outlive its drawing when Close comes from the
-- Window menu. Leave a draft for a different file alone.
-- The original may be in a folder that nobody has opened.
fn done result opt std.fs.Status = {
  use std.fs std.ui
  let pane = bywindow requester
  prepared.program = None
  busy = false
  for i in 0..catalog.len {
    let prior = findfile catalog[i].id
    catalog[i].interrupted = prior >= 0 && rows[prior].interrupted
  }
  if !opening || catalogvalid then rows = catalog
  listed = catalogvalid
  devices.refresh ()
  measure ()
  tick = None
  let initial = opening
  if listed then opening = false
  if let r = result then status = r else {
    status = fs.Offline
    answers = None
    listed = false
    requests = None
  }
  if pending == CheckDrawings || pending == UpdateDrawings then {
    updates.finished pane status
    status = fs.Ok
    return
  }
  if pending == StartTrial || pending == ChooseTrial || pending == KeepTrial || pending == DiscardTrial || pending == CheckUpdate || pending == Update then {
    trial.finished pending status
    status = fs.Ok
    return
  }
  if status != fs.Ok && working >= 0 && sheets[working].unsaved then {
    pane.editing = Browse
    reveal pane (rowof working)
  }
  checkeditors ()
  views.stale ()
  if pending != Close && (status == fs.Ok || committed || unsaved pane) then {
    pane.editing = Browse
    if frame.front () == pane.window then ui.letgo ()
  }
  if status == fs.Ok then {
    if pending == Review then {
      inspected = choice.id
      compared = choice.revision
      newimage ()
    }
    if pending == Alias then {
      expand pane DESKTOP
      if depth DESKTOP pane.place.root < 0 then visit pane GARDEN pane.place.id
    }
    if pending == Open || pending == Create || pending == Rename || pending == Duplicate then {
      if choice.view == views.PERSONAL then {
        let opened = findfile sheets[working].original
        if opened >= 0 then rows[opened].interrupted = false
        reveal pane choice.id
      } else {
        let row = views.visit views.Target { choice.view, choice.id } choice.name
        if row != 0 then reveal pane row
        if working >= 0 then {
          let own = views.visit (owner working) choice.name
          if own != 0 then (views.node own).entry.interrupted = false
        }
        if let t = views.text then {
          views.text = None
          if let root = views.root t.view then launch.edit pane.window t.view root fs.FileRef { views.filesystem t.view, t.file } (views.caption views.Target { t.view, choice.id }) (views.path t) { }
          return ui.again ()
        }
        if views.exact choice.view then {
          if views.seen.drawing then replaceimage = true
          return ui.again ()
        }
      }
    }
    if pane.place.id > 0 && findfile pane.place.id < 0 then reveal pane DRAWINGS
  }
  if initial then return ui.again ()
  if status != fs.Ok || pending == Alias || pending == Browse || pending == Retry then frame.open pane.window else if pending != Close && working >= 0 then frame.open (frame.SHEET - working)
  ui.again ()
}

fn checkeditors = {
  for i in 0..BROWSERS {
    let pane = ref windows[i]
    if pane.editing == Browse || pane.editing == Create || pane.editing == OpenLink || branching pane.editing then continue
    let valid = if pane.editing == Duplicate then duplicable (original pane.place.id) else current pane >= 0
    if !valid then {
      pane.editing = Browse
      if frame.front () == pane.window then std.ui.letgo ()
    }
  }
}

fn edit pane ref Browser, action Action, name str = {
  if branch.active pane then return
  if !ready () || pane.editing != Browse then return
  frame.open pane.window
  if requester == pane.window then {
    offer = None
    status = std.fs.Ok
  }
  (updates.get pane).phase = updates.Closed
  pane.editing = action
  pane.ticket = 0
  trim pane.note
  let _ = std.ui.set (ref pane.field) pane.input name
  pane.field.anchor = 0
  pane.focus = true
  keywish = HOMEKEYS
  std.ui.again ()
}

-- A paste into the prompt goes in whole or not at all. The field drops line
-- ends, so they take no room.
fn pasted pane ref Browser, text str, large bool = {
  let f = ref pane.field
  var n = f.len - (look.max f.anchor f.caret - look.min f.anchor f.caret)
  for b in text { if b != 10 && b != 13 then n = n + 1 }
  trim pane.note
  if large || n > pane.input.len - 1 then data.add128 (ref pane.note) (if pane.editing == NewTalk then "That is too long for the first message. Start with less, and add the rest in the conversation." else "That is too long to paste here.") else if !std.ui.paste f pane.input text then data.add128 (ref pane.note) "This text has characters that cannot be pasted here."
  std.ui.again ()
}

fn error pane ref Browser -> str = {
  use std.fs
  if unsaved pane && status == fs.Busy then return "Finish the stroke before saving."
  if unsaved pane then return "Changes are still in memory. Retry the save before closing."
  if committed then return "File saved. Could not open the drawing."
  if pending == Create && status == fs.Unavailable && programs.custom () then return "Could not prepare the default Sketch version. Retry or revert to Original. No drawing was created."
  match status {
    fs.Busy => "Home is busy. Try again."
    fs.Occupied => "That name is already taken."
    fs.Invalid => if pane.editing == OpenLink then "This is not a link to a file in Garden." else if pane.editing == Browse then "This session could not be opened." else "Use one name without a slash."
    fs.DanglingAlias => "This alias has lost its drawing."
    fs.Full => "No room for another file or view."
    fs.Conflict => "The file changed. Open it again to continue."
    fs.Unavailable => "The saved program is unavailable."
    fs.Denied => "No permission to change this file."
    fs.Missing => if pane.editing == OpenLink || choice.view != views.PERSONAL then "This link leads to nothing you can open. The branch may be closed, or you may not have access." else "The file could not be found."
    fs.Damaged => "This drawing could not be read."
    _ => "The filesystem is unavailable."
  }
}

fn button key int, text str, icon std.ui.icons.Icon, primary bool -> bool = (pushed key text icon primary).clicked && !locked ()

fn pushed key int, text str, icon std.ui.icons.Icon, primary bool -> std.ui.Press = {
  std.ui.press key { row = true, across = std.ui.Center, h = 24, padx = 8, gap = 5, color = (if primary then look.colors.accent else look.colors.button), hover = (if primary then look.colors.strong else look.colors.selected), radius = 6 } { _ =>
    look.icon icon (look.ink primary)
    std.ui.label text (look.ink primary) 12 false
  }
}

-- Across three windows, reserve up to 48 outline rows and 24 directory
-- rows per viewport, plus overscan on both sides of each. Use the window
-- height as an upper bound even before the first layout or after resize.
-- Short catalogs fit at the standard spacing even on a tall display.
fn rowheight height int -> int = if rows.len + sources.nodes.len + views.nodes.len + data.ncells <= 32 then 26 else look.max 26 ((height + 47) / 48)

-- Reserve room for the outline and the longest simultaneous detail list.
global most int = 1

fn listcost pane ref Browser -> int = {
  use std.ui
  let n = ui.winh / rowheight ui.winh + 2 + 2 * ui.OVERSCAN
  let list = pane.place.id == DRAWINGS || pane.place.id == DESKTOP || pane.place.id == SESSIONS || pane.place.id == OFFLINE
  let extra = if sources.here pane.place.id then (n / 2 + ui.OVERSCAN + 1) * 7 else if list then look.min rows.len (n / 2 + ui.OVERSCAN + 1) * (most + 6) else if views.long pane.place.id then (n / 2 + ui.OVERSCAN + 1) * (most + 6) else if pane.place.id == CELLS then data.ncells * 8 else if running.item pane.place.id then 330 else if pane.place.id == APPEARANCE then 240 else if pane.place.id == INSTANCES then 152 + data.nmachines * 5 else if pane.place.id == HOSTED then 180 else 2 * most + 112
  look.min (rows.len + BUILTINS + sources.nodes.len + views.nodes.len + data.ncells) n * (look.max 2 most + 5) + extra
}

-- Alternating fonts can take one scene node per character. Leave room
-- for the outline and directory in all three windows. Each occurrence
-- also consumes the full source byte count before clipping, even when
-- another window has shaped the same name.
-- Keep both ends of such names, including any distinguishing number.
-- Only the label changes. Opening and renaming use the complete entry.
const NAMEPACKETS int = 5

global shorten arr LIMIT bool

fn caption name str, ink u64 = std.ui.cutat name ink std.ui.Start (std.ui.latin.medium ()) (12 * 64)

fn filename i int, ink u64 = {
  let name = rows[i].name
  if !shorten[i] then {
    caption name ink
    return
  }
  var label = buffer 11 byte
  let first = std.ui.latin.prefix name 4
  var end = look.max first (name.len - 4)
  while end < name.len && name[end] & 192 == 128 { end = end + 1 }
  for b in name[0..first] { push label b }
  for b in "..." { push label b }
  for b in name[end..name.len] { push label b }
  caption label ink
}

global choice Entry

fn browser pane ref Browser, w int, h int = {
  use std.ui
  pane.height = h
  let width = if w >= 720 then 247 else if w >= 620 then 216 else if w >= 560 then 202 else 166
  let show = !pane.hidden && w >= 480
  if frame.front () == pane.window && pane.editing == Browse && !locked () && !dialog () && !branch.active pane then {
    if (updates.get pane).phase == updates.Closed then keyboard pane else updates.keys pane
  }
  ui.box { row = true, w = ui.FILL, h = ui.FILL } {
    if show then {
      sidebar pane width
      ui.rect { w = 1, h = ui.FILL, color = look.colors.chromerule }
    }
    ui.box { w = ui.FILL, h = ui.FILL, clip = true } {
      ui.paint look.colors.window
      if !show then navigation pane
      let right = if show then w - width - 1 else w
      if branch.active pane then branch.view pane right else detail pane right
      if pane.editing != Browse && !busy then editor pane
      feedback pane
    }
  }
}

fn feedback pane ref Browser = {
  use std.ui std.ui.icons std.fs
  if pane.full && freewindow () >= 0 then pane.full = false
  if pane.full then ui.box { row = true, w = ui.FILL, pad = 8, across = ui.Center } {
    ui.cut "Close a browser to open another." look.colors.text ui.Start
    if button 47 "OK" icons.Checkmark false then {
      pane.full = false
      ui.again ()
    }
  }
  if requester != pane.window then {
    if unsaved pane && button 11 "Retry Save" icons.Reload false then ask pane Retry
    return
  }
  if !busy && !unsaved pane && status == fs.Unavailable then if let held = offer then {
    let record = held.record
    ui.box { w = ui.FILL, pad = 12, gap = 7, color = look.colors.window } {
      ui.cuttitle choice.name look.colors.text ui.Start
      ui.text (error pane) look.colors.text
      ui.para "Get this version from a publisher and keep it for offline use? It can read and edit this file." look.colors.text
      ui.para (std.base58.encode record.entry) look.colors.quiet
      ui.box { w = ui.FILL, row = true, gap = 8, along = ui.End } {
        if button 12 "Cancel" icons.Cross false then {
          offer = None
          status = fs.Ok
          ui.again ()
        }
        if !sharing.receiving () && button 13 "Get and Keep" icons.Plus true then sharing.keep record.entry
      }
    }
    return
  }
  if !opening && (status != fs.Ok || unsaved pane) then ui.box { w = ui.FILL, padx = 10, pady = 8, gap = 6, color = look.colors.window } {
    ui.para (error pane) look.colors.text
    if pending == Create && !committed && status == fs.Unavailable && programs.custom () && look.button 60 "Revert Default..." false then programs.review (programs.original ())
    if unsaved pane && button 11 "Retry Save" icons.Reload false then ask pane Retry
  }
  if opening then {
    if sources.here pane.place.id || depth pane.place.id INSTANCES >= 0 then return
    ui.box { w = ui.FILL, row = true, padx = 14, h = 42, gap = 8, across = ui.Center, color = look.colors.chrome } {
      look.icon icons.DiskDrive look.colors.text
      if busy then {
        caption (match stage {
          Starting => "Starting local file service..."
          Connecting => "Opening Personal..."
          Reading => "Checking drawings and aliases..."
        }) look.colors.text
        let seconds = (monotime () - began) / 1sec
        if seconds > 0 then ui.label (look.num2 seconds " s") look.colors.quiet 11 false
      } else {
        caption (if requests then "Could not list Personal" else "Restart Home to reconnect to Personal") look.colors.text
        if requests then { if button 58 "Try Again" icons.Reload false then ask pane Browse }
      }
    }
    return
  }
  if (updates.get pane).phase != updates.Closed then return
  if preparing then {
    ui.box { w = ui.FILL, row = true, padx = 10, pady = 10, across = ui.Center } {
      ui.cut "Preparing program..." look.colors.quiet ui.Start
      if look.button 61 "Cancel" false then {
        preparation = None
        preparing = None
        busy = false
        pane.focus = true
        ui.again ()
      }
    }
    return
  }
  if busy then ui.box { padx = 10, pady = 12 } {
    ui.text (if pending == Browse then "Refreshing Personal..." else if pending == Open then "Preparing drawing..." else if pending == Close || pending == Retry then "Saving..." else if pending == Create then "Creating drawing..." else if pending == Review then "Comparing saves..." else if pending == Keep then "Saving both drawings..." else "Opening...") look.colors.text
  }
}

fn copyname pane ref Browser -> buffer 255 byte = {
  var name = rows[findfile pane.place.id].name
  if name.len <= 250 then for b in " copy" { push name b }
  name
}

-- The footer disappears when editing starts. Keep the same field key.
-- An agent may not let a project out, so Share asks who pressed it
-- (sys.home.agents).
fn editor pane ref Browser = {
  use std.ui
  let prompt = match pane.editing {
    Create => "New drawing"
    Alias => "Desktop alias"
    Duplicate => "Private copy of the last save"
    OpenLink => "Open a link to a file"
    NewProject => "New project on this computer"
    NewBranch => "New branch from what is saved here"
    NewTalk => "New conversation"
    RenameBranch => "Rename this branch for everyone"
    CloseBranch => "Close this branch for everyone?"
    KeepVersion => "Keep the marked version?"
    ShareProject => "Share this project?"
    RenameGarden => "Your name for this Garden"
    ForgetGarden => "Forget this Garden?"
    _ => "Rename"
  }
  ui.box { row = true, w = ui.FILL, padx = 10, pady = 8, gap = 10, across = ui.Center, color = look.colors.window } {
    ui.title prompt look.colors.text
    if pane.editing == NewTalk then ui.cut (views.location (views.top (views.node pane.place.id).view)) look.colors.quiet ui.End
    if pane.editing == Create && programs.custom () then {
      ui.cut (programs.title programs.preferred) look.colors.quiet ui.End
      ui.label (look.short (std.base58.encode programs.preferred.hash)) look.colors.quiet 11 false
    }
  }
  if pane.note.len > 0 then ui.box { w = ui.FILL, padx = 10, pady = 6, color = look.colors.window } {
    ui.para pane.note look.colors.text
  } else if branching pane.editing then ui.box { w = ui.FILL, padx = 10, pady = 6, color = look.colors.window } {
    ui.para (projects.warning pane.editing (views.node pane.place.id).view) look.colors.quiet
  }
  if (pane.editing == ShareProject || pane.editing == ForgetGarden) && pane.note.len == 0 then ui.box { w = ui.FILL, padx = 10, pady = 6, color = look.colors.window } {
    ui.para (projects.promise pane) look.colors.text
  }
  if pane.editing == NewProject && pane.note.len == 0 then ui.box { w = ui.FILL, padx = 10, pady = 6, color = look.colors.window } {
    ui.para "It starts with a branch called Main and a small window to change. It stays on this computer unless you share it." look.colors.quiet
  }
  ui.key 80
  ui.box { row = true, w = ui.FILL, h = 44, padx = 10, gap = 6, across = ui.Center, color = look.colors.window } {
    if pane.focus then {
      ui.grab ()
      pane.focus = false
    }
    var cancel = false
    if frame.front () == pane.window then for i in 0..ui.keyn {
      if ui.keyevents[i].logical == ui.KEY_ESC then cancel = true
    }
    let submit = if pane.editing == CloseBranch || pane.editing == KeepVersion || pane.editing == ShareProject || pane.editing == ForgetGarden then {
      ui.rect { w = ui.FILL }
      false
    } else ui.latin.field 8 (ref pane.field) pane.input { w = ui.FILL, pad = 7, color = look.colors.window, border = 0.5, bordercolor = look.colors.outline, radius = 2 } look.colors.text (if pane.editing == OpenLink then "Paste a link (Command-V)" else if pane.editing == NewTalk then "What do you want to change?" else "Name") look.colors.quiet (ui.latin.medium ()) { what gesture text =>
      if what == ui.edit.PASTE then clip.requestpaste gesture
      what != ui.edit.PASTE && clip.publish text
    }
    if button 9 "Cancel" ui.icons.Cross false || cancel then {
      pane.editing = Browse
      if requester == pane.window then status = std.fs.Ok
      ui.letgo ()
      ui.again ()
    } else if pane.editing == ShareProject then {
      let p = pushed 10 "Share" ui.icons.Checkmark true
      if p.clicked && !locked () then if p.written then print "home: only a person can press Share\n" else ask pane ShareProject
    } else if button 10 (if pane.editing == Create then "Create" else if pane.editing == Duplicate then "Duplicate" else if pane.editing == Alias then "Make Alias" else if pane.editing == OpenLink then "Open" else if pane.editing == NewBranch || pane.editing == NewProject then "Create" else if pane.editing == NewTalk then "Start" else if pane.editing == CloseBranch then "Close Branch" else if pane.editing == KeepVersion then "Keep Version" else if pane.editing == ForgetGarden then "Forget" else "Rename") ui.icons.Checkmark true || submit then ask pane pane.editing
  }
}

-- Positive keys belong to the volume. A location is independent of both
-- the attached view and the order in which a directory was enumerated.
const GARDEN int = -1

const SESSIONS int = -2
const SYSTEMS int = -3
const PERSONAL int = -4
const DRAWINGS int = -5
const DESKTOP int = -6
const DEVICES int = -7
const OFFLINE int = -8
const INSTANCES int = -9
const LOCAL int = -10
const CELLS int = -11
const HOSTED int = -12
const PROGRAMS int = -13
const SKETCH int = -14
const FIND int = -15
const SOURCES int = -16
const PROJECT int = -17
const REFS int = -18
const DRAFTS int = -19
const AGENT int = -20
const NEW_CHAT int = -21
const SETTINGS int = -22
const NETWORK int = -23
const STORAGE int = -24
const DATE_TIME int = -25
const APPEARANCE int = -26
const ACCOUNT int = -27
const BUILTINS int = -ACCOUNT
const TOGGLES int = BUILTINS + sources.LIMIT + 1

type Place = rec root int, id int, target running.Target

-- The directory listing and open drawings are shared. Each window owns
-- its visits, outline and name field. UI scroll keys include the frame ID.
const BROWSERS int = 3

type Browser = rec
  window int,
  place Place,
  history arr 32 Place,
  cursor int,
  last int,
  hidden bool,
  toggled arr TOGGLES bool,
  scrollto bool,
  input arr 255 byte,
  field std.ui.Field,
  editing Action,
  focus bool,
  height int,
  full bool,
  version arr 32 byte,
  alternate std.fs.Token,
  ticket int,
  friend u64,
  note buffer 128 byte

global windows arr BROWSERS Browser
global requester int = frame.FILES

fn bywindow window int -> ref Browser = {
  let pane = ref windows[frame.FILES - window]
  if pane.window == 0 then {
    pane.window = window
    pane.place = Place { root = GARDEN, id = GARDEN }
  }
  pane
}

fn freewindow -> int = {
  for i in 1..BROWSERS { if frame.index (frame.FILES - i) < 0 then return i }
  -1
}

-- Gives the window of a free slot. All folders in it are as they are at
-- first.
fn begin slot int -> int = {
  let window = frame.FILES - slot
  windows[slot] = Browser { window = window }
  for i in 0..views.nodes.len { views.nodes[i].toggled[slot] = false }
  window
}

fn separate pane ref Browser = {
  let i = freewindow ()
  pane.full = i < 0
  if pane.full then {
    std.ui.again ()
    return
  }
  let id = pane.place.id
  let root = if folder id then id else parent id
  let window = begin i
  appearance.page.forms[i] = appearance.page.Form { }
  let other = ref windows[i]
  showplace other Place { root, id, pane.place.target }
  expand other root
  frame.open window
}

fn homecommand -> str = if (bywindow frame.FILES).editing == Browse then "Reveal in Home" else "Return to Home"

fn home id int = {
  let primary = bywindow frame.FILES
  if primary.editing == Browse then visit primary GARDEN id
  frame.open frame.FILES
}

fn itemkey id int -> int = if id < -BUILTINS then 5000 - id else if id < 0 then -id else 100 + findfile id

fn findfile id int -> int = {
  for i in 0..rows.len { if rows[i].id == id then return i }
  -1
}

fn setting id int -> bool = id <= NETWORK && id >= ACCOUNT

fn parent id int -> int = {
  if running.item id then return CELLS
  if sources.dynamic id then return (sources.node id).parent
  if views.dynamic id then return (views.node id).parent
  if setting id then return SETTINGS
  if id == NEW_CHAT then return AGENT
  if id == AGENT || id == PROJECT || id == DRAFTS then return SOURCES
  if id == REFS then return PROJECT
  if id > 0 then {
    let i = findfile id
    return if i >= 0 && rows[i].desktop then DESKTOP else DRAWINGS
  }
  if id == PERSONAL then return SYSTEMS
  if id == DRAWINGS || id == DESKTOP then return PERSONAL
  if id == OFFLINE then return DEVICES
  if id == LOCAL || id == HOSTED then return INSTANCES
  if id == CELLS then return LOCAL
  if id == SKETCH || id == FIND then return PROGRAMS
  if id == GARDEN then return 0
  GARDEN
}

fn title id int -> str = {
  if id == SESSIONS then return "Sessions"
  if id == SYSTEMS then return "File Systems"
  if id == PERSONAL then return "Personal"
  if id == DRAWINGS then return "Drawings"
  if id == DESKTOP then return "Desktop"
  if id == DEVICES then return "Devices"
  if id == OFFLINE then return "Offline Drawings"
  if id == INSTANCES then return "Instances"
  if id == LOCAL then return "This instance"
  if id == CELLS then return "Running Cells"
  if id == HOSTED then return "Playbit Workers"
  if id == PROGRAMS then return "Programs"
  if id == SKETCH then return "Sketch"
  if id == FIND then return "Find a Program..."
  if id == AGENT then return "Agent Branches"
  if id == NEW_CHAT then return "New Conversation..."
  if id == SOURCES then return "Sources"
  if sources.dynamic id then return (sources.node id).name
  if views.dynamic id then return views.title id
  if id == PROJECT then return "Garden"
  if id == REFS then return "Refs"
  if id == DRAFTS then return "Private branches"
  if id == SETTINGS then return "Settings"
  if id == NETWORK then return "Network"
  if id == STORAGE then return "Storage"
  if id == DATE_TIME then return "Date & Time"
  if id == APPEARANCE then return "Appearance"
  if id == ACCOUNT then return "Account"
  "My Garden"
}

fn symbol pane ref Browser, id int -> std.ui.icons.Icon = {
  use std.ui.icons
  if id > 0 then return if parent id == DESKTOP then icons.ArrowNorthEast else icons.File
  if views.dynamic id then return views.symbol id (expanded pane id)
  if id == SESSIONS then return icons.Session
  if id == SYSTEMS then return icons.DiskDrive
  if id == PERSONAL then return icons.Volume
  if id == DRAWINGS then return if expanded pane id then icons.FolderOpen else icons.Folder
  if id == DESKTOP then return icons.Display
  if id == CELLS || running.item id then return icons.Volume
  if id == INSTANCES then return icons.Window
  if id == DEVICES then return icons.Display
  if id == OFFLINE then return icons.DiskDrive
  if id == LOCAL then return icons.Window
  if id == HOSTED then return icons.Globe
  if id == PROGRAMS then return icons.Things
  if id == SKETCH then return icons.PencilLine
  if id == FIND then return icons.Plus
  if id == SOURCES then return icons.Binary
  if id == REFS || id == DRAFTS then return icons.Branch
  if id == AGENT then return icons.Bot
  if id == NEW_CHAT then return icons.Plus
  if sources.dynamic id then {
    let n = sources.node id
    if n.kind == sources.Work then return icons.Branch
    if n.kind == sources.Chat then return icons.Talk
    if n.kind == sources.Changes then return icons.Copy
    if n.kind == sources.History then return icons.BookOpen
    if n.kind == sources.Branch || n.kind == sources.Draft then return icons.Branch
    if n.kind == sources.Binary then return icons.Binary
    if n.kind == sources.Definition then return if data.same n.tag "fn" then icons.Fn else icons.Binary
  }
  if id == PROJECT || sources.dynamic id then return if expanded pane id then icons.FolderOpen else icons.Folder
  if id == SETTINGS then return icons.Table1d
  if id == NETWORK then return icons.Globe
  if id == STORAGE then return icons.DiskDrive
  if id == DATE_TIME then return icons.Garden
  if id == APPEARANCE then return icons.Things
  if id == ACCOUNT then return icons.Person
  icons.Finder
}

fn folder id int -> bool = {
  if sources.dynamic id then {
    let kind = (sources.node id).kind
    return kind == sources.Code || kind == sources.Work || kind == sources.Namespace || kind == sources.Branch
  }
  if views.dynamic id then return views.folder id
  if sources.here id then return id != NEW_CHAT
  id == GARDEN || id == SYSTEMS || id == PERSONAL || id == DRAWINGS || id == DESKTOP || id == DEVICES || id == INSTANCES || id == LOCAL || id == CELLS || id == PROGRAMS || id == SETTINGS
}

-- The files of a project are so many that each has its flags in its row.
fn toggled pane ref Browser, id int -> bool = if views.dynamic id then (views.node id).toggled[frame.FILES - pane.window] else pane.toggled[-id]

fn toggle pane ref Browser, id int, on bool = {
  if views.dynamic id then (views.node id).toggled[frame.FILES - pane.window] = on else pane.toggled[-id] = on
}

fn expanded pane ref Browser, id int -> bool = folder id && toggled pane id != (id >= DRAWINGS)
fn expand pane ref Browser, id int = { if folder id then toggle pane id (id < DRAWINGS) }

fn depth id int, root int -> int = {
  var n = id
  for d in 0..sources.PARTS + 6 {
    if n == root then return d
    if n == 0 then break
    n = parent n
  }
  -1
}

fn showplace pane ref Browser, target Place = {
  (updates.get pane).phase = updates.Closed
  if pane.place.id == FIND || sources.runnable pane.place.id != 0 then {
    finder.leave pane.window
    trim (finder.page pane.window).message
  }
  if pane.place.id == DATE_TIME || pane.place.id == APPEARANCE || views.dynamic pane.place.id then trim (finder.page pane.window).message
  work.leave pane
  pane.place = target
  if running.item target.id then running.selectcell pane
  if target.id == CELLS then expand pane CELLS
  (work.page pane).focus = target.id == NEW_CHAT
  if target.id == SETTINGS || target.id == AGENT || sources.dynamic target.id && (sources.node target.id).kind == sources.Work then expand pane target.id
  if target.id == SKETCH || target.id == SOURCES || target.id == PROGRAMS then programs.refresh ()
  if target.id == SOURCES then {
    expand pane SOURCES
    expand pane PROJECT
    expand pane REFS
  }
  if target.id == FIND then {
    let p = finder.page pane.window
    p.focus = true
    finder.refresh ()
  }
  if pane.place.id > 0 && findfile pane.place.id < 0 then pane.place.id = DRAWINGS
  if depth pane.place.id pane.place.root < 0 then pane.place.root = GARDEN
  var p = pane.place.id
  while p != pane.place.root {
    p = parent p
    expand pane p
  }
  pane.scrollto = true
  if requester == pane.window && !unsaved pane then {
    offer = None
    status = std.fs.Ok
  }
  std.ui.again ()
}

fn visit pane ref Browser, root int, id int = {
  if locked () || pane.editing != Browse || root == pane.place.root && id == pane.place.id then return
  if !branch.leave pane then return
  pane.history[pane.cursor] = pane.place
  if pane.cursor == pane.history.len - 1 then {
    for i in 1..pane.history.len { pane.history[i - 1] = pane.history[i] }
  } else pane.cursor = pane.cursor + 1
  pane.last = pane.cursor
  var dest = Place { root = root, id = id }
  if pane.place.id == id then dest.target = pane.place.target
  showplace pane dest
}

fn travel pane ref Browser, step int = {
  if locked () || pane.editing != Browse || pane.cursor + step < 0 || pane.cursor + step > pane.last then return
  if !branch.leave pane then return
  pane.history[pane.cursor] = pane.place
  pane.cursor = pane.cursor + step
  showplace pane pane.history[pane.cursor]
}

fn reveal pane ref Browser, id int = visit pane (if depth id pane.place.root >= 0 then pane.place.root else GARDEN) id

fn up pane ref Browser = {
  if pane.place.root != GARDEN then visit pane (parent pane.place.root) pane.place.id
}

fn activate pane ref Browser = {
  if locked () || pane.editing != Browse then return
  let id = pane.place.id
  if folder id then {
    expand pane id
    visit pane id id
    std.ui.again ()
  } else if id > 0 then {
    if !ready () then return
    let i = findfile id
    if i < 0 then return
    let t = original id
    if t >= 0 && rows[t].conflict then {
      if rows[t].pair && !reviewing rows[t] then ask pane Review
      return
    }
    choice = rows[i]
    ask pane Open
  } else if views.dynamic id then {
    if !ready () || !views.opens id then return
    choice = (views.node id).entry
    ask pane Open
  } else if running.item id then separate pane else if sources.dynamic id then {
    let n = sources.node id
    if n.kind == sources.Draft then revision.reopen n.tag else separate pane
  } else if id == SKETCH then revision.show (programs.selected pane).hash 0
}

fn disclose pane ref Browser, id int = {
  if branch.active pane then return
  if !folder id || locked () || pane.editing != Browse then return
  if expanded pane id && depth pane.place.id id > 0 then reveal pane id
  toggle pane id (!toggled pane id)
  std.ui.again ()
}

-- Puts the rows of a window's outline in an empty buffer. Gives the number
-- of the chosen one.
fn makeoutline pane ref Browser, outline ref buffer int -> int = {
  if sources.dynamic pane.place.root then return sources.tree pane outline pane.place.root 0
  if views.dynamic pane.place.root then return views.tree pane outline pane.place.root 0
  var selected = 0
  for n in 1..BUILTINS + 1 {
    let id = -n
    if id == DEVICES then selected = views.outline pane outline selected
    if depth id pane.place.root < 0 then continue
    var p = id
    while p != pane.place.root && expanded pane (parent p) { p = parent p }
    if p != pane.place.root then continue
    if id == pane.place.id then selected = outline.len
    push outline id
    if id == CELLS && expanded pane id then {
      data.wantcells ()
      for i in 0..data.ncells {
        let key = data.cells[i].key
        if key == pane.place.id then selected = outline.len
        push outline key
      }
    }
    if id == REFS && expanded pane id then selected = sources.outline pane outline selected
    if id == NEW_CHAT && pane.place.root != NEW_CHAT then selected = work.outline pane outline selected
    if id == DRAFTS && expanded pane id then selected = sources.drafts pane outline selected
    if (id == DRAWINGS || id == DESKTOP) && expanded pane id then for r in rows {
      if r.desktop != (id == DESKTOP) then continue
      if r.id == pane.place.id then selected = outline.len
      push outline r.id
    }
  }
  selected
}

fn keyboard pane ref Browser = {
  use std.ui
  let n = ui.keys ()
  for k in 0..n {
    let key = ui.keyevents[k]
    var outline = buffer int
    let i = makeoutline pane (ref outline)
    let id = pane.place.id
    if key.modifiers == std.scene.MOD_META then {
      if key.logical == 119 then frame.close pane.window
      if key.logical == 111 then activate pane
      if key.logical == 105 then home id
      if key.logical == 91 then travel pane (-1)
      if key.logical == 93 then travel pane 1
      if key.logical == ui.KEY_UP then up pane
    } else if key.logical == ui.KEY_ESC && running.item id then {
      (running.page pane).confirm = false
      ui.again ()
    } else if key.logical == ui.KEY_ENTER then activate pane else if key.logical == ui.KEY_LEFT then {
      if expanded pane id then disclose pane id else if id == pane.place.root then up pane else reveal pane (parent id)
    } else if key.logical == ui.KEY_RIGHT then {
      if folder id && !expanded pane id then disclose pane id else if i + 1 < outline.len && parent outline[i + 1] == id then reveal pane outline[i + 1]
    } else if key.logical == ui.KEY_UP && i > 0 then reveal pane outline[i - 1] else if key.logical == ui.KEY_DOWN && i + 1 < outline.len then reveal pane outline[i + 1]
  }
  ui.used n
}

fn navbutton key int, icon std.ui.icons.Icon, enabled bool -> bool = {
  use std.ui
  let p = ui.press key { w = 26, h = 24, gap = -16, across = ui.Center, along = ui.Center, radius = 4, hover = (if enabled then look.colors.button else look.colors.chrome) } {
    look.icon icon look.colors.text
    if !enabled then ui.rect { w = 16, h = 16, color = look.colors.veil }
  }
  p.clicked && enabled
}

fn navigation pane ref Browser = {
  use std.ui
  ui.box { w = ui.FILL, row = true, h = 40, padx = 7, across = ui.Center } {
    if navbutton 21 ui.icons.ChevronLeft (pane.cursor > 0) then travel pane (-1)
    if navbutton 22 ui.icons.ChevronRight (pane.cursor < pane.last) then travel pane 1
    let enabled = pane.place.root != GARDEN
    let p = ui.press 23 { row = true, h = 24, padx = 9, gap = 6, across = ui.Center, border = 0.5, bordercolor = look.colors.outline, radius = 5, hover = (if enabled then look.colors.button else look.colors.chrome) } {
      ui.box { gap = -16 } {
        look.icon ui.icons.ChevronUp look.colors.text
        if !enabled then ui.rect { w = 16, h = 16, color = look.colors.veil }
      }
      ui.label "Up" (if enabled then look.colors.text else look.colors.faint) 12 false
    }
    if enabled && p.clicked then up pane
    ui.rect { w = ui.FILL }
    if navbutton 24 ui.icons.Table2d true then {
      pane.hidden = !pane.hidden
      pane.scrollto = true
      ui.again ()
    }
  }
}

fn split -> int = {
  var n = 0
  while n < rows.len && !rows[n].desktop { n = n + 1 }
  n
}

fn sidebar pane ref Browser, width int = {
  use std.ui
  ui.box { w = width, h = ui.FILL } {
    navigation pane
    var outline = buffer int
    let selected = makeoutline pane (ref outline)
    if pane.scrollto then {
      ui.rowto selected
      pane.scrollto = false
    }
    ui.list 15 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 6, pady = 6 } outline.len (rowheight pane.height) { i =>
      let id = outline[i]
      let marked = id == pane.place.id
      let active = marked && frame.front () == pane.window
      let ink = look.ink active
      let selectedcolor = if active then look.colors.accent else if marked then look.colors.selected else 0
      let p = ui.press (itemkey id) { row = true, w = ui.FILL, h = 26, across = ui.Center, radius = 4, color = selectedcolor, hover = (if marked then selectedcolor else look.colors.button) } { _ =>
        if ui.pressin.owner == ui.els[ui.current].key then {
          if setting id then reveal pane id else if !marked then sources.press id
          if ui.pressin.clicks == 2 && marked then activate pane
        }
        ui.rect { w = 2 + 14 * look.min (look.max 0 (depth id pane.place.root)) (look.max 0 ((width - 132) / 14)) }
        if folder id then {
          let arrow = ui.press 7 { w = 18, h = 26, along = ui.Center, across = ui.Center } {
            look.icon (if expanded pane id then ui.icons.ChevronDown else ui.icons.ChevronRight) (look.ink active)
          }
          if arrow.clicked then disclose pane id
        } else ui.rect { w = 18 }
        look.icon (symbol pane id) (look.ink active)
        ui.rect { w = 6 }
        if id > 0 then {
          let file = findfile id
          filename file ink
          let view = attached (target rows[file])
          if view >= 0 && sheets[view].scene != 0 then {
            ui.rect { w = 6, h = 6, radius = 3, color = (if look.light ink then 0x3C0039D83C0034AB else 0x3C00305733A1201C) }
          }
        } else if running.item id then {
          let c = running.row id
          caption (running.name c) ink
          ui.label (look.num "#" data.cells[c].id) (if active then look.colors.accenttext else look.colors.quiet) 11 false
        } else caption (title id) ink
        if sources.dynamic id && (sources.node id).kind == sources.Branch then {
          let root = sources.node id
          let tip = sources.latest root
          if tip != 0 && tip != id then ui.label (look.short (look.sourcehash root.tag)) (if active then look.colors.accenttext else look.colors.quiet) 11 false
        }
        if id == CELLS && data.cellsstate == data.Filled then ui.label (look.num "" data.ncells) (if active then look.colors.accenttext else look.colors.quiet) 11 false
        if sources.dynamic id && (sources.node id).kind == sources.Changes then {
          let t = (sources.node id).thread
          if data.diffs[t] == data.Filled then ui.label (look.num "" (data.changecount t)) (if active then look.colors.accenttext else look.colors.quiet) 11 false
        }
        if id == SESSIONS && !opening then ui.label (look.num "" (split ())) (if active then look.colors.accenttext else look.colors.quiet) 11 false
        ui.rect { w = 9 }
      }
      if p.clicked && !setting id then reveal pane id
    }
  }
}

fn rule = std.ui.rect { w = std.ui.FILL, h = 1, color = look.colors.rule }
fn heading text str = std.ui.label text look.colors.text 16 true
fn largeicon icon std.ui.icons.Icon = look.sizedicon icon look.colors.text look.colors.window 32
fn newdrawing pane ref Browser = if button 2 "New Drawing..." std.ui.icons.Plus true then edit pane Create ""

fn link pane ref Browser, id int, note str, value str = {
  use std.ui
  let p = ui.press (itemkey id) { row = true, w = ui.FILL, h = 52, padx = 8, gap = 9, across = ui.Center, radius = 4, hover = look.colors.hover } {
    if ui.pressin.owner == ui.els[ui.current].key then sources.press id
    look.icon (symbol pane id) look.colors.text
    ui.box { w = ui.FILL, gap = 2 } {
      if id > 0 then filename (findfile id) look.colors.text else ui.cuttitle (title id) look.colors.text ui.Start
      if note.len > 0 then ui.cutat note look.colors.quiet ui.Start (ui.latin.medium ()) (11 * 64)
    }
    if value.len > 0 then ui.label value look.colors.quiet 11 false
    look.icon ui.icons.ChevronRight look.colors.text
  }
  if p.clicked then {
    if sources.dynamic id && (sources.node id).kind == sources.Work then visit pane id (id - 1) else reveal pane id
  }
}

fn empty pane ref Browser, desktop bool = {
  use std.ui
  ui.box { w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, gap = 16, clip = true } {
    if opening then {
      largeicon ui.icons.Volume
      heading (if busy then "Opening Personal" else "Personal unavailable")
    } else if !busy && desktop then {
      largeicon ui.icons.Display
      heading "No aliases yet"
      ui.label "Make an alias from an open drawing." look.colors.quiet 12 false
    } else if !busy then {
      largeicon ui.icons.PencilLine
      heading "Your first drawing"
      ui.label "Sketch saves your work in this folder as you draw." look.colors.quiet 12 false
      ui.rect { h = 1 }
      newdrawing pane
    }
  }
}

fn info id int -> str = {
  if opening then return "Last seen"
  let i = attached (personal id)
  let row = findfile id
  if row >= 0 && rows[row].conflict then return "Needs review"
  if row >= 0 && rows[row].combined && i < 0 then return "Changes combined"
  if row >= 0 && rows[row].interrupted then return if i < 0 then "Stopped" else "View closed"
  if i >= 0 then return if sheets[i].unsaved then "Unsaved" else if sheets[i].scene != 0 then "Open" else "Running"
  "Closed"
}

fn gallery pane ref Browser, w int = {
  use std.ui
  let n = split ()
  let works = recent.work pane > 0
  ui.box { w = ui.FILL, padx = 20, pady = 20, gap = 18 } {
    ui.box { row = true, w = ui.FILL, across = ui.Center } {
      heading "Drawings"
      ui.rect { w = ui.FILL }
      ui.label "Personal  /  Drawings" look.colors.quiet 11 false
    }
    if n == 0 && ready () then if works then newdrawing pane else ui.box { w = ui.FILL, pady = 24, across = ui.Center, gap = 10 } {
      largeicon ui.icons.PencilLine
      heading "Your first drawing"
      ui.para "Sketch saves your work in this folder as you draw." look.colors.quiet
      newdrawing pane
    }
    if opening && n == 0 then {
      ui.para (if busy then "Home is opening Personal on this computer. Your drawings will appear here." else "Home could not check your local drawings.") look.colors.quiet
    }
    let side = ui.min 228 ((w - 56) / 2)
    ui.box { w = ui.FILL, row = true, gap = 16 } {
      for i in 0..ui.min 2 n {
        let r = rows[i]
        let p = ui.press r.id { w = side, gap = 8 } { p =>
          ui.box { w = side, h = ui.min 144 side, pad = 9, border = 0.5, bordercolor = look.colors.outline, color = (if p.hovered then look.colors.chrome else look.colors.window) } {
            ui.box { w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, color = look.colors.well } {
              pictures.show r.id r.revision (ui.min 126 (side - 18))
            }
          }
          filename i look.colors.text
          ui.label (info r.id) look.colors.quiet 11 false
        }
        if p.clicked then reveal pane r.id
      }
    }
    if n > 2 then link pane DRAWINGS "" (look.num2 n " drawings")
  }
  rule ()
  if opening && n == 0 then {
    ui.box { w = ui.FILL, padx = 12, pady = 12 } {
      link pane PROGRAMS "Sketch and installed versions" ""
      link pane SOURCES "Private branches" ""
    }
    rule ()
  }
  ui.box { w = ui.FILL, padx = 12, pady = 12 } {
    link pane PERSONAL "File Systems" "Local"
    link pane DESKTOP "Aliases" (if opening then look.words "" else look.num "" (rows.len - n))
  }
  rule ()
  ui.box { w = ui.FILL, padx = 12, pady = 12 } {
    link pane DEVICES (devices.summary ()) ""
    link pane INSTANCES "Running now" (look.num "" data.nmachines)
    if !opening || n > 0 then {
      rule ()
      link pane PROGRAMS "Open or find a program" ""
      link pane SOURCES "Projects, branches and conversations" ""
    }
  }
}

fn property key str, value str = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = 22, across = ui.Center } {
    ui.box { w = 104 } { ui.label key look.colors.quiet 12 false }
    caption value look.colors.text
  }
}

fn session pane ref Browser, i int, w int = {
  use std.ui std.ui.icons
  let row = rows[i]
  let t = if row.desktop then findfile row.target else i
  let id = if row.desktop then row.target else row.id
  let view = attached (personal id)
  let program = if t >= 0 then rows[t].program else arr 32 byte
  let compact = pane.height < 540 && pane.window != frame.FILES
  ui.box { row = true, w = ui.FILL, h = (if compact then 46 else 40), padx = (if compact then 18 else 20), across = ui.Center } {
    caption (if row.desktop then "Personal  /  Desktop" else "Personal  /  Drawings") look.colors.quiet
    if pane.editing == Browse && view >= 0 && button 3 "Rename..." icons.Rename false then edit pane Rename row.name
  }
  rule ()
  if t >= 0 && rows[t].conflict then {
    comparison pane rows[t] w
    return
  }
  if t >= 0 && rows[t].combined then {
    ui.box { w = ui.FILL, padx = 20, pady = 14, gap = 6 } {
      ui.title "Changes combined" look.colors.text
      ui.para "This drawing includes both offline saves." look.colors.quiet
    }
    rule ()
  }
  if compact then {
    ui.box { row = true, w = ui.FILL, pad = 18, gap = 16, across = ui.Center } {
      ui.box { w = 74, h = 92, radius = 2, border = 0.5, bordercolor = look.colors.outline, along = ui.Center, across = ui.Center, color = look.colors.window, shadow = 3, shadowy = 2, shadowcolor = look.SHADE } {
        largeicon (if programs.known program then icons.PencilLine else icons.File)
      }
      ui.box { w = ui.FILL, gap = 8 } {
        ui.cuttitle row.name look.colors.text ui.Start
        if row.desktop && t >= 0 then {
          caption "Alias of" look.colors.quiet
          filename t look.colors.text
        }
        ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
          if t >= 0 then ui.label (look.num "File " id) look.colors.quiet 12 false
          caption (if t < 0 then "Unavailable" else info id) look.colors.text
        }
        caption (devices.label t) look.colors.quiet
        devices.keep t
      }
    }
    if t >= 0 && rows[t].interrupted then ui.para (if view < 0 then "The program stopped. Reopen the last save." else "The view closed unexpectedly. Open it again to continue.") look.colors.text
    return
  }
  ui.box { w = ui.FILL, h = (if ui.winh > 850 then 226 else 150), along = ui.Center, across = ui.Center, color = look.colors.well } {
    ui.box { w = 88, h = 106, along = ui.Center, across = ui.Center, border = 0.5, bordercolor = look.colors.outline, color = look.colors.window, shadow = 3, shadowy = 2, shadowcolor = look.SHADE } {
      largeicon (if programs.known program then icons.PencilLine else icons.File)
    }
  }
  rule ()
  ui.box { w = ui.FILL, padx = 20, pady = 16, gap = 4 } {
    ui.box { row = true, w = ui.FILL, h = 30, across = ui.Center } {
      ui.label "Session" look.colors.text 13 true
      ui.rect { w = ui.FILL }
      if id > 0 then ui.label (look.num "File " id) look.colors.quiet 11 false
    }
    if row.desktop then {
      ui.box { row = true, w = ui.FILL, h = 24, across = ui.Center } {
        ui.box { w = 104 } { ui.text "Alias of" look.colors.quiet }
        if t >= 0 then filename t look.colors.text else ui.text "Unavailable" look.colors.text
      }
    }
    if !std.ap.equal program (arr 32 byte) then {
      if programs.known program then property "Program" "sketch.window.main"
      ui.box { row = w >= 500, w = ui.FILL, gap = 4, pady = 4 } {
        ui.box { w = 100 } { ui.label "Revision" look.colors.quiet 12 false }
        let hash = std.base58.encode program
        if w >= 500 then ui.label hash look.colors.text 11 false else ui.para hash look.colors.text
      }
    }
    property "Location" "This computer"
    ui.box { w = ui.FILL, row = true, h = 26, across = ui.Center } {
      ui.box { w = 104 } { ui.label "Availability" look.colors.quiet 12 false }
      caption (devices.label t) look.colors.text
      devices.keep t
    }
    property "My view" (if t < 0 then "Unavailable" else info id)
    if t >= 0 && rows[t].interrupted then ui.para (if view < 0 then "The program stopped. Reopen the last save." else "The view closed unexpectedly. Open it again to continue.") look.colors.text
  }
  rule ()
  ui.box { w = ui.FILL, padx = 20, pady = 16, gap = 10 } {
    ui.title "Access" look.colors.text
    property "You" "Owner"
    if row.desktop then ui.para "This shortcut opens the same drawing and shares its saves." look.colors.quiet else if view >= 0 then ui.para "A duplicate starts with the last save and keeps its own changes." look.colors.quiet
  }
}

fn directory pane ref Browser, id int = {
  use std.ui
  let desktop = id == DESKTOP
  let start = if desktop then split () else 0
  let n = if desktop then rows.len - start else split ()
  ui.box { row = true, w = ui.FILL, h = 46, padx = 20, across = ui.Center } {
    caption (if desktop then "Personal   /   Desktop" else "Personal   /   Drawings") look.colors.text
    if !opening then ui.label (look.num2 n (if n == 1 then " item" else " items")) look.colors.quiet 11 false
  }
  rule ()
  if n == 0 then empty pane desktop else ui.list 30 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 12, pady = 6 } n (2 * rowheight pane.height) { j =>
    let r = rows[start + j]
    link pane r.id (if desktop then "Alias" else devices.label (start + j)) (info (if desktop then r.target else r.id))
  }
}

fn category pane ref Browser, id int, w int = {
  use std.ui
  ui.box { w = ui.FILL, padx = 12, pady = 12 } {
    if id == SYSTEMS then {
      link pane PERSONAL (devices.summary ()) "Local"
      var p = views.firstproject
      while p != 0 {
        link pane p "Project" (if projects.late (views.node p).view then "Late saves" else "")
        p = (views.node p).next
      }
      projects.waiting ()
      projects.offered pane
    } else if id == PERSONAL then {
      link pane DRAWINGS "Sessions" (if opening then look.words "" else look.num "" (split ()))
      link pane DESKTOP "Aliases" (if opening then look.words "" else look.num "" (rows.len - split ()))
    } else if id == INSTANCES then devices.instances pane else if id == HOSTED then hosted.view pane else if id == LOCAL then {
      data.wantcells ()
      link pane CELLS "Inspect a cell" (if data.cellsstate == data.Filled then look.num "" data.ncells else look.words "")
      if data.preview && !data.management then {
        rule ()
        ui.box { w = ui.FILL, pad = 8, gap = 8 } {
          ui.title "System" look.colors.text
          ui.para "Review the system from main for this instance. An operator approves the next boot separately." look.colors.quiet
          sys.home.source.systemchoice true
        }
      }
    } else if id == PROGRAMS then finder.programslist pane else if id == SKETCH then programs.sketch pane else ui.box { w = ui.FILL, pad = 8, gap = 14 } {
      settings.view pane id (w - 40)
    }
  }
}

fn footer pane ref Browser, id int, i int, w int = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = 48, padx = 12, gap = 6, across = ui.Center, color = look.colors.chrome } {
    use std.ui.icons
    let t = original id
    if t >= 0 && rows[t].conflict then {
      ui.rect { w = ui.FILL }
      if !rows[t].pair || attached (personal rows[t].id) >= 0 then {
        if button 50 "Refresh" icons.Reload true then ask pane Browse
      } else if reviewing rows[t] then {
        if button 51 "Keep Both" icons.Copy true then ask pane Keep
      } else if button 52 "Review Changes..." icons.Window true then ask pane Review
    } else if i >= 0 then {
      if duplicable t && (!rows[i].desktop || attached (personal rows[t].id) >= 0 || w >= 346) then {
        if button 5 "Duplicate..." icons.Copy false then edit pane Duplicate (copyname pane)
      }
      if attached (target rows[i]) >= 0 then {
        if !rows[i].desktop && w >= 346 && button 4 "Make Alias..." icons.ArrowNorthEast false then edit pane Alias rows[i].name
      } else if rows[i].desktop && findfile rows[i].target >= 0 then {
        if button 6 "Show Original" icons.File false then reveal pane rows[i].target
      }
      ui.rect { w = ui.FILL }
      if w >= 475 && t >= 0 && !std.ap.equal rows[t].program (arr 32 byte) && button 46 "Show Source" icons.Binary false then revision.show rows[t].program rows[t].id
      if button 7 "Open" icons.Window true then activate pane
    } else {
      if id == SKETCH then return programs.footer pane w
      look.icon icons.DiskDrive look.colors.text
      caption (if w >= 360 then "Personal   ·   This computer" else "Personal") look.colors.quiet
      if id == GARDEN then {
        if button 44 "Settings..." icons.Table1d false then reveal pane SETTINGS
      } else if button 45 "My Garden" icons.Finder false then reveal pane GARDEN
    }
  }
}

-- Another program can add a theme, and a folder cannot be waited on.
-- A conversation needs nothing from Personal.
fn detail pane ref Browser, w int = {
  use std.ui
  let id = pane.place.id
  if running.item id then return running.view pane w
  let i = findfile id
  ui.box { row = true, w = ui.FILL, h = 40, padx = 16, gap = 8, across = ui.Center } {
    look.icon (if id == FIND then ui.icons.Things else symbol pane id) look.colors.text
    if i >= 0 then filename i look.colors.text else ui.cuttitle (if id == SKETCH then "Programs   /   Sketch" else if id == FIND then "Find a Program" else title id) look.colors.text ui.Start
    if id == APPEARANCE && look.button 63 "Refresh" false then document.reread (ref appearance.sheets[appearance.THEME].link)
    if sources.dynamic id && (sources.node id).kind == sources.Chat then {
      if look.button 62 "Review Changes" false then reveal pane (work.roots[(sources.node id).thread] - 2)
    } else if sources.here id && pane.window == frame.FILES then {
      if look.button 62 "Refresh" false then sources.refresh pane
    } else if id == FIND then {
      if !finder.loading && !sharing.receiving () && launch.owner == 0 && look.button 62 "Refresh" false then {
        let p = finder.page pane.window
        if !p.shared && !p.pinned then finder.choose pane.window { }
        finder.refresh ()
      }
    } else if (id == SKETCH || id == PROGRAMS) && pane.editing == Browse && pane.window == frame.FILES then {
      if sharing.receiving () then sharing.progress () else if trial.preparing () && trial.branch.len == 0 then trial.progress () else if trial.file != 0 then trial.show () else if ready () && !trial.preparing () && look.button 61 "Try by Hash..." false then sharing.enter sharing.Try
    } else if pane.editing == Browse && (ready () || sources.here id) && pane.window != frame.FILES then {
      if button 48 (homecommand ()) ui.icons.ArrowNorthEast true then home id
    } else if pane.editing == Browse && ready () && (id == DEVICES || id == OFFLINE) then {
      if button 57 "Check Again" ui.icons.Reload false then {
        if listed then devices.refresh () else ask pane Browse
      }
    } else if pane.editing == Browse && ready () && i >= 0 then {
      if button 49 "Open in New Window" ui.icons.Window false then separate pane
    } else if pane.editing == Browse && ready () && (id == DRAWINGS || id == SESSIONS || id == GARDEN) && split () > 0 then newdrawing pane else if pane.editing == Browse && ready () && id == SYSTEMS then {
      if button 62 "New Project..." ui.icons.Plus true then edit pane NewProject ""
    }
  }
  ui.key (itemkey id)
  ui.box { w = ui.FILL, h = ui.FILL, color = look.colors.window, clip = true } {
    if views.dynamic id then views.view pane w else if sources.here id then sources.view pane w else if id == SKETCH && (updates.get pane).phase != updates.Closed then updates.view pane w else if id == DRAWINGS || id == DESKTOP || id == SESSIONS then directory pane id else if id == OFFLINE then devices.drawings pane else if id == CELLS then running.list pane else ui.box { w = ui.FILL, h = ui.FILL, scroll = true } {
      if id == FIND then finder.view pane w else if id == GARDEN then gallery pane w else if id == DEVICES then devices.overview pane else if i >= 0 && opening then ui.box { w = ui.FILL, pad = 20, gap = 10 } {
        heading (if rows[i].desktop then "Alias" else "Drawing")
        ui.para (if busy then "Shown from your last visit. You can open it once Home checks Personal." else "Shown from your last visit. Home could not check this file.") look.colors.quiet
      } else if i >= 0 then session pane i w else category pane id w
    }
  }
  if requester == pane.window then if offer then return
  if id == CELLS || id == LOCAL || id == INSTANCES || id == HOSTED then return
  if views.dynamic id then {
    if pane.editing == Browse && (views.talk id || ready () && !unsaved pane) then views.footer pane
  } else if sources.here id && pane.editing == Browse then sources.footer pane w else if id == FIND && pane.editing == Browse then finder.footer pane w else if id == SKETCH && (updates.get pane).phase != updates.Closed then updates.footer pane else if pane.editing == Browse && ready () && !unsaved pane then footer pane id i w
}

-- A comparison is pinned to the complete filesystem selection.
global inspected int

global keepsecond bool
global compared std.fs.Token
global entries arr 2 std.fs.Digest

type Preview = rec memory opt cap Memory, supported bool

global preview Preview
global replaceimage bool

-- One image serves every preview, so a new one ends the earlier preview.
fn newimage = {
  replaceimage = true
  if views.seen.drawing then views.seen = views.Seen { }
}

global images opt wchan std.ui.Asset
global pairimage std.ui.image.Image

fn original id int -> int = {
  let i = findfile id
  if i >= 0 && rows[i].desktop then findfile rows[i].target else i
}

fn reviewing row Entry -> bool = row.id == inspected && std.fs.same row.revision compared

fn recovered row Entry -> buffer 255 byte = {
  var base = row.name
  if base.len > 251 then {
    trim base
    for b in look.num "Drawing " row.id { push base b }
  }
  var label = base
  for n in 2..LIMIT + 3 {
    label = base
    for b in look.num " " n { push label b }
    var used = false
    for item in rows {
      if !item.desktop && data.same item.name label then {
        used = true
        break
      }
    }
    if !used then break
  }
  label
}

fn publish = {
  use std.ui.image
  var next = image.Image { }
  let tiles = pictures.sending
  let source = if tiles then take (ref pictures.sheet) else take (ref preview)
  if let memory = source then {
    if let pixels = map memory then {
      let hash = sha256 pixels
      let width = if tiles then pictures.WIDTH else 512
      let height = pixels.len / (width * 4)
      let desc = std.scene.Resource { kind = std.scene.ImageResource, format = std.scene.FORMAT_RGBA8, w = u32 width, h = u32 height, size = u64 pixels.len, hash = hash }
      next = image.Image { hash, width, height }
      select { send images std.ui.Asset { desc, clone memory } ok => assert ok }
    }
    if tiles then pictures.sheet.memory = Some memory
  }
  pictures.sending = false
  if tiles then {
    pairimage = image.Image { }
    if views.seen.drawing then views.seen = views.Seen { }
    pictures.tiles = pictures.staged
    pictures.image = next
  } else {
    pictures.image = image.Image { }
    pictures.tiles = arr LIMIT pictures.Tile
    pairimage = next
  }
}

fn comparison pane ref Browser, row Entry, w int = {
  use std.ui std.fs
  let ready = reviewing row
  let second = fs.same pane.alternate row.revision
  let visible = pairimage.w > 0 && std.scene.store.resourceof 0 pairimage.name >= 0
  if ready && preview.supported && !visible && !replaceimage then {
    ui.box { w = ui.FILL, pad = 20, gap = 10, across = ui.Center, color = look.colors.well } {
      ui.text "Previews unavailable" look.colors.quiet
      if !busy && button 55 "Retry Preview" ui.icons.Reload false then ask pane Review
    }
    rule ()
  } else if ready then {
    let side = ui.min 248 (ui.max 40 ((w - 64) / 2))
    ui.box { row = true, w = ui.FILL, pad = 16, gap = 16, along = ui.Center, color = look.colors.well } {
      for i in 0..2 {
        ui.box { w = side + 8, gap = 8, across = ui.Center } {
          ui.box { w = side + 8, h = side + 8, pad = 4, color = look.colors.window, border = 0.5, bordercolor = look.colors.outline, shadow = 3, shadowy = 2, shadowcolor = look.SHADE, along = ui.Center, across = ui.Center } {
            if visible then ui.image.region pairimage 0 (i * 512) 512 512 side side else largeicon ui.icons.File
          }
          if i == 1 == second then ui.box { row = true, h = 24, gap = 5, across = ui.Center } {
            look.icon ui.icons.Checkmark look.colors.text
            ui.label "Original" look.colors.text 12 true
          } else if !busy && button (53 + i) (if side >= 128 then "Use as Original" else "Choose") ui.icons.File false then {
            pane.alternate = if i == 1 then row.revision else fs.any ()
            ui.again ()
          }
        }
      }
    }
    rule ()
  }
  ui.box { w = ui.FILL, pad = 20, gap = 10 } {
    ui.title (if ready then "Keep both versions?" else "Changes need review") look.colors.text
    if !row.pair then ui.para "Home can only compare two saved versions. All versions are still in the file history." look.colors.quiet else if attached (personal row.id) >= 0 then ui.para "Close this drawing and refresh to compare the offline saves." look.colors.quiet else if ready then {
      ui.para "The original keeps its name and aliases. The other version becomes an independent file in Personal / Drawings." look.colors.text
      property "New drawing" (recovered row)
      if std.ap.equal entries[0] entries[1] then {
        ui.box { row = w >= 500, w = ui.FILL, gap = 4 } {
          ui.box { w = 100 } { ui.label "Revision" look.colors.quiet 12 false }
          let hash = std.base58.encode entries[0]
          if w >= 500 then ui.label hash look.colors.text 11 false else ui.para hash look.colors.text
        }
      } else for i in 0..2 {
        ui.label (if i == 0 then "Original program" else "Copy program") look.colors.quiet 12 false
        ui.para (std.base58.encode entries[if second then 1 - i else i]) look.colors.text
      }
    } else ui.para "Two offline saves could not be combined safely. Compare them before you continue drawing." look.colors.text
  }
}

fn take value ref Preview -> opt cap Memory = {
  let old = value.memory
  value.memory = None
  old
}

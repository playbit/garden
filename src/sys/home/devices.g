-- Personal currently has one local store. A presence row is a running
-- instance on the account, never evidence of a second copy of a file.
-- Check program retention separately from the file and its open view.
type Availability = enum#u32 Checking#0 | Installed#1 | OnDemand#2 | Missing#3 | Fetching#4 | Failed#5 | Unknown#6 | Verifying#7 | Incompatible#8 | Unready#9

global states arr files.LIMIT Availability

-- Sharing uses nonnegative request IDs, and -1 belongs to Open.
-- Keep at most one background request in the gateway queue. A refresh
-- invalidates even an outstanding reply for the same program.
global generation int = -2

global waiting bool
global next int

-- Source keeps the program's source. Init separately holds the binaries
-- that open it without a compiler. A hold belongs to the revision, for
-- every drawing and alias that uses it. It outlives each of them.
type Held = rec
  op prepare.Op,
  request int,
  hash arr 32 byte,
  status int

-- The one check and the one Keep Offline that init can be answering.
type Desk = rec
  checking opt task bool,
  keeping opt task bool,
  reporter opt wchan Held,
  reports opt rchan Held

global desk Desk

fn writer value ref Desk -> wchan Held = {
  if let tx = value.reporter then {
    value.reporter = Some (clone tx)
    return tx
  }
  let tx, rx = channel Held 2
  value.reporter = Some (clone tx)
  value.reports = Some rx
  tx
}

fn ask op prepare.Op, request int, hash arr 32 byte -> bool = {
  if let service = home.drawings.writer (ref home.drawings.preparer) then {
    let work = spawn coro work service (writer (ref desk)) Held { op, request, hash, 0 }
    if op == prepare.Hold then desk.keeping = Some work else desk.checking = Some work
    return true
  }
  false
}

-- Init is busy while it builds something else. Ask again until it answers.
fn work service wchan arr byte, reply wchan Held, held Held -> bool = {
  loop {
    let status, _ = home.drawings.hold (clone service) held.hash held.op
    if status != BUSY then return send reply Held { held.op, held.request, held.hash, status }
    std.time.sleep 500ms
  }
}

const BUSY int = -7

fn answered report opt Held = {
  let held = try report
  if held.op == prepare.Hold then {
    refresh ()
    return sharing.held held.request held.status
  }
  waiting = false
  if held.request == generation then settle held.hash (if held.status == 1 then Installed else if held.status == 0 || held.status == BROKEN then Unready else Unknown)
  std.ui.again ()
}

-- A part of the hold is gone. Keep Offline replaces it.
const BROKEN int = -45

fn settle hash arr 32 byte, status Availability = {
  for i in 0..files.rows.len { if std.ap.equal files.rows[i].program hash then states[i] = status }
}

fn refresh = {
  generation = generation - 1
  next = 0
  states = arr files.LIMIT Availability
  std.ui.again ()
}

fn advance = {
  if waiting || !files.listed || !files.available () then return
  while next < files.rows.len {
    let row = ref files.rows[next]
    if !row.desktop && !row.conflict && states[next] == Verifying then {
      waiting = real.offer real.AskOpener generation "std.open_file.OpenFile" (fs.shared.hex row.program) ""
      return
    }
    if !row.desktop && !row.conflict && states[next] == Checking then {
      if std.ap.equal row.program (arr 32 byte) then states[next] = Unknown else {
        waiting = real.offer real.AskStatus generation "" (fs.shared.hex row.program) ""
        return
      }
    }
    next = next + 1
  }
}

fn retention result int, text str -> Availability = {
  if result != 0 then return Unknown
  if real.starts text "installed " then return Installed
  if real.starts text "on-demand " then return OnDemand
  if real.starts text "absent " || real.starts text "published " then return Missing
  if real.starts text "fetching " then return Fetching
  if real.starts text "failed " then return Failed
  Unknown
}

-- A retained function can have identical code but a different declaration.
-- Check it without waking the launcher or sending it a file.
fn checked request real.Ask, result int, text str = {
  waiting = false
  if request.cell != generation then return
  let hash = look.unhex request.where
  var status = Unknown
  if request.kind == real.AskOpener then {
    let entry = files.binding result text
    if !std.ap.equal entry.argument (arr 32 byte) then {
      if std.ap.equal entry.argument (sourceof std.open_file.OpenFile) then {
        waiting = ask prepare.Status generation hash
        if waiting then return
      } else status = Incompatible
    }
  } else {
    status = retention result text
    if status == Installed then status = Verifying
  }
  settle hash status
}

fn state i int -> Availability = {
  if i < 0 || !files.listed || files.rows[i].conflict || files.rows[i].desktop then return Unknown
  states[i]
}

fn label i int -> str = {
  if files.opening && files.busy then return "Checking..."
  if i < 0 || !files.listed then return "Unavailable"
  if files.rows[i].conflict then return "Needs review"
  match state i {
    Checking | Verifying => "Checking..."
    Incompatible => "Incompatible program"
    Installed => "Available offline"
    Unready => "Not ready offline"
    OnDemand => "On demand"
    Missing => "Program missing"
    Fetching => "Downloading..."
    Failed => "Install failed"
    Unknown => "Not verified"
  }
}

fn keep i int = {
  if files.busy || sharing.receiving () then return
  let pin = state i
  if pin != OnDemand && pin != Failed && pin != Unready then return
  if files.button 56 (if pin == Failed then "Retry" else "Keep Offline") std.ui.icons.DiskDrive false then sharing.pin files.rows[i].program true
}

fn summary -> buffer 64 byte = {
  if files.opening && files.busy then return look.words "Checking..."
  if !files.listed then return look.words "Unavailable"
  let count = files.split ()
  if count == 0 then return look.words "No drawings"
  var kept = 0
  for i in 0..count {
    if state i == Checking || state i == Verifying then return look.words "Checking..."
    if state i == Installed then kept = kept + 1
  }
  var text = look.num "" kept
  data.add (ref text) (look.num " of " count)
  data.add (ref text) " available offline"
  text
}

fn overview pane ref files.Browser = {
  use std.ui
  ui.box { w = ui.FILL, padx = 20, pady = 20, gap = 10 } {
    ui.box { w = ui.FILL, row = true, gap = 12, across = ui.Center } {
      files.largeicon ui.icons.Display
      ui.box { w = ui.FILL, gap = 4 } {
        files.heading "This computer"
        ui.label "Personal  ·  Local only" look.colors.quiet 12 false
      }
    }
    ui.para "Drawings are saved here. Some programs need a connection to fetch their assets." look.colors.text
  }
  files.rule ()
  ui.box { w = ui.FILL, padx = 12, pady = 8 } {
    files.link pane files.OFFLINE (summary ()) ""
    files.link pane files.PERSONAL "Drawings and desktop aliases" ""
    data.wantcells ()
    files.link pane files.LOCAL "Running cells" (if data.cellsstate == data.Filled then look.num "" data.ncells else look.words "")
  }
  files.rule ()
  ui.box { w = ui.FILL, pad = 20, gap = 8 } {
    ui.title "Other devices" look.colors.text
    ui.para "Personal stays on this computer. Pairing is unavailable for this volume." look.colors.quiet
    if data.nmachines > 1 then files.link pane files.INSTANCES "On this account" (look.num "" data.nmachines)
  }
}

fn drawings pane ref files.Browser = {
  use std.ui
  ui.box { w = ui.FILL, padx = 20, pady = 16, gap = 6 } {
    ui.title (summary ()) look.colors.text
    ui.para "Select a drawing and choose Keep Offline to store its program and assets here." look.colors.quiet
  }
  files.rule ()
  let count = files.split ()
  if count > 0 then ui.list 32 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 12, pady = 6 } count (2 * files.rowheight pane.height) { i =>
    files.link pane files.rows[i].id (label i) ""
  }
}

fn instances pane ref files.Browser = {
  use std.ui
  files.link pane files.LOCAL "This computer" "Running"
  files.rule ()
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title "Other instances" look.colors.text
    if data.nmachines <= 1 then {
      ui.para (if !sign_in.available || sign_in.needsupdate || sign_in.name.len == 0 && !sign_in.keeps then "Account discovery is unavailable." else if sign_in.name.len == 0 then "Sign in to see other running instances on your account." else if visible.online == 0 then "Account discovery is offline." else "No other instances are online.") look.colors.quiet
    } else {
      ui.para "Visible on your account. These instances have no access to Personal." look.colors.quiet
      for i in 1..data.nmachines {
        ui.box { w = ui.FILL, h = 32, row = true, gap = 8, across = ui.Center } {
          look.icon ui.icons.Window look.colors.text
          files.caption data.machines[i].name look.colors.text
          ui.label "Online" look.colors.quiet 11 false
        }
      }
    }
  }
}

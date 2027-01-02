-- Running a project's versions. Each run is of exactly the files a version
-- had when the person asked, so two versions run side by side and a later
-- save changes neither. A cell of its own reads the files and finds the
-- programs (worker). Source builds the one that is asked for.
-- file is the place of the one file that was tried, or empty for the whole
-- version. What is wrong is shown where it was tried.
type Job = rec
  view int,
  file buffer 128 byte,
  busy bool,
  child opt cell,
  report worker.Report

-- A program that was started here. missed counts the lists of cells
-- without it, since the first may be older than its start. code is what it
-- failed with (sys_log_header in cell/sys.h), and 0 until then. What ended
-- before a newer try is past, and its failure is not shown. live says that
-- it ran though a list did not have it: a list holds only so many cells.
type Running = rec
  view int,
  revision std.fs.Digest,
  program buffer 128 byte,
  file buffer 128 byte,
  cell int,
  incarnation u64,
  missed int,
  code int,
  past bool,
  live bool

type Wanted = rec
  view int,
  look int,
  program buffer 128 byte,
  path bool

global job Job
global reports opt rchan worker.Report
global asked opt Wanted
global running buffer 16 Running

fn revision v int -> std.fs.Digest = if views.exact v then views.all[v].selector.revision else views.all[v].revision

-- Saves made apart have no one set of files.
fn runs v int -> bool = views.granted v && !views.all[v].apart && !std.ap.equal (revision v) (arr 32 byte)

fn want v int, program str = {
  var w = Wanted { view = v, look = projects.next (projects.find (views.filesystem v)) }
  data.add128 (ref w.program) program
  asked = Some w
  std.ui.again ()
}

-- The main of one G file needs only what it uses, so it can start although
-- something else in a large project does not build.
fn wantfile v int, path str = {
  want v path
  if let w = asked then asked = Some Wanted { w.view, w.look, w.program, true }
}

fn waits v int, file str -> bool = if let w = asked then w.view == v && std.ap.equal (if w.path then w.program else buffer 128 byte) file else false

-- Start what a page asked for while it was drawn.
fn advance = {
  let next = if let w = asked then w else return
  if job.busy || relay.slots[relay.RUN].busy || !projects.seen (projects.find (views.filesystem next.view)) next.look then return
  asked = None
  job = Job { view = next.view, file = (if next.path then next.program else buffer 128 byte), report = worker.Report { status = std.fs.Unavailable } }
  std.ui.again ()
  forget next.view job.file
  let i = projects.find (views.filesystem next.view)
  if i < 0 || !runs next.view then return
  let root = if let r = projects.lend i then r else return
  let line = if let l = relay.connect relay.RUN then l else return
  let tx, rx = channel worker.Report 1
  reports = Some rx
  let child = spawn prog worker.main worker.Start { root, revision next.view, next.program, next.path, buffer std.gateway.THREAD_PATH_MAX byte, false, None, line, tx }
  if let made = child then {
    job.child = Some made
    job.busy = true
    begun = revision next.view
  }
}

-- The files that the job reads.
global begun std.fs.Digest

fn take event opt worker.Report = {
  reports = None
  job.busy = false
  job.child = None
  std.ui.again ()
  let r = if let report = event then report else return
  job.report = r
  let s = ref relay.slots[relay.RUN]
  if !r.ran || s.cell < 0 then return
  if running.len == 16 then drop ()
  var started = Running { view = job.view, revision = begun, cell = s.cell, incarnation = s.incarnation }
  data.add128 (ref started.program) r.programs
  started.file = job.file
  push running started
  data.runcell = s.cell
  data.runinc = s.incarnation
  data.cellsagain ()
}

fn find id int, inc u64 -> int = {
  for i in 0..running.len {
    if running[i].cell == id && running[i].incarnation == inc then return i
  }
  -1
}

-- A window says which version runs in it.
fn label row ref data.Cell = {
  let i = find row.id row.incarnation
  if i < 0 then return
  let v = running[i].view
  trim row.label
  let project = views.title (views.home v)
  data.add (ref row.label) project[0..look.fit project 22]
  data.add (ref row.label) "   ·   "
  let name = views.all[v].name
  data.add (ref row.label) name[0..look.fit name 20]
  if !std.ap.equal running[i].revision (revision v) then data.add (ref row.label) ", earlier save"
}

-- After Home has a new list of the cells. A program missing from one is
-- looked for in another, but only once while it runs.
fn listed = {
  let before = running.len
  var gone = false
  for i in 0..before {
    let r = ref running[i]
    let c = data.cellindex r.cell
    r.missed = if c >= 0 && data.cells[c].incarnation == r.incarnation then 0 else r.missed + 1
    if r.missed == 0 then {
      r.past = false
      r.live = false
    }
    if r.missed == 1 && r.code == 0 then {
      gone = gone || !r.live
      let _ = real.queuecell real.AskLog r.cell r.incarnation
    }
  }
  if gone then data.cellsagain ()
  keep ()
  if running.len < before then std.ui.again ()
}

-- Forget the programs that ended well.
fn keep = {
  var rest = buffer 16 Running
  for i in 0..running.len {
    if running[i].missed < 2 || running[i].code != 0 then push rest running[i]
  }
  running = rest
}

-- Make room for one more: of the first that failed, or of the first of all.
fn drop = {
  var out = 0
  while out < running.len && running[out].code == 0 { out = out + 1 }
  if out == running.len then out = 0
  var rest = buffer 16 Running
  for i in 0..running.len { if i != out then push rest running[i] }
  running = rest
}

-- The log of a program missing from a list says how it ended, and comes before
-- the next list. One that a person stopped or closed did not fail.
fn logged id int, inc u64, result int, s str = {
  let i = find id inc
  if i < 0 || result < 16 || result != s.len then return
  let code = load int s 8
  if code == cell.LIVE then {
    running[i].missed = 0
    running[i].past = false
    running[i].live = true
    return
  }
  if running[i].live then data.cellsagain ()
  if code == -1 || code == 0 || running[i].past then return
  running[i].code = code
  std.ui.again ()
}

-- A new try takes the place of those that failed there, also of one whose log
-- did not come yet. That of one file leaves what was tried elsewhere.
fn forget v int, file str = {
  var rest = buffer 16 Running
  for i in 0..running.len {
    let r = ref running[i]
    let here = shows v r && (file.len == 0 || std.ap.equal r.file file)
    if here && r.missed > 0 then r.past = true
    if r.code == 0 || !here then push rest running[i]
  }
  running = rest
}

-- A revision's page has what any version runs of it.
fn shows v int, r ref Running -> bool = r.view == v || views.exact v && std.ap.equal r.revision (revision v)

-- ---- On a version's page ----

fn button v int = {
  if !runs v then return
  if files.button 60 "Try It" std.ui.icons.Play false && !job.busy then want v ""
}

-- On a file's page it is what was tried there, and on the version's and its
-- conversation's all that runs.
fn runlist pane ref files.Browser, v int, file str = {
  use std.ui std.ap
  if waits v file then ui.para "Building..." look.colors.quiet
  if job.view == v && ap.equal job.file file then {
    if job.busy then ui.para "Building..." look.colors.quiet else if !waits v file && !job.report.ran then trouble pane v
  }
  for i in 0..running.len {
    let r = ref running[i]
    if !shows v r || file.len > 0 && !ap.equal r.file file then continue
    ui.key i
    ui.box { row = true, w = ui.FILL, h = 30, gap = 6, across = ui.Center } {
      look.icon (if r.code == 0 then ui.icons.Play else ui.icons.Circle) look.colors.text
      ui.cuttitle r.program look.colors.text ui.Start
      ui.label (standing r (!ap.equal r.revision (revision v))) look.colors.quiet 11 false
      if r.code == 0 && files.button 1 "Show" ui.icons.Window false then {
        data.showcell = r.cell
        data.showinc = r.incarnation
        ui.again ()
      }
      if !views.exact v && files.button 3 "Its Files" ui.icons.File false then source pane i
      let c = data.cellindex r.cell
      if c >= 0 && data.cells[c].incarnation == r.incarnation && home.running.controllable c && files.button 2 "Stop" ui.icons.Stop false then data.stop r.cell
    }
  }
}

fn standing r ref Running, older bool -> buffer 64 byte = {
  if r.code == 0 then return look.words (if older then "Running an earlier save" else "Running")
  var s = if r.code == -2 then look.words "Crashed" else look.num "Ended with code " r.code
  if older then data.add (ref s) ", an earlier save"
  s
}

-- The exact files a program was built from, whatever the branch shows now.
-- A new branch can start there. The program itself has no part in it.
fn source pane ref files.Browser, i int = {
  let v = running[i].view
  let p = projects.find (views.filesystem v)
  let made = if p < 0 then -1 else projects.reveal p running[i].revision
  if made >= 0 then files.reveal pane (views.top made)
}

-- A save after the run stopped at a file may have settled that file. One after
-- a build failed may have mended it, or came while it was built. What the compiler said scrolls, so
-- that it leaves room for the page below.
fn trouble pane ref files.Browser, v int = {
  use std.ui std.fs
  let r = ref job.report
  let older = !std.ap.equal (revision v) begun
  if older && r.status == fs.Conflict then return
  if older && r.rejected then {
    if runs v then ui.para "An earlier save did not build, so nothing started. Try It builds what is saved now." look.colors.quiet
    return
  }
  if r.status != fs.Ok then {
    var text = buffer 512 byte
    if r.stopped.len > 0 then {
      data.addtext (ref text) r.stopped
      data.addtext (ref text) ": "
    }
    data.addtext (ref text) (match r.status {
      fs.Conflict => "This file has more than one version. Settle it on its page, then try again."
      fs.Missing => "Some of these files are not on this computer yet."
      fs.Full => "There is no room to build this."
      _ => "This could not be built now. Try again."
    })
    ui.para text look.colors.text
    if r.status == fs.Conflict then apart.lead pane 2 v r.file r.stopped
    return
  }
  if r.rejected then {
    ui.box { w = ui.FILL, pady = 8, gap = 6 } {
      ui.para "This version did not build, so nothing started and nothing else changed." look.colors.text
      ui.box { w = ui.FILL, maxh = 120, pad = 10, radius = 4, color = look.colors.well, scroll = true } {
        ui.para r.said look.colors.text
      }
    }
    return
  }
  if r.said.len > 0 then return ui.para r.said look.colors.text
  if r.programs.len == 0 then return
  ui.para "Which program?" look.colors.text
  var start = 0
  var n = 0
  for i in 0..r.programs.len {
    if r.programs[i] != 10 then continue
    ui.key (16 + n)
    if files.button 1 r.programs[start..i] ui.icons.Play false then want v r.programs[start..i]
    start = i + 1
    n = n + 1
  }
}

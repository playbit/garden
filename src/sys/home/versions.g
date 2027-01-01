-- Running a project's versions. Each run is of exactly the files a version
-- had when the person asked, so two versions run side by side and a later
-- save changes neither. A cell of its own reads the files and finds the
-- programs (worker). Source builds the one that is asked for.
type Job = rec
  view int,
  busy bool,
  child opt cell,
  report worker.Report

-- A program that was started here. missed counts the lists of cells
-- without it, since the first may be older than its start.
type Running = rec
  view int,
  revision std.fs.Digest,
  program buffer 128 byte,
  cell int,
  incarnation u64,
  missed int

type Wanted = rec view int, look int, program buffer 128 byte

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

fn waits v int -> bool = if let w = asked then w.view == v else false

-- Start what a page asked for while it was drawn.
fn advance = {
  let next = if let w = asked then w else return
  if job.busy || relay.slots[relay.RUN].busy || !projects.seen (projects.find (views.filesystem next.view)) next.look then return
  asked = None
  job = Job { view = next.view, report = worker.Report { status = std.fs.Unavailable } }
  std.ui.again ()
  let i = projects.find (views.filesystem next.view)
  if i < 0 || !runs next.view then return
  let root = if let r = projects.lend i then r else return
  let line = if let l = relay.connect relay.RUN then l else return
  let tx, rx = channel worker.Report 1
  reports = Some rx
  let child = spawn prog worker.main worker.Start { root, revision next.view, next.program, false, None, line, tx }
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
  if running.len == 16 then keep 1
  var started = Running { view = job.view, revision = begun, cell = s.cell, incarnation = s.incarnation }
  data.add128 (ref started.program) r.programs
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
-- looked for in another.
fn listed = {
  let before = running.len
  var gone = false
  for i in 0..before {
    let r = ref running[i]
    let c = data.cellindex r.cell
    r.missed = if c >= 0 && data.cells[c].incarnation == r.incarnation then 0 else r.missed + 1
    if r.missed == 1 then gone = true
  }
  if gone then data.cellsagain ()
  keep 0
  if running.len < before then std.ui.again ()
}

-- Forget the programs that ended, and the first few.
fn keep first int = {
  var rest = buffer 16 Running
  for i in first..running.len { if running[i].missed < 2 then push rest running[i] }
  running = rest
}

-- ---- On a version's page ----

fn button v int = {
  if !runs v then return
  if files.button 60 "Try It" std.ui.icons.Play false && !job.busy then want v ""
}

fn runlist pane ref files.Browser, v int = {
  use std.ui
  if waits v then ui.para "Building..." look.colors.quiet
  if job.view == v then {
    if job.busy then ui.para "Building..." look.colors.quiet else if !waits v && !job.report.ran then trouble pane v
  }
  for i in 0..running.len {
    let r = ref running[i]
    if r.view != v && !(views.exact v && std.ap.equal r.revision (revision v)) then continue
    ui.key i
    ui.box { row = true, w = ui.FILL, h = 30, gap = 6, across = ui.Center } {
      look.icon ui.icons.Play look.colors.text
      ui.cuttitle r.program look.colors.text ui.Start
      ui.label (if std.ap.equal r.revision (revision v) then "Running" else "Running an earlier save") look.colors.quiet 11 false
      if files.button 1 "Show" ui.icons.Window false then {
        data.showcell = r.cell
        data.showinc = r.incarnation
        ui.again ()
      }
      if !views.exact v && files.button 3 "Its Files" ui.icons.File false then source pane i
      let c = data.cellindex r.cell
      if c >= 0 && data.cells[c].incarnation == r.incarnation && files.button 2 "Stop" ui.icons.Stop false then data.stop r.cell
    }
  }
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
  if older && r.rejected then return ui.para "An earlier save did not build, so nothing started. Try It builds what is saved now." look.colors.quiet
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

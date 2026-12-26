-- Reviewing one branch's saves into the project's first branch. The review
-- is sys.review's, kept in the project, and a cell of its own runs it
-- (worker). Home passes that cell's questions on to Source, draws what it
-- found and sends what a person decides. Its result is a branch too, so
-- its files open, run and save like any other version's.
--
-- One review is worked on at a time. Its page starts it, also after a
-- restart, and nothing of it lives only here.
type Job = rec
  view int,
  source int,
  window int,
  child opt cell,
  orders opt wchan worker.Order,
  answers opt wchan int,
  memory opt cap Memory,
  answer opt cap Memory,
  working bool,
  size int,
  digest arr 32 byte,
  flags u32,
  written int,
  full bool,
  report worker.Report,
  tried arr 32 byte,
  picked int

global job Job
global events opt rchan worker.Event
global rows buffer worker.ROWS worker.Row
global texts arr worker.TEXTS byte

-- A question for Source waits for room in Home's queue.
global owed bool

-- ---- Names ----

-- A review is of one branch as it was at one revision, so its folder names
-- both. A later save is another review.
fn name branch int, revision arr 32 byte -> buffer 64 byte = {
  let id = std.base58.encode revision
  var out = look.num "" branch
  data.add (ref out) "-"
  data.add (ref out) id[0..look.min 16 id.len]
  out
}

fn source name str -> int = {
  var n = 0
  var i = 0
  while i < name.len && i < 18 && name[i] >= 48 && name[i] <= 57 {
    n = n * 10 + int name[i] - 48
    i = i + 1
  }
  if i > 0 && name[0] != 48 && i < name.len && name[i] == 45 then n else 0
}

-- Two reviews of a branch differ in the revision they are of.
fn called source int, id str -> buffer 64 byte = {
  var start = 0
  while start < id.len && id[start] != 45 { start = start + 1 }
  start = look.min id.len (start + 1)
  var out = look.words "Review of "
  let branch = views.all[source].name
  data.add (ref out) branch[0..look.fit branch 40]
  data.add (ref out) ", "
  data.add (ref out) id[start..look.min id.len (start + 6)]
  out
}

fn admit source int, id str, branch int -> int = {
  let s = views.Selector { filesystem = views.filesystem source, branch = branch }
  let v = views.find s
  if v >= 0 && views.granted v then return v
  let i = projects.find s.filesystem
  if i < 0 then return -1
  let root = if let r = projects.lend i then r else return -1
  let made = views.supply s projects.all[i].name (called source id) root source
  if made < 0 then return -1
  let w = ref views.all[made]
  trim w.review
  data.add (ref w.review) id
  made
}

-- The view of the branch that a review of v goes into.
fn target v int -> int = {
  let i = projects.find (views.filesystem v)
  if i < 0 then -1 else views.find { filesystem = views.filesystem v, branch = projects.all[i].first }
}

-- ---- The cell ----

-- What a page asked for while it was drawn: the result of a known review,
-- or 0 to review what source has now.
type Wanted = rec view int, source int, window int

global asked opt Wanted

fn advance = {
  let next = if let w = asked then w else return
  asked = None
  if !begin next.view next.source next.window then std.ui.again ()
}

fn want v int, source int, window int = {
  asked = Some Wanted { v, source, window }
  std.ui.again ()
}

fn begin v int, source int, window int -> bool = {
  let i = projects.find (views.filesystem source)
  if job.working || i < 0 then return false
  let root = if let r = projects.lend i then r else return false
  let tx, rx = channel worker.Event 1
  let ask, orders = channel worker.Order 1
  let done, answers = channel int 1
  let memory = if let m = memcreate worker.ANSWERED then m else return false
  var start = worker.Start { root = root, answer = clone memory, orders = orders, answers = answers, events = tx }
  if v > 0 then start.id = views.all[v].review else {
    start.id = name views.all[source].selector.branch views.all[source].revision
    start.source = views.all[source].revision
    start.target = std.fs.FileRef { views.filesystem source, projects.all[i].first }
  }
  events = Some rx
  owed = false
  trim rows
  let child = spawn prog worker.main start
  job = Job { view = v, source = source, window = window, child = child, orders = Some ask, answers = Some done, answer = Some memory, picked = -1 }
  tell { }
}

fn tell o worker.Order -> bool = {
  let p = ref job
  if p.working then return false
  select {
    send p.orders o ok => if !ok then return false
    default => return false
  }
  p.working = true
  if p.view > 0 then p.tried = views.all[p.view].revision
  std.ui.again ()
  true
}

fn take event opt worker.Event = {
  std.ui.again ()
  var e = if let value = event then value else {
    events = None
    job.orders = None
    job.working = false
    job.report.status = std.fs.Unavailable
    return
  }
  let r = e.report
  let size = e.size
  if e.asks then {
    job.size = size
    job.digest = e.digest
    job.flags = e.flags
    owed = true
    return
  }
  let handed = e.memory
  if let m = handed then {
    job.memory = Some m
    return
  }
  job.working = false
  job.report = r
  if !filled r size then job.report.status = std.fs.Unavailable
  choose ()
  if job.view == 0 && r.candidate.file != 0 then opened r
}

-- A new review has its result now. Go there if the person still waits.
fn opened r worker.Report = {
  let p = ref job
  let id = name views.all[p.source].selector.branch r.source
  p.view = admit p.source id r.candidate.file
  if p.view < 0 then {
    p.view = 0
    p.report.status = std.fs.Full
    return
  }
  views.all[p.view].revision = r.result
  p.tried = r.result
  let pane = files.bywindow p.window
  if pane.place.id == views.top p.source && pane.editing == files.Browse then files.reveal pane (views.top p.view)
}

-- Copy the report, since the cell uses the memory for its next question.
fn filled r worker.Report, length int -> bool = {
  trim rows
  let size = (encode worker.Row { }).len
  let start = r.rows * size
  if r.rows > worker.ROWS || start > length || length - start > worker.TEXTS then return false
  let m = if let held = lent () then held else return false
  var bytes = arr 1024 byte
  for i in 0..r.rows {
    if !memread m (i * size) bytes[0..size] then return false
    push rows (try decode worker.Row bytes[0..size])
  }
  memread m start texts[0..length - start]
}

fn lent -> opt cap Memory = {
  let p = ref job
  let held = p.memory
  if let m = held then {
    p.memory = Some (clone m)
    return Some m
  }
  None
}

-- ---- Source ----

fn sendone g ref std.gateway.Gateway -> bool = {
  let m = if let held = lent () then held else return false
  let bytes = map slice byte m
  let size = job.size
  if size > bytes.len then return false
  let digest = job.digest
  job.written = 0
  job.full = false
  std.gateway.sourceat g std.gateway.SourceReview job.flags "" "" "" "" bytes[0..size] 0 digest
}

-- Keep room for the record that ends an answer.
fn receive kind u32, bytes str = {
  var head = arr 8 byte
  store head 0 kind
  store head 4 (u32 bytes.len)
  if job.full || job.written + 16 + bytes.len > worker.ANSWERED || !write head || !write bytes then job.full = true
}

-- A clone could only be read, so take the memory out and put it back.
fn write bytes str -> bool = {
  let p = ref job
  let held = p.answer
  if let m = held then {
    let ok = memwrite m p.written bytes
    p.answer = Some m
    if ok then p.written = p.written + bytes.len
    return ok
  }
  false
}

fn answered result int = {
  if !write (arr 8 byte) then job.full = true
  let status = if job.full then -1 else result
  select {
    send job.answers status _ => { }
    default => { }
  }
}

-- ---- On a branch's page ----

fn wanted v int -> bool = views.all[v].source == views.PERSONAL && !views.all[v].merged && !views.all[v].closed && !job.working && target v >= 0

fn start pane ref files.Browser, v int = {
  let id = name views.all[v].selector.branch views.all[v].revision
  for i in views.PERSONAL + 1..views.all.len {
    if views.all[i].source == v && data.same views.all[i].review id then return files.reveal pane (views.top i)
  }
  want 0 v pane.window
}

-- Whether the first branch has what this one saved.
fn standing v int = {
  let main = target v
  if views.exact v || !views.granted v || main < 0 || main == v || views.all[v].source != views.PERSONAL then return
  var text = buffer 512 byte
  data.addtext (ref text) views.all[main].name
  data.addtext (ref text) (if views.all[v].merged then " has everything saved here." else " does not have the latest saves from here.")
  std.ui.para text look.colors.text
  if job.source != v || job.view != 0 then return
  if job.working then std.ui.para "Comparing the two versions..." look.colors.quiet else trouble ()
}

fn trouble = {
  use std.fs
  let r = ref job.report
  if r.status == fs.Ok then return
  var text = buffer 512 byte
  if r.stopped.len > 0 then {
    data.addtext (ref text) r.stopped
    data.addtext (ref text) ": "
  }
  data.addtext (ref text) (match r.status {
    fs.End => "There is nothing to review."
    fs.Conflict => "This has two saved versions. Open the branch that has them, save the one to keep, and compare again."
    fs.Invalid => "A review cannot read this. An alias, for example, has to be replaced by the file."
    fs.Missing => "Some of these saves are not on this computer yet."
    fs.Busy => "Somebody keeps saving here. Compare again in a moment."
    fs.Full => "There is no room for this review."
    fs.Unavailable => "The comparison stopped. Compare again to go on from where it was."
    fs.Denied => "You may not save in this project."
    _ => "The project did not answer. Compare again to go on from where it was."
  })
  std.ui.para text look.colors.text
}

-- ---- The review's page ----

-- Whether the version a review goes into has moved past the comparison.
fn stale v int -> bool = {
  let main = target v
  main >= 0 && !job.report.finished && !views.all[v].merged && !std.ap.equal views.all[main].revision job.report.main
}

fn current v int -> bool = job.view == v && !job.working && job.report.status == std.fs.Ok

-- Begin or go on with the review when its page is shown. The result is
-- judged again after a save in it, once for each revision that Home sees.
fn refresh pane ref files.Browser, v int = {
  if views.all[v].merged && job.view != v || job.working || !views.granted v then return
  if job.view != v then {
    want v views.all[v].source pane.window
    return
  }
  let now = views.all[v].revision
  if job.report.status == std.fs.Ok && !std.ap.equal now job.report.result && !std.ap.equal now job.tried then {
    let _ = tell { }
  }
}

-- Show the first open question until a person picks something else.
fn choose = {
  if job.picked >= 0 && job.picked < rows.len && !(rows[job.picked].asks && rows[job.picked].settled) then return
  job.picked = -1
  for i in 0..rows.len {
    if rows[i].asks && !rows[i].settled then {
      job.picked = i
      return
    }
  }
}

fn page pane ref files.Browser, v int, w int = {
  use std.ui
  refresh pane v
  let main = target v
  if main < 0 then return
  let into = views.all[main].name
  let branch = views.all[views.all[v].source].name
  ui.box { w = ui.FILL, padx = 8, pady = 6, gap = 10 } {
    if job.view != v then {
      if views.all[v].merged then {
        var text = buffer 512 byte
        data.addtext (ref text) into
        data.addtext (ref text) " has this result."
        ui.para text look.colors.text
      } else ui.para "Another review is being compared." look.colors.quiet
      return
    }
    if job.working && rows.len == 0 then {
      ui.para "Comparing..." look.colors.quiet
      return
    }
    trouble ()
    status v into branch
    for pass in 0..2 {
      var any = false
      for i in 0..rows.len {
        if rows[i].asks != (pass == 0) then continue
        if !any then ui.title (if pass == 0 then "Questions" else "Changes that need no answer") look.colors.text
        any = true
        item i into branch w
      }
    }
    if job.report.more > 0 then ui.para (look.num2 job.report.more " more are not shown here. Questions among them still count.") look.colors.quiet
    ui.title "The result" look.colors.text
  }
}

fn status v int, into str, branch str = {
  let r = ref job.report
  var text = buffer 512 byte
  if r.finished || views.all[v].merged then {
    data.addtext (ref text) into
    data.addtext (ref text) " has this result. Programs that were running keep running as they were."
  } else if job.working then data.addtext (ref text) "Comparing again..." else if stale v then {
    data.addtext (ref text) into
    data.addtext (ref text) " changed since this was compared. Compare again to take that in. Your answers are kept."
  } else if r.status == std.fs.Ok then {
    if r.open == 1 then data.addtext (ref text) "One question is open." else if r.open > 1 then {
      data.addtext (ref text) (look.num2 r.open " questions are open.")
    } else {
      data.addtext (ref text) "Every question is answered. Try the result below, then finish to put it into "
      data.addtext (ref text) into
      data.addtext (ref text) "."
    }
  }
  if text.len > 0 then std.ui.para text look.colors.text
  let source = views.all[views.all[v].source]
  if r.status == std.fs.Ok && !std.ap.equal source.revision r.source then {
    trim text
    data.addtext (ref text) branch
    data.addtext (ref text) " has newer saves. This review stays with the version it began with, and the newer saves can have a review of their own."
    std.ui.para text look.colors.quiet
  }
}

fn part p worker.Piece -> str = texts[p.start..p.end]

fn says row view worker.Row, into str, branch str -> buffer 128 byte = {
  use sys.review
  var out = buffer 128 byte
  let k = row[0].kind
  let mine = if row[0].first then into else "This result"
  let theirs = if row[0].first then branch else into
  if row[0].settled then {
    data.add128 (ref out) "Answered"
    return out
  }
  if k == u32 review.FromTarget then {
    data.add128 (ref out) "Changed in "
    data.add128 (ref out) mine
  } else if k == u32 review.FromSource then {
    data.add128 (ref out) "Changed in "
    data.add128 (ref out) theirs
  } else data.add128 (ref out) (if k == u32 review.OnBoth then "The same change in both" else if k == u32 review.Conflict || k == u32 review.Whole then "Changed differently in both" else if k == u32 review.Competing then "Both added this name" else if k == u32 review.Rebound then "Now means something else" else if k == u32 review.Unread then "The result has an error" else "Moved")
  out
}

fn item i int, into str, branch str, w int = {
  use std.ui
  let row = ref rows[i]
  let open = job.picked == i
  ui.key i
  ui.box { w = ui.FILL, gap = 6 } {
    use sys.review
    let p = ui.press 1 { row = true, w = ui.FILL, h = 30, padx = 8, gap = 8, across = ui.Center, radius = 4, hover = look.colors.hover, color = (if open then look.colors.button else 0) } {
      look.icon (if row.settled || !row.asks then ui.icons.Checkmark else ui.icons.Circle) look.colors.text
      ui.cuttitle (part row.name) look.colors.text ui.Start
      ui.label (says rows[i..i + 1] into branch) look.colors.quiet 11 false
    }
    if p.clicked then {
      job.picked = if open then -1 else i
      ui.again ()
    }
    if !open then return
    let mine = if row.first then into else "This result before"
    let theirs = if row.first then branch else into
    if row.kind == u32 review.Unread then {
      ui.para (part row.pieces[review.CANDIDATE]) look.colors.text
      ui.para "Open the file below and correct it." look.colors.quiet
      return
    }
    ui.box { row = true, w = ui.FILL, gap = 8 } {
      let third = (w - 32) / 3
      if row.asks then {
        side 1 mine row.pieces[review.TARGET] third look.colors.window
        side 2 theirs row.pieces[review.SOURCE] third look.colors.window
      } else side 1 "Before" row.pieces[review.BASE] (third * 3 / 2) look.colors.removed
      side 3 "Result" row.pieces[review.CANDIDATE] (if row.asks then third else third * 3 / 2) (if row.asks then look.colors.window else look.colors.added)
    }
    if row.asks && !row.settled && current job.view then ui.box { row = true, w = ui.FILL, gap = 6, across = ui.Center } {
      if files.button 4 "Keep the Result" ui.icons.Checkmark true then {
        let _ = tell { step = worker.Accept, round = row.round, key = row.key, holds = row.holds }
      }
      ui.para "Or open the file below and change it." look.colors.quiet
    }
  }
}

fn side k int, title str, p worker.Piece, w int, color u64 = {
  use std.ui
  ui.key k
  ui.box { w = ui.FILL, gap = 4 } {
    ui.cuttitle title look.colors.quiet ui.Start
    if !p.present then ui.para "Not there" look.colors.quiet else if !p.readable then ui.para "This version has the file. It holds no text to show." look.colors.quiet else {
      let more = revision.snippet (part p) 0 14 w color
      if more || p.cut then ui.para "Only the beginning is shown." look.colors.quiet
    }
  }
}

fn footer pane ref files.Browser, v int = {
  if job.view != v || job.working || job.report.finished || views.all[v].merged then return
  let ok = job.report.status == std.fs.Ok
  if (!ok || stale v) && files.button 58 "Compare Again" std.ui.icons.Reload ok then {
    if job.orders then {
      let _ = tell { step = worker.Compare }
    } else {
      want v views.all[v].source pane.window
    }
  }
  if ok && job.report.ready && !stale v && files.button 59 "Finish Review" std.ui.icons.Checkmark true then {
    let _ = tell { step = worker.Publish }
  }
}

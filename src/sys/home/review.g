-- Reviewing one branch's saves into the project's first branch. The review
-- is sys.review's, kept in the project, and a cell of its own runs it
-- (worker). Home passes that cell's questions on to Source (relay), draws
-- what it found and sends what a person decides. Its result is a branch too, so
-- its files open, run and save like any other version's.
--
-- One review is worked on at a time. Its page starts it, also after a
-- restart, and nothing of it lives only here.
type Job = rec
  view int,
  source int,
  revision arr 32 byte,
  window int,
  child opt cell,
  orders opt wchan worker.Order,
  working bool,
  report worker.Report,
  stood arr 32 byte,
  tried arr 32 byte,
  picked int

global job Job
global reports opt rchan worker.Report
global rows buffer worker.ROWS worker.Row
global texts arr worker.TEXTS byte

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

-- Two reviews of a branch differ in the revision they are of. own is the
-- review's row if it has one, whose name is no other review's.
fn called source int, own int, id str -> buffer 64 byte = {
  var out = look.words "Review of "
  let branch = views.all[source].name
  data.add (ref out) branch[0..look.fit branch 40]
  for v in views.PERSONAL + 1..views.all.len {
    if v == own || views.all[v].source != source || !data.same views.all[v].name out then continue
    var start = 0
    while start < id.len && id[start] != 45 { start = start + 1 }
    start = look.min id.len (start + 1)
    data.add (ref out) ", "
    data.add (ref out) id[start..look.min id.len (start + 6)]
    break
  }
  out
}

fn admit source int, id str, branch int -> int = {
  let s = views.Selector { filesystem = views.filesystem source, branch = branch }
  let v = views.find s
  if v >= 0 && views.granted v then return v
  let i = projects.find s.filesystem
  if i < 0 then return -1
  let root = if let r = projects.lend i then r else return -1
  let made = views.supply s projects.all[i].name (called source (views.find s) id) root source
  if made < 0 then return -1
  let w = ref views.all[made]
  trim w.review
  data.add (ref w.review) id
  made
}

-- The view of the branch that a review of v goes into.
fn target v int -> int = {
  if projects.find (views.filesystem v) < 0 then -1 else views.find { filesystem = views.filesystem v, branch = std.fs.MAIN }
}

-- ---- The cell ----

-- What a page asked for while it was drawn: the result of a known review,
-- or 0 to review source: at revision, or if that is zero what it has now,
-- counting a save just made there.
type Wanted = rec
  view int,
  source int,
  window int,
  look int,
  revision std.fs.Digest

global asked opt Wanted

fn advance = {
  let next = if let w = asked then w else return
  if job.working || relay.slots[relay.REVIEW].busy then return
  if !projects.seen (projects.find (views.filesystem next.source)) next.look then return
  asked = None
  std.ui.again ()
  let latest = std.ap.equal next.revision (arr 32 byte)
  let done = begin next.view next.source next.window (if latest then views.all[next.source].revision else next.revision)
  if done != std.fs.Ok then job = Job { view = next.view, source = next.source, window = next.window, report = worker.Report { status = done }, picked = -1 }
}

-- Whether the review that a person began last found that Main has this
-- revision, or nothing else to review in it.
fn empty source int, revision std.fs.Digest -> bool = job.view == 0 && job.source == source && !job.working && job.report.status == std.fs.End && std.ap.equal job.revision revision

-- Whether a branch's page waits for its review to begin.
fn waits v int -> bool = if let w = asked then w.view == 0 && w.source == v else false

fn want v int, source int, window int = {
  asked = Some Wanted { v, source, window, (if v > 0 then 0 else projects.next (projects.find (views.filesystem source))), arr 32 byte }
  std.ui.again ()
}

-- Review what a branch had at one revision, whatever it has now.
fn wantat source int, window int, revision std.fs.Digest = {
  asked = Some Wanted { 0, source, window, 0, revision }
  std.ui.again ()
}

fn begin v int, source int, window int, revision std.fs.Digest -> std.fs.Status = {
  use std.fs
  let i = projects.find (views.filesystem source)
  if i < 0 then return fs.Unavailable
  if v == 0 then {
    let id = name views.all[source].selector.branch revision
    for r in views.PERSONAL + 1..views.all.len {
      if views.all[r].source != source || !data.same views.all[r].review id then continue
      files.reveal (files.bywindow window) (views.top r)
      return fs.Ok
    }
  }
  let root = if let r = projects.lend i then r else return fs.Unavailable
  let line = if let l = relay.connect relay.REVIEW then l else return fs.Full
  let tx, rx = channel worker.Report 1
  let ask, orders = channel worker.Order 1
  var start = worker.Start { root = root, line = line, orders = orders, reports = tx }
  if v > 0 then start.id = views.all[v].review else {
    start.id = name views.all[source].selector.branch revision
    start.source = revision
    start.branch = views.all[source].selector.branch
    start.target = fs.FileRef { views.filesystem source, fs.MAIN }
  }
  reports = Some rx
  trim rows
  let child = spawn prog worker.main start
  job = Job { view = v, source = source, revision = revision, window = window, child = child, orders = Some ask, picked = -1 }
  if tell { } then fs.Ok else fs.Unavailable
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

fn take event opt worker.Report = {
  std.ui.again ()
  job.working = false
  var r = if let report = event then report else {
    reports = None
    job.orders = None
    job.report.status = std.fs.Unavailable
    return
  }
  let whole = filled (ref r)
  job.report = r
  if !whole then job.report.status = std.fs.Unavailable
  let v = held job.report.there
  if v >= 0 then job.stood = views.all[v].revision
  choose ()
  if job.view == 0 && job.report.candidate.file != 0 then opened ()
}

-- A new review has its result now. Go there if the person still waits.
fn opened = {
  let p = ref job
  let r = ref p.report
  let id = name views.all[p.source].selector.branch r.source
  p.view = admit p.source id r.candidate.file
  if p.view < 0 then {
    p.view = 0
    p.report.status = std.fs.Full
    return
  }
  views.all[p.view].revision = r.result
  views.all[p.view].arrived = true
  p.tried = r.result
  let pane = files.bywindow p.window
  let here = pane.place.id == views.top p.source || views.talk pane.place.id && (views.node pane.place.id).view == p.source
  if here && pane.editing == files.Browse then files.reveal pane (views.top p.view)
}

fn filled r ref worker.Report -> bool = {
  trim rows
  if r.rows == 0 then return true
  let size = (encode worker.Row { }).len
  let start = r.rows * size
  if r.rows > worker.ROWS || start > r.size || r.size - start > worker.TEXTS then return false
  let held = r.memory
  let m = if let memory = held then memory else return false
  var bytes = arr 1024 byte
  for i in 0..r.rows {
    if !memread m (i * size) bytes[0..size] then return false
    push rows (try decode worker.Row bytes[0..size])
  }
  memread m start texts[0..r.size - start]
}

-- ---- On a branch's page ----

fn wanted v int -> bool = views.all[v].source == views.PERSONAL && !views.all[v].merged && !views.all[v].closed && !job.working && target v >= 0 && target v != v && blocked v < 0

-- The branch that keeps this one's review from going on, because more was
-- saved apart there than one revision can join. A review that has begun
-- keeps the revision it takes in, so its source does not count. Nothing
-- holds up what Main has already.
fn blocked v int -> int = {
  let main = target v
  if views.all[v].merged then -1 else if main >= 0 && views.all[main].crowded then main else if views.all[v].crowded then v else -1
}

fn crowd v int = {
  var text = buffer 512 byte
  data.addtext (ref text) "More saves were made apart in "
  data.addtext (ref text) views.all[v].name
  data.addtext (ref text) " than a review can join. The next save there, in any file, joins them."
  std.ui.para text look.colors.text
}

-- Whether the first branch has what this one saved.
fn standing pane ref files.Browser, v int = {
  let main = target v
  if views.exact v || !views.granted v || main < 0 || views.all[v].source != views.PERSONAL then return
  if blocked v >= 0 then return crowd (blocked v)
  if main == v then return
  var text = buffer 512 byte
  data.addtext (ref text) views.all[main].name
  data.addtext (ref text) (if views.all[v].merged then " has everything saved here." else " does not have the latest saves from here.")
  std.ui.para text look.colors.text
  progress pane v
}

-- How the review that a person just asked for gets on, until it has a page,
-- or why none can be asked for.
fn progress pane ref files.Browser, v int = {
  let main = target v
  if main < 0 || main == v || !views.granted v then return
  if blocked v >= 0 then return crowd (blocked v)
  if waits v then return std.ui.para "Comparing the two versions..." look.colors.quiet
  if job.source != v || job.view != 0 then return
  if job.working then std.ui.para "Comparing the two versions..." look.colors.quiet else trouble pane views.all[main].name views.all[v].name
}

fn pending i int, v int -> bool = {
  let r = ref views.all[i]
  r.source == v && !r.merged && !r.closed && !views.exact i && views.granted i
}

fn begun v int -> bool = {
  for i in views.PERSONAL + 1..views.all.len { if pending i v then return true }
  false
}

-- The reviews of this branch that Main has not taken. Nothing says which of
-- several began last, so then the row leads to the branch's page, which
-- lists them.
fn unfinished pane ref files.Browser, v int = {
  var one = -1
  var n = 0
  for i in views.PERSONAL + 1..views.all.len {
    if !pending i v then continue
    one = i
    n = n + 1
  }
  if n == 1 then files.link pane (views.top one) "Not finished" "" else if n > 1 then files.link pane (views.top v) (look.num2 n " reviews are not finished") ""
}

fn held there worker.Version -> int = match there {
  worker.Main => target job.source
  worker.Source => job.source
  worker.Result => job.view
  _ => -1
}

-- A save after a file stopped the review may have settled it.
fn trouble pane ref files.Browser, into str, branch str = {
  use std.fs std.ui
  let r = ref job.report
  if r.status == fs.Ok then return
  let v = held r.there
  if r.status == fs.Conflict && v >= 0 && !std.ap.equal views.all[v].revision job.stood then return
  var text = buffer 512 byte
  if r.stopped.len > 0 && r.status != fs.Full then {
    data.addtext (ref text) r.stopped
    if r.there != worker.Unknown then {
      data.addtext (ref text) " in "
      data.addtext (ref text) (if r.there == worker.Result then "this result" else whose r.there into branch)
    }
    data.addtext (ref text) ": "
  }
  if r.status == fs.Invalid && data.same r.stopped "choice" then return ui.para "That side has nothing to use here. Edit the file below, then try again." look.colors.text
  data.addtext (ref text) (match r.status {
    fs.End => "There is nothing to review."
    fs.Conflict => if r.stopped.len == 0 then "Somebody saved here a moment ago. Try again." else "This file has more than one version, or somebody saved it a moment ago. Its page shows what is there. Settle it if it has several, then try again."
    fs.Invalid => "A review cannot read this. An alias, for example, has to be replaced by the file."
    fs.Missing => "Some of these saves are not on this computer yet."
    fs.Busy => "Somebody keeps saving here. Try again in a moment."
    fs.Full => "There is no room for this review. Close other windows of this project and try again. It takes projects with up to 40 MiB of G."
    fs.Unavailable => "The comparison stopped. Try again to go on from where it was. If it stops again, this Garden may be short of memory."
    fs.Denied => "You may not save in this project."
    _ => "The project did not answer. Try again to go on from where it was."
  })
  ui.para text look.colors.text
  if r.status == fs.Conflict then apart.lead pane 7 v r.file r.stopped
}

-- ---- The review's page ----

-- Whether the version a review goes into has moved past the comparison.
fn stale v int -> bool = {
  let main = target v
  main >= 0 && !job.report.finished && !views.all[v].merged && !std.ap.equal views.all[main].revision job.report.main
}

fn current v int -> bool = job.view == v && !job.working && job.report.status == std.fs.Ok && blocked v < 0

-- Whether another window shows the review that is worked on. One window
-- must not take it from the other unless a person asks.
fn elsewhere pane ref files.Browser -> bool = {
  if job.view == 0 then return false
  let id = views.top job.view
  for i in 0..files.BROWSERS {
    let w = ref files.windows[i]
    if w.window != 0 && w.window != pane.window && frame.index w.window >= 0 && w.place.id == id then return true
  }
  false
}

-- Begin or go on with the review when its page is shown. The result is
-- judged again after a save in it, once for each revision that Home sees.
fn refresh pane ref files.Browser, v int = {
  if views.all[v].merged && job.view != v || job.working || !views.granted v || blocked v >= 0 then return
  if job.view != v then {
    let taken = if let _ = asked then true else elsewhere pane
    if !taken then want v views.all[v].source pane.window
    return
  }
  let now = views.all[v].revision
  if job.report.status == std.fs.Ok && !std.ap.equal now job.report.result && !std.ap.equal now job.tried then {
    let _ = tell { }
  }
}

-- Show the first open question, or the first change if nothing is open,
-- until a person picks something else.
fn choose = {
  if job.picked >= 0 && job.picked < rows.len && !(rows[job.picked].asks && rows[job.picked].settled) then return
  job.picked = -1
  for i in 0..rows.len {
    if rows[i].asks && !rows[i].settled then {
      job.picked = i
      return
    }
  }
  if job.report.open == 0 && rows.len > 0 then job.picked = 0
}

-- Whether anything in this review was ever a question.
fn asks -> bool = {
  for row in rows { if row.asks then return true }
  false
}

fn page pane ref files.Browser, v int, w int = {
  use std.ui
  refresh pane v
  let main = target v
  if main < 0 then return
  let into = views.all[main].name
  let branch = views.all[views.all[v].source].name
  ui.box { w = ui.FILL, padx = 8, pady = 6, gap = 10 } {
    let stuck = if job.view == v && job.report.finished then -1 else blocked v
    if stuck >= 0 then crowd stuck
    if job.view != v then {
      if stuck >= 0 then return
      if views.all[v].merged then {
        var text = buffer 512 byte
        data.addtext (ref text) into
        data.addtext (ref text) " has this result."
        ui.para text look.colors.text
      } else ui.para (if !views.granted v then "This review cannot be opened now." else if elsewhere pane then "Home works on one review at a time, and another window shows one." else "Comparing...") look.colors.quiet
      return
    }
    if job.working && rows.len == 0 then {
      ui.para "Comparing..." look.colors.quiet
      return
    }
    if stuck < 0 then {
      trouble pane into branch
      status v into branch
    }
    for pass in 0..2 {
      var any = false
      for i in 0..rows.len {
        if rows[i].asks != (pass == 0) then continue
        if !any then ui.title (if pass == 0 then "Questions" else "Changes that need no answer") look.colors.text
        any = true
        item i into branch w
      }
    }
    if job.report.more > 0 then ui.para (look.num2 job.report.more (if job.report.open > 0 then " more are not shown here. Open questions come first, and more of them appear as you answer." else " more are not shown here.")) look.colors.quiet
    ui.title "The result" look.colors.text
  }
}

fn status v int, into str, branch str = {
  let r = ref job.report
  var text = buffer 512 byte
  if r.finished || views.all[v].merged then {
    data.addtext (ref text) into
    data.addtext (ref text) " has this result. Programs that were running keep running as they were."
  } else if job.working then data.addtext (ref text) "Comparing again..." else if r.status == std.fs.Ok && stale v then {
    data.addtext (ref text) into
    data.addtext (ref text) " changed since this was compared. Compare again to take that in. Your answers are kept."
  } else if r.status == std.fs.Ok then {
    if r.open == 1 then data.addtext (ref text) "One question is open." else if r.open > 1 then {
      data.addtext (ref text) (look.num2 r.open " questions are open.")
    } else {
      data.addtext (ref text) (if asks () then "Every question is answered." else "Nothing here needs an answer.")
      data.addtext (ref text) " Run the result to try it, then finish to put it into "
      data.addtext (ref text) into
      data.addtext (ref text) "."
    }
  }
  if text.len > 0 then std.ui.para text look.colors.text
  let source = views.all[views.all[v].source]
  if r.status == std.fs.Ok && !source.closed && !std.ap.equal source.revision r.source then {
    trim text
    data.addtext (ref text) branch
    data.addtext (ref text) " has newer saves. This review stays with the version it began with, and the newer saves can have a review of their own."
    std.ui.para text look.colors.quiet
  }
}

fn part p worker.Piece -> str = texts[p.start..p.end]

fn whose v worker.Version, into str, branch str -> str = match v {
  worker.Main => into
  worker.Source => branch
  _ => "This result"
}

fn says row view worker.Row, into str, branch str -> buffer 128 byte = {
  use sys.review
  var out = buffer 128 byte
  let k = row[0].kind
  let mine = whose row[0].mine into branch
  let theirs = whose row[0].theirs into branch
  if row[0].asks && row[0].settled then {
    data.add128 (ref out) "Answered"
    return out
  }
  if k == u32 review.FromTarget then {
    data.add128 (ref out) "Changed in "
    data.add128 (ref out) mine
  } else if k == u32 review.FromSource then {
    data.add128 (ref out) "Changed in "
    data.add128 (ref out) theirs
  } else data.add128 (ref out) (if k == u32 review.OnBoth then "The same change in both" else if k == u32 review.Conflict || k == u32 review.Whole then "Changed differently in both" else if k == u32 review.Competing then "Both added this name" else if k == u32 review.Rebound then "Now means something else" else if k == u32 review.Unread then if row[0].whole then "Not all of it could be checked" else "It has an error" else "Moved")
  out
}

-- A row to press. Without a note it leads to another page.
fn line key int, icon std.ui.icons.Icon, name str, note str, filled bool -> bool = {
  use std.ui
  let p = ui.press key { row = true, w = ui.FILL, h = 30, padx = 8, gap = 8, across = ui.Center, radius = 4, hover = look.colors.hover, color = (if filled then look.colors.button else 0) } {
    look.icon icon look.colors.text
    ui.cuttitle name look.colors.text ui.Start
    if note.len > 0 then ui.label note look.colors.quiet 11 false else look.icon ui.icons.ChevronRight look.colors.text
  }
  p.clicked
}

fn item i int, into str, branch str, w int = {
  use std.ui
  let row = ref rows[i]
  let open = job.picked == i
  ui.key i
  ui.box { w = ui.FILL, gap = 6 } {
    use sys.review
    var name = buffer 160 byte
    for b in (part row.name)[0..look.fit (part row.name) 128] { push name b }
    if row.header then for b in ", its comments" { push name b }
    if row.kind == u32 review.Unread then for b in "The result" { push name b }
    if line 1 (if row.settled || !row.asks then ui.icons.Checkmark else ui.icons.Circle) name (says rows[i..i + 1] into branch) open then {
      job.picked = if open then -1 else i
      ui.again ()
    }
    if !open then return
    let mine = if row.first then into else "Before"
    let theirs = whose row.theirs into branch
    let answers = row.asks && !row.settled && current job.view
    if answers then ui.box { row = true, w = ui.FILL, gap = 8 } {
      if row.first && (row.kind == u32 review.Conflict || row.kind == u32 review.Whole) then {
        choice 5 "Use " into worker.Mine i
        choice 6 "Use " branch worker.Theirs i
      }
      choice 4 "Keep Result" "" worker.Accept i
    }
    if row.kind == u32 review.Unread then {
      let why = row.pieces[review.CANDIDATE]
      let none = why.end == why.start
      if row.whole then ui.para (if none then "Some version has no G where the others have it, so each file was compared as a whole." else "Some version cannot be read as G, so each file was compared as a whole. This is why:") look.colors.text
      if !none then {
        ui.para (part why) look.colors.text
        ui.para (if why.cut then "Only the beginning is shown." else "There can be more. A name that is missing stops the check before it finds other errors.") look.colors.quiet
      }
      if answers then ui.para "Correct it in its file below. Or keep the result as it is, for example when a build makes what is missing." look.colors.quiet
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
    if answers then ui.para "Or change the result in its file below." look.colors.quiet
  }
}

-- Each answer stands over the text it is about, where a long text cannot
-- push it out of sight.
fn choice k int, text str, name str, step worker.Step, i int = {
  use std.ui
  var label = look.words text
  data.add (ref label) name[0..look.fit name 16]
  ui.key k
  ui.box { w = ui.FILL } {
    if files.button 1 label ui.icons.Checkmark false then {
      let _ = tell { step = step, key = rows[i].key, holds = rows[i].holds }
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
  use std.ui.icons
  if job.working then return
  if job.view != v then {
    if !views.all[v].merged && views.granted v && elsewhere pane && files.button 58 "Compare Here" icons.Reload true then want v views.all[v].source pane.window
    return
  }
  if job.report.finished || views.all[v].merged then {
    let main = target v
    if main < 0 then return
    var label = look.words "Open "
    data.add (ref label) views.all[main].name[0..look.fit views.all[main].name 32]
    if files.button 61 label icons.Branch true then files.reveal pane (views.top main)
    return
  }
  if blocked v >= 0 then return
  let ok = job.report.status == std.fs.Ok
  if ok && stale v && files.button 58 "Compare Again" icons.Reload true then { let _ = tell { } }
  if !ok && files.button 58 "Try Again" icons.Reload false then want v views.all[v].source pane.window
  if ok && job.report.ready && !stale v && files.button 59 "Finish Review" icons.Checkmark true then {
    let _ = tell { step = worker.Publish }
  }
}

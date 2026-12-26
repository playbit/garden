-- sys.home.source: the main area while Source or a node of it is
-- selected (docs/home.md 2), one white card: at its top the browser, the
-- columns of the threads and of the source graph at where the current
-- thread is read, as Finder's column view browses, by the pointer and by
-- the arrow keys; under it the page of the current thread, or of the node
-- selected with its inspector.

-- The browser's height, and a column's width.
const COLUMNS int = 240

const COLUMNW int = 272

-- mw is the main area's width.
fn view mw int = {
  use std.ui
  data.wantcolumn data.ROOT
  data.wantchanges current
  data.wantchanges data.STABLE
  if frame.front () == frame.HOME then keys ()
  ui.box { w = ui.FILL, h = ui.FILL, color = look.colors.window, radius = look.CARDROUND } {
    columns mw
    ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
    if selected == PageNode then nodeview path[depth - 1] mw else {
      ui.box { w = ui.FILL, h = ui.FILL, scroll = true } {
        if onconcluded then concludedpage () else threadpage current
      }
    }
  }
}

-- How many threads are concluded: landed or discarded.
fn nconcluded -> int = {
  var n = 0
  for t in 0..data.threads.len { if isconcluded t then n = n + 1 }
  n
}

fn isconcluded t int -> bool = data.threads[t].state == data.Landed || data.threads[t].state == data.Discarded

-- ---- The columns ----

-- The columns COLUMNW wide, in a row that scrolls across them and keeps
-- its end in view as columns are added, each scrolling down its own rows:
-- the threads; the concluded threads while Concluded Threads is selected;
-- then, unless that row is itself the deepest selected, a column for
-- every level the path reaches: the root's entries, those of each
-- namespace on the path, and of the namespace selected. What a press
-- selected brings the last column into view, what a key or a link
-- selected its row (sys.home, bringcolumn and bringrow).
fn columns mw int = {
  var levels = depth
  if depth > 0 && isns path[depth - 1] then levels = depth + 1
  if levels == 0 then levels = 1
  let names = !onconcluded
  std.ui.box { row = true, w = std.ui.FILL, h = COLUMNS, scroll = true, tail = true } {
    columnbox 0 false { scrolling { threadcolumn () } }
    if concluded then columnbox 1 false { scrolling { concludedcolumn () } }
    if names && data.live && data.rootlisted == data.Refused then empty (look.max COLUMNW (mw - 2 * COLUMNW)) else if names then {
      for k in 0..levels { columnbox (10 + k) (k == levels - 1) { column k } }
    }
  }
}

-- A column keyed k, what the block describes in it, and the rule at its
-- right; the last one brought into view when a press asked for that.
-- Its rows are inset 8 by what holds them: a list, or scrolling.
fn columnbox k int, last bool, body (fn) = {
  use std.ui
  ui.key k
  ui.box { row = true, w = COLUMNW, h = ui.FILL } {
    ui.box { w = COLUMNW - 1, h = ui.FILL } {
      if last && bringcolumn then {
        ui.reveal ()
        bringcolumn = false
      }
      body ()
    }
    ui.rect { w = 1, h = ui.FILL, color = look.colors.rule }
  }
}

-- What a column's rows are in: a box that scrolls, padded from the
-- column's edges, for the columns whose rows are few.
fn scrolling body (fn) = std.ui.box { w = std.ui.FILL, h = std.ui.FILL, padx = 8, pady = 8, scroll = true } {
  body ()
}

-- The first column: main and stable, the open threads, Concluded Threads
-- with their count when there are any, and New thread, which makes main
-- current and gives the composer the keys.
fn threadcolumn = {
  use std.ui
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Branch then threadrow t (!concluded)
  }
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Open then threadrow t (!concluded)
  }
  let n = nconcluded ()
  if n > 0 then {
    let focused = onconcluded
    look.row 9000 0 focused (concluded && !onconcluded) { p =>
      if p.held || p.clicked then ui.letgo ()
      if p.clicked then pickconcluded ()
      if focused && bringrow then {
        ui.reveal ()
        bringrow = false
      }
      look.icon ui.icons.Checkmark (look.ink focused)
      ui.text "Concluded Threads" (look.ink focused)
      ui.cut (look.num "" n) (if focused then look.colors.accenttext else look.colors.quiet) ui.End
      look.icon ui.icons.ChevronRight (look.ink focused)
    }
  }
  ui.rect { h = 8 }
  if look.button 9999 "New thread" false then {
    pickthread data.MAIN
    if panelfits then {
      panelopen = true
      ui.grab ()
    }
  }
}

-- The concluded threads, landed and discarded, in their order.
fn concludedcolumn = for t in 0..data.threads.len {
  if isconcluded t then threadrow t (!onconcluded)
}

-- Thread t's row where its column is the one the current thread is
-- selected in (here): black while it is the deepest selected, grey while
-- a node under it is; the dot when it has changes, and the chevron.
-- Pressed, it is made current and its page shown.
fn threadrow t int, here bool = {
  let th = data.threads[t]
  let mine = here && current == t
  let focused = mine && depth == 0
  look.row (t + 1) 0 focused (mine && depth > 0) { p =>
    use std.ui
    if p.held || p.clicked then ui.letgo ()
    if p.clicked then {
      pickthread t
      choose PageSource
    }
    if focused && bringrow then {
      ui.reveal ()
      bringrow = false
    }
    look.icon (if th.state == data.Branch then ui.icons.Branch else ui.icons.Things) (look.ink focused)
    ui.cut th.name (look.ink focused) ui.Start
    if th.state == data.Open && data.changecount t > 0 then look.dot focused
    look.icon ui.icons.ChevronRight (look.ink focused)
  }
}

-- ---- The keys ----

-- The keys while no field has them, which are the browser's (docs/home.md
-- 5): up and down move the selection in its column, right selects the
-- first row of what is selected and left the row it is under, as
-- Finder's column view does; the threads' column is the first, and right
-- from a thread selects the root's first entry. A character typed goes
-- to the composer, and the keys with it, so that a person just types:
-- the panel comes back for it when its toggle had collapsed it, and where
-- the window has no room for the panel, or the current thread is
-- concluded and has no composer, the character is dropped. A
-- namespace entered whose entries are not in the table yet is entered
-- once they are.
fn keys = {
  use std.ui
  enter ()
  let n = ui.keys ()
  for q in 0..n {
    let code = ui.keyevents[q].logical
    if ui.keyevents[q].textsize != 0 then {
      if panelfits && !data.concluded current then {
        ui.used q
        if !panelopen then ui.again ()
        panelopen = true
        ui.grab ()
        return
      }
    } else match code {
      ui.KEY_UP => step false
      ui.KEY_DOWN => step true
      ui.KEY_LEFT => left ()
      ui.KEY_RIGHT => right ()
      _ => { }
    }
  }
  ui.used n
}

fn left = {
  if depth > 1 then pick (depth - 2) path[depth - 2] else if depth == 1 then {
    choose PageSource
    bykey ()
  } else if concluded && !onconcluded then {
    onconcluded = true
    bykey ()
  }
}

fn right = {
  if depth == 0 && onconcluded then {
    for t in 0..data.threads.len {
      if isconcluded t then {
        pickthread t
        choose PageSource
        bykey ()
        return
      }
    }
  } else if depth == 0 then firstof data.ROOT 0 else if isns path[depth - 1] then {
    entering = path[depth - 1]
    enter ()
  }
}

-- A move made by a key: its row brought into view, and the place it
-- shows replacing the last of the history while keys move in a row
-- (sys.home, "History").
fn bykey = {
  bringrow = true
  keyed = true
  std.ui.again ()
}

-- The namespace whose first entry right selects once its entries are in
-- the table, or -1.
global entering int = -1

fn enter = if entering >= 0 then {
  let ns = entering
  data.wantcolumn ns
  if !data.listed ns then return
  entering = -1
  if depth > 0 && path[depth - 1] == ns then firstof ns depth
}

-- The row after the one selected in its column, or before it: an entry,
-- or with no node selected a thread in the first column or among the
-- concluded ones.
fn step down bool = {
  if depth == 0 then {
    stepthread down
    return
  }
  let level = depth - 1
  let parent = if level == 0 then data.ROOT else path[level - 1]
  var before = -1
  var past = false
  for x in 0..data.nentries {
    if data.entries[x].parent == parent then {
      if past then {
        pick level x
        return
      }
      if x == path[level] then {
        if !down then {
          if before >= 0 then pick level before
          return
        }
        past = true
      }
      before = x
    }
  }
}

-- The thread after the current one in the column it is selected in, or
-- before it: in the first column main, stable, the open threads and
-- Concluded Threads; among the concluded, those.
fn stepthread down bool = {
  var order = arr 64 int
  var n = 0
  var sel = -1
  if concluded && !onconcluded then {
    for t in 0..data.threads.len {
      if isconcluded t && n < 64 then {
        if t == current then sel = n
        order[n] = t
        n = n + 1
      }
    }
  } else {
    for t in 0..data.threads.len {
      if data.threads[t].state == data.Branch && n < 64 then {
        if t == current && !onconcluded then sel = n
        order[n] = t
        n = n + 1
      }
    }
    for t in 0..data.threads.len {
      if data.threads[t].state == data.Open && n < 64 then {
        if t == current && !onconcluded then sel = n
        order[n] = t
        n = n + 1
      }
    }
    if nconcluded () > 0 && n < 64 then {
      if onconcluded then sel = n
      order[n] = -1
      n = n + 1
    }
  }
  let to = if down then sel + 1 else sel - 1
  if sel < 0 || to < 0 || to >= n then return
  if order[to] < 0 then pickconcluded () else {
    pickthread order[to]
    choose PageSource
  }
  bykey ()
}

-- The first entry of namespace parent selected, in the column of level.
fn firstof parent int, level int = {
  for x in 0..data.nentries {
    if data.entries[x].parent == parent then {
      pick level x
      return
    }
  }
}

-- Entry e selected by a key in the column of level, as a press selects
-- it, and its row brought into view.
fn pick level int, e int = {
  selectnode level e
  bringcolumn = false
  bykey ()
}

-- In place of the columns of names, when the graph's root could not be
-- listed, w wide: an empty graph, whose main has no commit, says how to
-- fill it; otherwise what the source cell or the gateway said.
fn empty w int = {
  use std.ui
  ui.box { w = w, h = ui.FILL, padx = 16, pady = 24, gap = 8, along = ui.Center } {
    if contains data.rootproblem "no session, ref or commit is named main" then {
      look.note "The source graph is empty: nothing was imported into it."
      look.note "garden src import src fills it from a repository's src/."
    } else {
      look.note "The source graph could not be read."
      ui.para (if data.rootproblem.len > 0 then data.rootproblem else "The gateway refused: is there a source cell on the line?") look.colors.quiet
    }
    if data.management then sharing.hashbuttons ()
  }
}

fn contains s str, part str -> bool = {
  var i = 0
  while i + part.len <= s.len {
    if data.same s[i..i + part.len] part then return true
    i = i + 1
  }
  false
}

fn isns e int -> bool = data.entries[e].kind == data.Namespace || data.entries[e].kind == data.Program

-- A window is at most 4,096 elements and 4,096 scene nodes (ui), and what
-- is described last is what does not fit: the thread panel and its
-- composer. A column's rows are a list, which describes the rows in
-- view however many the namespace has. A page's lines stop at PAGESTOP,
-- or earlier to leave space for the panel, composer and windows in
-- front. The page says what it left out.
const PAGESTOP int = 2900

-- The entries of the namespace at level of the path, the root's at 0, a
-- row each, in a list: the block is run for the rows in view, each found
-- from the one before it, so a column costs one pass over the entries.
-- The row picked by a key or from a link is brought into view, wherever
-- it is in the list, and its column with it in the strip of columns.
-- Run and Add by hash stay above the root's rows while they scroll.
fn column level int = {
  use std.ui
  let parent = if level == 0 then data.ROOT else path[level - 1]
  data.wantcolumn parent
  if level == 0 && data.live && data.management then {
    ui.box { w = ui.FILL, padx = 8 } {
      ui.rect { h = 8 }
      sharing.hashbuttons ()
    }
  }
  var n = 0
  var focus = -1
  for e in 0..data.nentries {
    if data.entries[e].parent == parent then {
      if level == depth - 1 && path[level] == e then focus = n
      n = n + 1
    }
  }
  if bringrow && focus >= 0 then {
    ui.reveal ()
    ui.rowto focus
    bringrow = false
  }
  var seen = -1
  var e = -1
  ui.list 1 { w = ui.FILL, h = ui.FILL, padx = 8, pady = 8 } n look.ROW ({ i =>
    while seen < i {
      e = e + 1
      if data.entries[e].parent == parent then seen = seen + 1
    }
    entryrow level e
  })
}

-- Entry e in the column of level: its kind's icon, its name and what
-- follows it dim, a dot when it has changes in the current thread, and the
-- chevron of a namespace. Black when selected, grey when on its path.
-- A press on it gives the browser the keys.
fn entryrow level int, e int = {
  let focused = level == depth - 1 && path[level] == e
  let onpath = level < depth - 1 && path[level] == e
  look.row (e + 1) 0 focused onpath { p =>
    use std.ui
    if p.held || p.clicked then ui.letgo ()
    if p.clicked then selectnode level e
    look.icon (look.kindicon data.entries[e].kind) (look.ink focused)
    ui.text data.entries[e].name (look.ink focused)
    ui.cut data.entries[e].sig (if focused then look.colors.accenttext else look.colors.quiet) ui.Start
    if data.threads[current].state == data.Open && data.changed current e then look.dot focused
    if isns e then look.icon ui.icons.ChevronRight (look.ink focused)
  }
}

-- ---- The thread's page ----

-- Thread t's name and summary, its source, what it came from and
-- whether it checks, then its changes and Merge and Discard, and the
-- cells that run it (an open thread with none says so, or that the
-- graph refused to say what they are, which is not the same); for main the threads that landed on it, how far
-- stable is behind and Promote to stable. With a gateway the source's
-- hash and its checks are not known yet, and whether stable is behind is
-- whether it differs from main.
fn threadpage t int = {
  use std.ui
  data.wantcells ()
  let th = data.threads[t]
  let sh = data.shown[t]
  let n = data.changecount t
  look.pane 8 {
    ui.text th.name look.colors.text
    ui.para (if th.state == data.Open && n == 0 then if data.live && data.diffs[t] == data.Refused then "This thread's changes could not be read." else "No changes yet." else th.summary) look.colors.text
    ui.box { w = ui.FILL } {
      if sh.source.len > 0 then look.kv "Source" (look.short sh.source) 63 look.colors.quiet
      if t == data.MAIN then look.kv "Stable" (stable ()) 63 look.colors.quiet else if th.state != data.Branch then look.kv "From" th.origin 63 look.colors.quiet
      if sh.checks.len > 0 then look.kv "Checks" sh.checks 63 look.colors.quiet
    }
  }
  ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
  look.pane 0 {
    if data.live && look.button 753 "Edit prelude..." false then editor.open (-1) "" t
    if t == data.MAIN && data.live && !data.management && data.preview then systemchoice false
    if t == data.MAIN then landed () else if th.state != data.Branch then changelist t n
    ui.rect { h = 16 }
    var k = 0
    for c in 0..data.ncells { if data.runs c t then k = k + 1 }
    look.title "Running" k
    for c in 0..data.ncells { if data.runs c t then runrow c false }
  }
}

-- In place of a thread's page while Concluded Threads is the deepest
-- selected.
fn concludedpage = {
  look.pane 8 {
    std.ui.text "Concluded Threads" look.colors.text
    std.ui.para "The threads that landed on main or were discarded, each with its conversation. Choose one in the column beside." look.colors.quiet
  }
}

-- Pin the commit at the tip of main before offering a target. A
-- subsequent edit or merge cannot redirect a click on This instance.
global selectedrevision buffer 64 byte

global proposed data.LoadState = data.Unasked
global choicebusy bool

fn revision result int, text str = {
  proposed = data.Refused
  if result == 0 && text.len == 65 && text[64] == 10 && look.ishex text[0..64] then {
    selectedrevision = look.words text[0..64]
    proposed = data.Unasked
  }
}

-- Keep the reviewed commit and the button available if this click
-- cannot enter the queue. Only a new click may submit the request.
fn requestchoice kind real.RequestKind = {
  choicebusy = !real.queue kind 0 "" selectedrevision ""
  proposed = if choicebusy then data.Unasked else data.Asked
  std.ui.again ()
}

fn systemchoice local bool = {
  use std.ui
  ui.rect { h = 8 }
  if selectedrevision.len == 0 && proposed != data.Asked then {
    if look.button 754 (if local then "Review System..." else "Use this system on…") false then requestchoice real.AskRevision
  }
  if selectedrevision.len > 0 then {
    ui.text "sys.garden.main at commit" look.colors.text
    ui.para selectedrevision look.colors.quiet
    if proposed == data.Unasked && look.button 755 (if local then "Request Review" else "This instance") true then requestchoice real.AskPropose
  }
  if proposed == data.Asked then ui.text (if selectedrevision.len == 0 then "Reading main..." else "Requesting review...") look.colors.quiet
  if choicebusy then ui.para "Home is busy. Try again." look.colors.quiet
  if proposed == data.Filled then ui.para "Requested local review. On the Pi, touch both bottom corners together or press F12. On Mac, use garden roots home." look.colors.quiet
  if proposed == data.Refused then ui.para (if selectedrevision.len == 0 then "Could not read a commit on main." else "Local review needs a confirmed installation.") look.colors.quiet
  if selectedrevision.len > 0 && proposed != data.Asked && look.button 756 (if proposed == data.Unasked then "Cancel" else "Close") false then {
    trim selectedrevision
    proposed = data.Unasked
    choicebusy = false
    ui.again ()
  }
  ui.rect { h = 8 }
}

-- main's log: each thread that landed, newest first, its date, and its
-- summary under it; then Promote to stable.
fn landed = {
  use std.ui
  let n = data.landed.len
  look.title "Landed" n
  for k in 0..n {
    let t = data.landed[n - 1 - k]
    if t < 0 || t >= data.threads.len then continue
    ui.box { row = true, w = ui.FILL, h = look.ROW, gap = look.GAP, across = ui.Center } {
      look.icon ui.icons.Things look.colors.text
      if look.link (t + 1) data.threads[t].name look.colors.text then pickthread t
      ui.cut data.shown[t].time look.colors.quiet ui.End
    }
    ui.box { row = true, w = ui.FILL, h = look.ROW, gap = look.GAP, across = ui.Center } {
      look.blank ()
      ui.cut data.threads[t].summary look.colors.quiet ui.Start
    }
  }
  ui.rect { h = 12 }
  if look.button 1000 "Promote to stable" true then {
    data.promote ()
    ui.again ()
  }
  if data.mergenote.len > 0 then ui.para data.mergenote look.colors.quiet
}

-- Thread t's changes, each a link to its node with the lines it added
-- and removed, or new; then Merge into main and Discard while it is open.
-- Merge lands what was committed to the thread's ref, and the changes
-- shown are its session's while that is open: so Merge is offered only
-- when the two are one (data.landable), and while the session holds
-- edits not committed the page says so in its place. A thread with a
-- ref or a session and no changes holds nothing main does not: what it
-- did, if anything, is on main, by a merge Home did not see land (one
-- made at a shell, or Home ended between the merge and the landing), or
-- it did nothing. The page says so and offers Mark as landed, which
-- asks the graph for the merge, of nothing, and lands the thread as a
-- Merge does: but only once no message of the person's waits there and
-- no agent is at work in it, since a thread just started is in the same
-- state from the moment its ref is branched until the agent's first
-- edit, and landed then it would strand the work that follows.
fn changelist t int, n int = {
  use std.ui
  data.wantcompared t
  look.title "Changes" n
  for c in 0..data.nchanges {
    if data.changes[c].thread == t then {
      ui.box { row = true, w = ui.FILL, h = look.ROW, gap = look.GAP, across = ui.Center } {
        look.icon (look.kindicon (data.changekind c)) look.colors.text
        if data.same data.changes[c].name data.ROOTNAME then ui.text data.ROOTNAME look.colors.text else if look.link (c + 1) (look.path data.changes[c].name) look.colors.text then gonode data.changes[c].name
        ui.cut (lines c) look.colors.quiet ui.End
      }
    }
  }
  ui.rect { h = 12 }
  let state = data.threads[t].state
  if state == data.Open && branch.holds t then ui.para "Finish the branch operation in the browser first." look.colors.quiet else if state == data.Open then {
    let lands = data.landable t
    let even = n == 0 && lands && (data.hasref[t] || data.hassession[t]) && data.waiting t == 0 && data.activity[t].len == 0
    ui.box { row = true, gap = look.GAP } {
      if n > 0 && lands && look.button 1000 "Merge into main" true then {
        data.merge t
        ui.again ()
      }
      if even && look.button 1002 "Mark as landed" false then {
        data.merge t
        ui.again ()
      }
      if look.button 1001 "Discard" false then {
        data.discard t
        ui.again ()
      }
    }
    if n > 0 && !lands then unmerged t
    if even then {
      ui.rect { h = 8 }
      ui.para "Nothing in this thread differs from main." look.colors.quiet
    }
  } else ui.text (if state == data.Landed then "Landed on main." else "Discarded.") look.colors.quiet
}

-- Under Discard, why thread t's page offers no Merge: its session holds
-- edits not committed, or whether it does could not be read; nothing
-- while that is being asked.
fn unmerged t int = {
  std.ui.rect { h = 8 }
  if data.compared[t] == data.Filled then std.ui.para "Uncommitted edits in this thread's session: Merge lands what is committed, so it waits until the agent commits them." look.colors.quiet else if data.compared[t] == data.Refused then std.ui.para "Whether this thread's session holds uncommitted edits could not be read." look.colors.quiet
}

-- What change c did to its node's lines: "+1 -1", or "new", or
-- "deleted"; from the graph, which does not count lines, "changed".
fn lines c int -> buffer 64 byte = {
  if data.changes[c].new then return look.words "new"
  if data.changes[c].gone then return look.words "deleted"
  if data.changes[c].added == 0 && data.changes[c].removed == 0 then return look.words "changed"
  var t = look.num "+" data.changes[c].added
  data.add (ref t) " -"
  let r = look.num "" data.changes[c].removed
  data.add (ref t) r
  t
}

-- How far stable is behind main: the sample's count of commits, or from
-- the graph whether the two differ.
fn stable -> buffer 64 byte = {
  if !data.live then return if data.shown[data.MAIN].behind == 0 then look.words "up to date" else look.num2 data.shown[data.MAIN].behind " commits behind"
  if data.diffs[data.STABLE] != data.Filled then return look.words ""
  if !data.hasref[data.STABLE] then return look.words "never promoted"
  if data.changecount data.STABLE > 0 then look.words "behind main" else look.words "up to date"
}

-- Cell c as a row of a Running list: its label and its machine, or with
-- bymachine its machine and what it follows. Pressed, it selects the cell.
fn runrow c int, bymachine bool = {
  let cell = data.cells[c]
  look.row (100000 + cell.id) 0 false false { p =>
    use std.ui
    if p.clicked then selectcell cell.id
    look.icon ui.icons.Circle look.colors.text
    ui.box { w = ui.fill 3 } {
      ui.cut (if bymachine then data.machines[cell.machine].name else cell.label) look.colors.text ui.Start
    }
    ui.box { w = ui.fill 2 } {
      ui.cut (if bymachine then cell.follows else data.machines[cell.machine].name) look.colors.quiet (if bymachine then ui.End else ui.Start)
    }
  }
}

-- ---- A node's page ----

-- Node e's page and its inspector, INSPECTW wide at its right, or under
-- it where the main area mw is narrower than 640.
fn nodeview e int, mw int = {
  use std.ui
  data.wantnode e
  if mw >= 640 then {
    ui.box { row = true, w = ui.FILL, h = ui.FILL } {
      ui.box { w = ui.FILL, h = ui.FILL, scroll = true } { nodepage e (mw - INSPECTW) }
      ui.rect { w = 1, h = ui.FILL, color = look.colors.rule }
      ui.box { w = INSPECTW - 1, h = ui.FILL, scroll = true } { inspector e }
    }
  } else {
    ui.box { w = ui.FILL, h = ui.FILL, scroll = true } {
      nodepage e mw
      ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
      inspector e
    }
  }
}

const INSPECTW int = 320

-- Node e, w wide: a band with its comment as prose and a rule under it,
-- when it has one; then a definition's text, the names in it links, or
-- a namespace's definitions, a line each. A comment that filled its
-- table's 512 bytes was cut there (sys.home.real): it is shown to its
-- last whole word, and three dots after it. A definition's text is a
-- kept block: its words are looked up among the node's references when
-- the text, the references, the width it wraps to or the count of
-- elements before it or reserved after it changed, which is what its lines and where they
-- stop (PAGESTOP) follow from, and not at each description between.
fn nodepage e int, w int = {
  use std.ui
  let stop = look.max 0 (PAGESTOP - frame.remaining ())
  let comment = if !isns e && data.nodecomment.len > 0 then data.nodecomment else data.entries[e].comment
  if comment.len > 0 then {
    ui.box { w = ui.FILL, padx = PADX, pady = 16, gap = 8 } {
      if comment.len < 512 then prose comment else {
        var n = comment.len
        while n > 0 && comment[n - 1] != 32 && comment[n - 1] != 10 { n = n - 1 }
        var shown = buffer 520 byte
        for c in comment[0..n] { push shown c }
        for c in "..." { push shown c }
        prose shown
      }
    }
    ui.rect { w = ui.FILL, h = 1, color = look.colors.rule }
  }
  ui.box { w = ui.FILL, padx = PADX, pady = 16 } {
    if isns e then {
      var more = 0
      for d in 0..data.nentries {
        if data.entries[d].parent == e && ui.count >= stop then more = more + 1
        if data.entries[d].parent == e && ui.count < stop then {
          look.row (d + 1) 0 false false { p =>
            if p.clicked then selectnode depth d
            look.icon (look.kindicon data.entries[d].kind) look.colors.text
            ui.text data.entries[d].name look.colors.text
            ui.cut data.entries[d].sig look.colors.quiet ui.Start
          }
        }
      }
      if more > 0 then ui.text (look.num2 more " more, not shown") look.colors.quiet
    } else {
      let width = look.max 1 (w - 2 * PADX)
      real.fitto (columnsof width)
      let full = data.fullname e
      let version = ui.mix (ui.mix (u64 data.nodeserial) (u64 data.nodetext.len)) (ui.mix (ui.mix (u64 data.nrefs) (u64 width)) (u64 ui.count))
      ui.memo 1 (ui.mix (ui.mix version (u64 stop)) (ui.mix look.colors.text look.colors.quiet)) { w = ui.FILL } {
        code data.nodetext width (space full) stop
      }
    }
  }
}

-- A comment as paragraphs: its lines were joined, and an empty line of
-- it is a newline between two (sys.home.real, commentline).
fn prose s str = {
  var a = 0
  while a < s.len {
    var b = a
    while b < s.len && s[b] != 10 { b = b + 1 }
    if b > a then std.ui.paraheight s[a..b] look.colors.prose LINEHEIGHT
    a = b + 1
  }
}

const LINEHEIGHT int = 16

-- At the page's right, or under it, node e's identity and edges: its
-- source hash and a function's program hash, what it refers to and what
-- refers to it, and for a program and its main the cells that run it
-- and Run. From the gateway a hash shows once it is known, and a
-- namespace has none and no edges.
global committed data.LoadState = data.Unasked

global shareable bool = false

-- Source checks whether the selected function is a program before publishing it.
fn inspector e int = {
  use std.ui
  let entry = data.entries[e]
  let isfn = entry.kind == data.Function && entry.program.len > 0
  if data.live then {
    var name = buffer 592 byte
    let count = if isns e then depth else depth - 1
    for i in 0..count {
      if i > 0 then push name 46
      for b in data.entries[path[i]].name { push name b }
    }
    ui.box { padx = 8, pady = 8 } {
      if look.button 753 (if data.same name "sys.runtime" then "Edit runtime..." else "Edit namespace...") false then editor.open (-1) name current
    }
  }
  if entry.source.len > 0 || isfn then {
    ui.box { w = ui.FILL, padx = 16, pady = 16 } {
      if data.live && look.ishex entry.source then {
        look.kv "Source" (look.short (look.sourcehash entry.source)) 72 look.colors.text
      } else if entry.source.len > 0 then look.kv "Source" (look.short entry.source) 72 look.colors.text
      let work = data.hassession[current] && data.same data.listedat (data.sessionname current)
      let function = data.live && entry.kind == data.Function && look.ishex entry.source
      if function && work && committed == data.Unasked && real.offer real.AskCommitted data.mainrequest (data.fullname e) (data.refname current) "" then committed = data.Asked
      if function && (!work || committed == data.Filled && shareable) then {
        ui.box { row = true, gap = look.GAP } {
          if !sharing.receiving () && look.button 7100 "Share" false then sharing.publish entry.source (data.fullname e)
          if clip.available && look.button 7101 "Copy Hash" false then {
            let _ = clip.publish (look.sourcehash entry.source)
          }
        }
      }
      if isfn then look.kv "Program" (look.short entry.program) 72 look.colors.text
    }
  }
  ui.box { w = ui.FILL, padx = 8, pady = 8, gap = 12 } {
    if !isns e then edgelist e data.RefersTo "Refers to"
    if !data.live || !isns e then edgelist e data.ReferredBy "Referred to by"
    if programof e >= 0 then running e
  }
}

-- Each request owns its place in the gateway queue. Only the selected
-- program at this revision shows a pending start.
fn running e int = {
  use std.ui
  data.wantcells ()
  var full = data.fullname (programof e)
  data.add128 (ref full) ".main"
  var pending = false
  for i in 0..real.nasks {
    let a = real.asks[i]
    if a.kind == real.AskRun && data.same a.name full && data.same a.where data.listedat then pending = true
  }
  var n = 0
  for c in 0..data.ncells { if data.same data.cells[c].program full then n = n + 1 }
  ui.box { w = ui.FILL } {
    heading "Running" n
    for c in 0..data.ncells {
      if data.same data.cells[c].program full then {
        ui.box { row = true, w = ui.FILL, gap = look.GAP, across = ui.Center } {
          ui.box { w = ui.FILL } { runrow c true }
          if data.management && look.button (72000 + data.cells[c].id) "Stop" false then {
            data.stop data.cells[c].id
            ui.again ()
          }
        }
      }
    }
    if data.management then ui.box { w = ui.FILL, padx = 8, pady = 8, gap = 4 } {
      if pending then ui.text "Building..." look.colors.quiet else if look.button 7001 "Run" true then {
        if !data.live then data.runerror full data.listedat "Source is offline." else if full.len >= 128 || full.len + 1 + data.listedat.len >= 191 then data.runerror full data.listedat "The program and branch name are too long." else if !real.queue real.AskRun 0 full data.listedat "" then data.runerror full data.listedat "Home is busy. Try again."
        ui.again ()
      }
      if !pending && data.same data.runprogram full && data.same data.runwhere data.listedat && data.runtext.len > 0 then ui.para data.runtext look.colors.quiet
    }
  }
}

-- A section's title and its count, in line with the rows' content.
fn heading s str, n int = std.ui.box { padx = 8 } { look.title s n }

-- The program entry e is or is the main of: a namespace with a main, or -1.
fn programof e int -> int = {
  if data.entries[e].kind == data.Program then return e
  let up = data.entries[e].parent
  if data.entries[e].kind == data.Function && data.same data.entries[e].name "main" && up >= 0 && data.entries[up].kind == data.Program then return up
  -1
}

-- look.pane's padding at either side.
const PADX int = 16

-- The columns of code width units hold, for lang to lay a definition
-- out at (real.fitto): as many as of an average letter, whose width is
-- measured once.
global letterw int

fn columnsof width int -> int = {
  if letterw == 0 then letterw = std.ui.wide "abcdefghijklmnopqrstuvwxyz"
  look.max 1 (width * 26 / letterw)
}

-- A definition's text, a line at a time width wide, each name that one
-- of the node's Refers to names a link to it; at most LINES of them and
-- while the page has room (PAGESTOP), then how many more there are.
fn code text str, width int, home str, stop int = {
  var limit = stop
  var uses = arr LINES str
  var count = 0
  var s = 0
  var line = 0
  var shown = 0
  while s < text.len {
    var e = s
    while e < text.len && text[e] != 10 { e = e + 1 }
    if line < LINES && std.ui.count < limit then {
      let row = text[s..e]
      let lead = indent row
      count = usescope uses count row lead
      let complete, next = codeline row (line * 1000) width lead uses[0..count] home limit
      limit = next
      if complete then shown = shown + 1
    }
    line = line + 1
    s = e + 1
  }
  if line > shown then std.ui.text (look.num2 (line - shown) (if line == shown + 1 then " line not shown in full" else " lines not shown in full")) look.colors.quiet
}

const LINES int = 200

-- How far a line's rows after its first are indented past the line's
-- own indent, in units.
const HANG int = 24

-- A line of text in rows at most width wide, shaped and wrapped as the
-- kit wraps a paragraph (std.ui.latin.wrap), each row after the first
-- indented HANG past the line's own indent by a box, its leading spaces
-- dropped. lang laid the text out for this width already (real.fitto),
-- so a line that fits is one row, and only what lang cannot break, a
-- long string or name, a call's arguments, comes here longer.
-- The element already accounts for one packet. Font switches and
-- long runs spend additional scene nodes across the entire page.
fn codeline s str, base int, width int, lead int, uses view str, home str, budget int -> bool, int = {
  use std.ui std.ui.latin
  var run = latin.shaperun s (latin.medium ())
  let marks = latin.breakmap run.source
  let n = run.glyphs.len
  let hang = look.min (latin.across (std.text.caretx (ref run) lead) + HANG) (width / 2)
  var limit = budget
  var g = 0
  loop {
    if ui.count >= limit then return false, limit
    let room = if g == 0 then width else width - hang
    let stop, next = latin.wrap (ref run) marks g room
    limit = limit - look.max 0 (panel.packets (ref run) g stop - 1)
    if ui.count >= limit then return false, limit
    let a = if g < n then run.glyphs[g].cluster else s.len
    let b = if stop < n then run.glyphs[stop].cluster else s.len
    var complete = false
    ui.box { row = true, h = LINEHEIGHT, across = ui.Center } {
      if g > 0 then ui.rect { w = hang }
      complete = codepiece s a b base uses home limit
    }
    if !complete then return false, limit
    g = next
    while g < n && s[run.glyphs[g].cluster] == 32 { g = g + 1 }
    if g >= n then return true, limit
  }
}

-- The bytes a to b of line s as runs of plain text and links, the links
-- keyed from base by their place in the line. A name is looked up whole
-- when the row breaks inside it. Nothing in a string is a link.
fn codepiece s str, a int, b int, base int, uses view str, home str, limit int -> bool = {
  var quoted = false
  var i = 0
  while i < a {
    if s[i] == 34 then quoted = !quoted else if quoted && s[i] == 92 then i = i + 1
    i = i + 1
  }
  var plain = a
  while i < b {
    let c = s[i]
    if c == 34 then {
      quoted = !quoted
      i = i + 1
    } else if quoted && c == 92 then i = i + 2 else if !quoted && (letter c || c == 64 || c == 96) then {
      var w = i
      while w > 0 && inword s (w - 1) { w = w - 1 }
      var e = i
      while e < s.len && inword s e { e = e + 1 }
      let r = linked s[w..e] uses home
      let end = look.min e b
      if r >= 0 then {
        if std.ui.count >= limit then return false
        if i > plain then std.ui.text s[plain..i] look.colors.text
        if look.link (base + i) s[i..end] look.colors.text then gonode data.refs[r].name
        plain = end
      }
      i = end
    } else i = i + 1
  }
  if b > plain then std.ui.text s[plain..b] look.colors.text
  true
}

-- Whether the byte at k of s is part of a name as written: a letter, a
-- digit, or the one dot that joins two parts of a qualified name. A dot
-- beside another is a range's or a slice's "..", which ends the name
-- before it and begins none: in "0..ncells" the name is ncells.
fn inword s str, k int -> bool = {
  let c = s[k]
  if c != 46 then return letter c || digitish c || c == 64 || c == 96
  !(k > 0 && s[k - 1] == 46) && !(k + 1 < s.len && s[k + 1] == 46)
}

fn letter c byte -> bool = c >= 97 && c <= 122 || c >= 65 && c <= 90 || c == 95
fn digitish c byte -> bool = c >= 48 && c <= 57

fn indent line str -> int = {
  var n = 0
  while n < line.len && line[n] == 32 { n = n + 1 }
  n
}

-- Show writes each use on its own line. Leaving its indentation leaves
-- the block. At most one directive line enters per displayed line.
fn usescope uses view str, count int, line str, lead int -> int = {
  var n = count
  while n > 0 && indent uses[n - 1] > lead { n = n - 1 }
  if real.starts line[lead..line.len] "use " then {
    uses[n] = line
    n = n + 1
  }
  n
}

fn usepath uses view str, head str -> str = {
  for line in uses {
    var i = indent line + 4
    while i < line.len {
      let e = real.wordend line i
      let path = line[i..e]
      let start = if path[0] == 64 then 1 else 0
      if data.same (last path[start..path.len]) head then return path
      i = e + 1
    }
  }
  ""
}

-- Copy a part of an editable path into Home's logical lookup name.
fn namepart name ref buffer 128 byte, part str -> bool = {
  for c in part {
    if c != 96 && c != 64 then {
      if name.len == 128 then return false
      push name c
    }
  }
  true
}

-- The outgoing edge named at this occurrence. A projected alias expands
-- in its block, and a relative directive starts in the nearest enclosing
-- namespace that contains its path. Other short names need a unique suffix.
fn linked word str, uses view str, home str -> int = {
  if word.len == 0 || word[0] == 46 then return -1
  var dot = 0
  while dot < word.len && word[dot] != 46 { dot = dot + 1 }
  let path = if dot < word.len && word[0] != 64 then usepath uses word[0..dot] else ""
  let head = if path.len > 0 then path else word[0..dot]
  let absolute = head.len > 0 && head[0] == 64
  var name = buffer 128 byte
  if !namepart (ref name) head || !namepart (ref name) word[dot..word.len] then return -1
  var found = -1
  var best = -1
  for r in 0..data.nrefs {
    let full = data.refs[r].name
    if data.refs[r].dir == data.RefersTo && endsat full name then {
      let prefix = full.len - name.len
      if absolute && prefix > 0 then continue
      if path.len > 0 && prefix > 0 then {
        let parent = full[0..prefix - 1]
        if !data.same home parent && !(home.len > parent.len && home[parent.len] == 46 && real.starts home parent) then continue
      }
      let rank = if path.len > 0 then prefix else 0
      if rank > best then {
        best = rank
        found = r
      } else if rank == best && found >= 0 && !data.same data.refs[found].name full then found = -1
    }
  }
  found
}

-- Whether full name full is word, or ends in it after a dot.
fn endsat full str, word str -> bool = {
  if full.len < word.len || !data.same full[full.len - word.len..full.len] word then return false
  full.len == word.len || full[full.len - word.len - 1] == 46
}

-- A full name's last part.
fn last full str -> str = {
  var i = full.len
  while i > 0 && full[i - 1] != 46 { i = i - 1 }
  full[i..full.len]
}

-- A full name's namespace, all but its last part.
fn space full str -> str = {
  var i = full.len
  while i > 0 && full[i - 1] != 46 { i = i - 1 }
  full[0..look.max 0 (i - 1)]
}

-- The edges of node e in direction dir under a title: each the other
-- end's kind and name, and its namespace in grey when that is not e's,
-- at most WHEREW wide, the name taking the rest; each cut with "..."
-- where it is longer. Pressed, a row goes to that node.
fn edgelist e int, dir data.Direction, title str = {
  use std.ui
  var n = 0
  for r in 0..data.nrefs { if data.refs[r].dir == dir then n = n + 1 }
  ui.box { w = ui.FILL } {
    heading title n
    let home = data.fullname (if data.entries[e].parent >= 0 then data.entries[e].parent else e)
    for r in 0..data.nrefs {
      if data.refs[r].dir == dir then {
        look.row (int (u32 dir) * 100 + r + 1) 0 false false { p =>
          if p.clicked then gonode data.refs[r].name
          look.icon (look.kindicon data.refs[r].kind) look.colors.text
          let ns = space data.refs[r].name
          ui.cut (last data.refs[r].name) look.colors.text ui.Start
          if !data.same ns home then {
            let where = look.path ns
            ui.box { maxw = WHEREW } { ui.cut where look.colors.quiet ui.End }
          }
        }
      }
    }
  }
}

const WHEREW int = 84

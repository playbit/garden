-- sys.home.sidebar: the sidebar (docs/home.md 2), white on the chrome:
-- Source, which opens into main, stable and the threads, Data, and
-- Instances, each machine of this Garden and the tree of its cells.

fn view w int = {
  data.wantcells ()
  for t in 0..data.threads.len { if data.threads[t].state == data.Open then data.wantchanges t }
  std.ui.open std.ui.Box { w = w, h = std.ui.FILL, padx = 4 }
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, scroll = true }
  sourcerow ()
  if !isclosed SOURCEROW then threads ()
  branch 2 0 DATAROW std.ui.icons.Folder "Data" PageData
  branch 3 0 INSTANCESROW std.ui.icons.Folder "Instances" PageInstances
  if !isclosed INSTANCESROW then for m in 0..data.nmachines { machine m }
  std.ui.close ()
  std.ui.close ()
}

-- A pressable row keyed k on the chrome, 24 high, its content indented a
-- level a step: open, the caller closes it. SELCHROME when focused.
fn row k int, level int, focused bool -> std.ui.Press = {
  let p = std.ui.press k std.ui.Box { row = true, w = std.ui.FILL, h = look.ROW, padx = 4, gap = look.GAP, across = std.ui.Center }
  if level > 0 then std.ui.box std.ui.Box { w = level * look.INDENT - look.GAP }
  if focused then std.ui.paint look.SELCHROME
  p
}

-- Source, and the dot at its right end when an open thread has changes.
-- While the main area shows Source or a node, the selected row is
-- Source's while it is closed, and while it is open the row under it of
-- the current thread (threads). Pressed, the graph is asked for again
-- from its root, and the thread's changes with it, and the current
-- thread's page shown.
fn sourcerow = {
  let p = row 1 0 (insource () && isclosed SOURCEROW)
  if p.clicked then {
    let w = data.readat current
    data.sourceagain w
    data.rediff current
    choose PageSource
  }
  chevron SOURCEROW
  std.ui.icon std.ui.icons.BookOpen true
  std.ui.text "Source" look.ONCHROME
  std.ui.box std.ui.Box { w = std.ui.FILL }
  var changes = false
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Open && data.changecount t > 0 then changes = true
  }
  if changes then look.dot true
  std.ui.close ()
}

-- Whether the main area shows Source or a node.
fn insource -> bool = selected == PageSource || selected == PageNode

-- Under Source while it is open: main and stable, the open threads, and
-- Concluded Threads with their count when there are any. A press on a
-- thread makes it current and shows its page; on Concluded Threads, the
-- browser's first column with that row selected. The current thread's
-- row is the selected one while the main area shows Source or a node,
-- and Concluded Threads' when the current thread is a concluded one or
-- that row is itself selected in the browser.
fn threads = {
  for t in 0..data.threads.len { if data.threads[t].state == data.Branch then threadrow t }
  for t in 0..data.threads.len { if data.threads[t].state == data.Open then threadrow t }
  let n = source.nconcluded ()
  if n == 0 then return
  let p = row 4 1 (insource () && concluded)
  if p.clicked then pickconcluded ()
  look.blank ()
  std.ui.icon std.ui.icons.Checkmark true
  std.ui.text "Concluded Threads" look.ONCHROME
  std.ui.cut (look.num "" n) look.DIMCHROME std.ui.End
  std.ui.close ()
}

fn threadrow t int = {
  let th = data.threads[t]
  let p = row (1000 + t) 1 (insource () && !concluded && t == current)
  if p.clicked then {
    pickthread t
    choose PageSource
  }
  look.blank ()
  std.ui.icon (if th.state == data.Branch then std.ui.icons.Branch else std.ui.icons.Things) true
  std.ui.cut th.name look.ONCHROME std.ui.Start
  if th.state == data.Open && data.changecount t > 0 then look.dot true
  std.ui.close ()
}

-- A row with a chevron that opens and closes it: Data, Instances.
-- Instances pressed asks for the cells again.
fn branch k int, level int, shut int, icon std.ui.icons.Icon, label str, kind Page = {
  let p = row k level (selected == kind)
  if p.clicked then {
    if kind == PageInstances then data.cellsagain ()
    choose kind
  }
  chevron shut
  std.ui.icon icon true
  std.ui.text label look.ONCHROME
  std.ui.close ()
}

-- The chevron of row key shut: pressed, it opens or closes the row.
fn chevron shut int = {
  let p = std.ui.press 1 std.ui.Box { w = look.ICON, h = look.ICON }
  if p.clicked then toggle shut
  std.ui.icon (if isclosed shut then std.ui.icons.ChevronRight else std.ui.icons.ChevronDown) true
  std.ui.close ()
}

-- A machine's row, the power icon at its right end on this one's, and
-- its cells under it while it is open.
fn machine m int = {
  let p = row (10 + m) 1 (selected == PageMachine && selmachine == m)
  if p.clicked then selectmachine m
  chevron (machinerow m)
  std.ui.icon std.ui.icons.Volume true
  std.ui.cut data.machines[m].name look.ONCHROME std.ui.Start
  if data.machines[m].here then std.ui.icon std.ui.icons.PowerOff true
  std.ui.close ()
  if !isclosed (machinerow m) then cells m
}

-- Machine m's cells as a tree, each under the cell that started it, in
-- the table's order (from the gateway, which gives no parent, one level): a walk with a stack of the rows still to draw, each
-- an index of data.cells and its level.
fn cells m int = {
  var stack = arr 64 int
  var levels = arr 64 int
  var n = 0
  var i = data.ncells - 1
  while i >= 0 {
    if data.cells[i].machine == m && data.cells[i].parent == data.NOPARENT && n < 64 then {
      stack[n] = i
      levels[n] = 2
      n = n + 1
    }
    i = i - 1
  }
  while n > 0 {
    n = n - 1
    let c = stack[n]
    let level = levels[n]
    let kids = cellrow c level
    if kids && !isclosed data.cells[c].id then {
      var j = data.ncells - 1
      while j >= 0 {
        if data.cells[j].parent == data.cells[c].id && n < 64 then {
          stack[n] = j
          levels[n] = level + 1
          n = n + 1
        }
        j = j - 1
      }
    }
  }
}

-- Cell c's row at level: a chevron when cells are under it, the display
-- icon, filled on the holder, or the circle, filled while the cell is
-- paused, and at the right, dim, what it follows when that is not main.
-- True when cells are under it.
fn cellrow c int, level int -> bool = {
  let id = data.cells[c].id
  var kids = false
  for j in 0..data.ncells { if data.cells[j].parent == id then kids = true }
  let p = row (100000 + id) level (selected == PageCell && selcell == id)
  if p.clicked then selectcell id
  if kids then chevron id else look.blank ()
  let screen = data.cells[c].screen
  std.ui.icon (if screen == data.HoldsScreen then std.ui.icons.DisplayFilled else if screen == data.ScreenClient then std.ui.icons.Display else if data.cells[c].state == data.Paused then std.ui.icons.CircleFilled else std.ui.icons.Circle) true
  std.ui.text data.cells[c].label look.ONCHROME
  let follows = data.cells[c].follows
  std.ui.cut (if data.same follows "main" then "" else follows) look.DIMCHROME std.ui.End
  std.ui.close ()
  kids
}

-- sys.home.sidebar: the sidebar (docs/home.md 2), on the left:
-- Source, which opens into main, stable and the threads, Data, and
-- Instances, each machine of this Garden and the tree of its cells.

fn view w int = {
  use std.ui
  for t in 0..data.threads.len { if data.threads[t].state == data.Open then data.wantchanges t }
  ui.box { w = w, h = ui.FILL, padx = 4 } {
    ui.box { w = ui.FILL, h = ui.FILL, scroll = true } {
      drawings ()
      sourcerow ()
      if !isclosed SOURCEROW then threads ()
      branch 2 0 DATAROW ui.icons.Folder "Data" PageData
      branch 3 0 INSTANCESROW ui.icons.Folder "Instances" PageInstances
      if !isclosed INSTANCESROW then for m in 0..data.nmachines { machine m }
    }
  }
}

-- The Window menu also opens Drawings.
fn drawings = {
  if files.available () then row 9 0 false { p =>
    look.icon std.ui.icons.PencilLine look.colors.text
    std.ui.text "Drawings" look.colors.text
    if p.clicked then { frame.open frame.FILES }
  }
}

-- A pressable row keyed k on the chrome, 24 high, its content indented a
-- level a step and then what the block describes, which is given what
-- happened to the row. Filled as selected when focused.
fn row k int, level int, focused bool, body (fn std.ui.Press) -> std.ui.Press = {
  use std.ui
  ui.press k { row = true, w = ui.FILL, h = look.ROW, padx = 4, gap = look.GAP, across = ui.Center, radius = look.ROUND, hover = look.colors.hover } { p =>
    if level > 0 then ui.rect { w = level * look.INDENT - look.GAP }
    if focused then ui.paint look.colors.selected
    body p
  }
}

-- Source, and the dot at its right end when an open thread has changes.
-- While the main area shows Source or a node, the selected row is
-- Source's while it is closed, and while it is open the row under it of
-- the current thread (threads). Pressed, the graph is asked for again
-- from its root, and the thread's changes with it, and the current
-- thread's page shown.
fn sourcerow = {
  row 1 0 (insource () && isclosed SOURCEROW) { p =>
    use std.ui
    if p.clicked then {
      let w = data.readat current
      data.sourceagain w
      data.rediff current
      choose PageSource
    }
    chevron SOURCEROW
    look.icon ui.icons.BookOpen look.colors.text
    ui.text "Source" look.colors.text
    ui.rect { w = ui.FILL }
    var changes = false
    for t in 0..data.threads.len {
      if data.threads[t].state == data.Open && data.changecount t > 0 then changes = true
    }
    if changes then look.dot false
  }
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
  row 4 1 (insource () && concluded) { p =>
    use std.ui
    if p.clicked then pickconcluded ()
    look.blank ()
    look.icon ui.icons.Checkmark look.colors.text
    ui.text "Concluded Threads" look.colors.text
    ui.cut (look.num "" n) look.colors.quiet ui.End
  }
}

fn threadrow t int = {
  let th = data.threads[t]
  row (1000 + t) 1 (insource () && !concluded && t == current) { p =>
    use std.ui
    if p.clicked then {
      pickthread t
      choose PageSource
    }
    look.blank ()
    look.icon (if th.state == data.Branch then ui.icons.Branch else ui.icons.Things) look.colors.text
    ui.cut th.name look.colors.text ui.Start
    if th.state == data.Open && data.changecount t > 0 then look.dot false
  }
}

-- A row with a chevron that opens and closes it: Data, Instances.
-- Instances pressed asks for the cells again.
fn branch k int, level int, shut int, icon std.ui.icons.Icon, label str, kind Page = {
  row k level (selected == kind) { p =>
    if p.clicked then {
      if kind == PageInstances then data.cellsagain ()
      choose kind
    }
    chevron shut
    look.icon icon look.colors.text
    std.ui.text label look.colors.text
  }
}

-- The chevron of row key shut: pressed, it opens or closes the row.
fn chevron shut int = {
  std.ui.press 1 { w = look.ICON, h = look.ICON } { p =>
    if p.clicked then toggle shut
    look.icon (if isclosed shut then std.ui.icons.ChevronRight else std.ui.icons.ChevronDown) look.colors.text
  }
}

-- A machine's row, the power icon at its right end on this one's, and
-- its cells under it while it is open.
fn machine m int = {
  row (machinekey m) 1 (selected == PageMachine && selmachine == m) { p =>
    use std.ui
    if p.clicked then selectmachine m
    if data.live && m != 0 then look.blank () else chevron (machinerow m)
    look.icon ui.icons.Volume look.colors.text
    ui.cut data.machines[m].name look.colors.text ui.Start
    if data.machines[m].here then look.icon ui.icons.PowerOff look.colors.text
  }
  if (!data.live || m == 0) && !isclosed (machinerow m) then cells m
}

-- Machine m's cells as a tree, each under the cell that started it, in
-- the table's order (from the gateway, which gives no parent, one level): a walk with a stack of the rows still to draw, each
-- an index of data.cells and its level.
fn cells m int = {
  data.wantcells ()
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
  row (100000 + id) level (selected == PageCell && selcell == id && selinc == data.cells[c].incarnation) { p =>
    use std.ui
    if p.clicked then selectcell id
    if kids then chevron id else look.blank ()
    let screen = data.cells[c].screen
    look.icon (if screen == data.HoldsScreen then ui.icons.DisplayFilled else if screen == data.ScreenClient then ui.icons.Display else if data.cells[c].state == data.Paused then ui.icons.CircleFilled else ui.icons.Circle) look.colors.text
    ui.text data.cells[c].label look.colors.text
    let follows = data.cells[c].follows
    ui.cut (if data.same follows "main" then "" else follows) look.colors.quiet ui.End
  }
  kids
}

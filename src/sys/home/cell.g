-- sys.home.cell: the main area while a cell is selected (docs/home.md
-- 2): at its left the cell's picture, as wide as the main area leaves,
-- and at its right edge the inspector card: its toolbar, the cell's
-- state and Show Source, Pause, Resume and Terminate; its id and its
-- label; and its capabilities.

-- The card's width, and the ground between it and the picture; the card
-- the whole main area mw where that has no room for both, the picture
-- then left out. The page of a cell a Terminate or a Stop ended goes back
-- to the place before it once its row is gone, or to Instances.
const CARDW int = 362

const SPACE int = 8

fn view id int, mw int = {
  use std.ui
  data.wantcell id
  let c = data.cellindex id
  if c < 0 && data.ended == id then {
    data.ended = -1
    if placeat > 0 then {
      placeat = placeat - 1
      visit places[placeat]
    } else choose PageInstances
  }
  ui.box ui.Box { row = true, w = ui.FILL, h = ui.FILL } {
    if mw > CARDW + SPACE then {
      picture c
      ui.rect ui.Box { w = SPACE }
    } else ui.rect ui.Box { w = ui.FILL }
    ui.box ui.Box { w = look.min CARDW mw, h = ui.FILL, scroll = true, color = look.WHITE, radius = look.CARDROUND } {
      if c < 0 then gone id else card c
    }
  }
}

-- The picture of cell c, at the size the card leaves: a client's, which
-- the compositor draws in the box and gives the pointer over it, in grey
-- at half its opacity while the cell is paused; on the sample, whose
-- cells are none of the system's, a stand-in for it. A cell that is no
-- client, a white card that says so; this Home, whose picture is the
-- window, the same with its words; a cell gone, the white card alone.
fn picture c int = {
  use std.ui
  if c < 0 then {
    ui.rect ui.Box { w = ui.FILL, h = ui.FILL, color = look.WHITE, radius = look.CARDROUND }
    return
  }
  let cell = data.cells[c]
  let paused = cell.state == data.Paused
  if cell.home then placeholder "Garden Home: its picture is this window." else if !cell.client then placeholder "No display output" else if data.live then {
    ui.show (u32 cell.id) paused ui.Box { w = ui.FILL, h = ui.FILL, radius = look.CARDROUND }
    if !paused then showing = cell.id
  } else {
    ui.box ui.Box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, color = (if paused then STANDINPAUSED else STANDIN), radius = look.CARDROUND } {
      var t = look.words "The picture of "
      data.add (ref t) cell.label
      ui.text t (if paused then look.GREY else look.WHITE)
    }
  }
}

-- A white card in the picture's place with s centred in it, dim.
fn placeholder s str = {
  use std.ui
  ui.box ui.Box { w = ui.FILL, h = ui.FILL, along = ui.Center, across = ui.Center, color = look.WHITE, radius = look.CARDROUND } {
    ui.text s look.GREY
  }
}

-- The sample's stand-in for a client's picture, and for a paused one's.
const STANDIN u64 = 0x3C0031F02E912AFB

const STANDINPAUSED u64 = 0x3C00341134113411

-- The cell whose picture, not dimmed, this description shows, -1 for
-- none: sys.home, keys, reads it.
global showing int = -1

-- The card of a cell that is no row: it ended, or was stopped.
fn gone id int = {
  std.ui.rect std.ui.Box { h = 24 }
  let t = look.num2 id " is not running."
  var line = look.words "Cell "
  data.add (ref line) t
  look.note line
}

-- Cell c's card: its toolbar and a rule; what refused the last action on
-- it; its id and label; a rule, its capabilities.
fn card c int = {
  use std.ui
  let cell = data.cells[c]
  toolbar c
  divider ()
  if data.noted == cell.id && data.cellnote.len > 0 then {
    ui.box ui.Box { w = ui.FILL, padx = 16, pady = 8 } { ui.para data.cellnote look.GREY }
    divider ()
  }
  ui.box ui.Box { w = ui.FILL, padx = 16, pady = 12 } {
    look.kv "CID" (look.num "" cell.id) KEYW look.GREY
    look.kv "Source" cell.label KEYW look.GREY
  }
  divider ()
  capabilities ()
}

-- ---- The toolbar ----

-- Cell c's toolbar, 40 high: at its left the cell's state, Running, or
-- Paused on yellow, or Pausing..., Resuming... or Terminating... while
-- that is asked; at its right the buttons, for a running cell Show Source
-- and Pause, for a paused one Terminate, Show Source and Resume, for a
-- role of the root Show Source alone, and Show Source only for a cell
-- whose program is known; between them, dim, the name of the button the
-- pointer is over. The design puts that name in a chip under the button,
-- over the card, which the kit, laying boxes out in flow, does not draw;
-- and Terminate in Pause's place while ALT is held, which the kit cannot
-- tell, since it hands a program no key's release: a running cell is
-- ended by pausing it first. A press while a request on the cell is out
-- does nothing.
fn toolbar c int = {
  use std.ui
  let cell = data.cells[c]
  let paused = cell.state == data.Paused
  let busy = data.acting == cell.id
  var over = 0
  ui.box ui.Box { row = true, w = ui.FILL, h = 40, padx = 4, across = ui.Center } {
    ui.rect ui.Box { w = 4 }
    ui.box ui.Box { row = true, h = 26, padx = 8, across = ui.Center, color = (if paused && !busy then PAUSEDGROUND else 0) } {
      ui.text (state cell.state busy) look.BLACK
    }
    ui.box ui.Box { w = ui.FILL, padx = 8 } { ui.cut (tipname tip) look.GREY ui.End }
    if paused && !cell.role && tool 3 ui.icons.Stop (ref over) && !busy then data.stop cell.id
    if cell.program.len > 0 && tool 1 ui.icons.BookOpen (ref over) then showsource c
    if !cell.role && cell.state != data.Stopped then {
      if paused then {
        if tool 4 ui.icons.Play (ref over) && !busy then data.resume cell.id
      } else if tool 2 ui.icons.Pause (ref over) && !busy then data.pause cell.id
    }
  }
  if over != tip then {
    tip = over
    ui.again ()
  }
}

-- The ground of the state Paused.
const PAUSEDGROUND u64 = 0x3C00306E38643B56

-- The state's words: what is asked while busy, else the table's.
fn state s data.CellState, busy bool -> str = {
  if busy then return if data.action == data.Pausing then "Pausing..." else if data.action == data.Resuming then "Resuming..." else "Terminating..."
  if s == data.Paused then "Paused" else if s == data.Stopped then "Stopped" else "Running"
}

-- The button the pointer was over at the last description, by its key,
-- 0 for none, and its name.
global tip int = 0

fn tipname k int -> str = if k == 1 then "Show Source" else if k == 2 then "Pause" else if k == 3 then "Terminate" else if k == 4 then "Resume" else ""

-- An icon button keyed k, 32 by 32, the icon centred, grey while the
-- pointer is over it, which sets over to k: it watches the pointer, for
-- the name the card shows of the button it is on. True when clicked.
fn tool k int, icon std.ui.icons.Icon, over ref int -> bool = {
  use std.ui
  let p = ui.press k ui.Box { w = 32, h = 32, along = ui.Center, across = ui.Center, watch = true } { q =>
    if q.hovered then {
      ui.paint look.PATH
      over = k
    }
    ui.icon icon false
  }
  p.clicked
}

-- Where a value starts on a line of the card.
const KEYW int = 76

fn divider = std.ui.rect std.ui.Box { w = std.ui.FILL, h = 1, color = look.RULE }

-- The node of cell c's program selected, at the thread its label's where
-- is when it is one: main, stable, a thread by its name, its ref or its
-- session.
fn showsource c int = {
  let cell = data.cells[c]
  let w = cell.follows
  for t in 0..data.threads.len {
    let named = data.same data.threads[t].name w || data.same (data.refname t) w || data.same (data.sessionname t) w
    if w.len > 0 && named then {
      if t != current then pickthread t
      break
    }
  }
  gonode cell.program
}

-- The capabilities, a row each: the handle, the kind and the rights.
fn capabilities = {
  use std.ui
  ui.box ui.Box { w = ui.FILL, padx = 16, pady = 12 } {
    look.title "Capabilities" (-1)
    ui.rect ui.Box { h = 4 }
    tablerow "Handle" "Kind" "Rights" look.GREY
    for k in 0..data.ncaps {
      let cap = data.caps[k]
      tablerow (look.num "" cap.handle) cap.kind cap.rights look.BLACK
    }
  }
}

fn tablerow a str, b str, r str, color u64 = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, h = look.ROW, across = ui.Center } {
    ui.box ui.Box { w = 97 } { ui.cut a color ui.Start }
    ui.box ui.Box { w = 120 } { ui.cut b color ui.Start }
    ui.box ui.Box { w = ui.FILL } { ui.cut r color ui.Start }
  }
}

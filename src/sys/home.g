-- sys.home: Garden Home (docs/home.md), what is on screen when nothing
-- else is. A client of the compositor written with the kit, ui, on the
-- Channel to the compositor that init hands the home (std.gateway.open): on
-- a black ground the top bar, the sidebar (Source, Data, Instances), the
-- main area, which shows the page of what is selected (the current
-- thread's, a node's of the source graph, a cell's), and the thread
-- panel, its conversation and composer. Its regions are the namespaces under it, its data the tables
-- of sys.home.data, which sys.home.real fills from the gateway's
-- answers, or sys.home.sample when the line has no gateway, which says so
-- on the log: the design's own content, to iterate on the design without
-- a system behind it. With a gateway Home keeps its threads, persistent
-- roots of this program (sys.home.data, "The store of threads"), shows
-- a thread's changes from the source graph, and answers the thread
-- requests an agent outside asks of the agent port (sys.home.answers):
-- garden thread list, read, say, note, name and summary. It describes
-- its window anew whenever something changed, or an answer came, and
-- stays. It is no app of a list of apps, as the
-- compositor is none: a root starts it, or home= on a test line, and
-- nothing else does.
-- On a store whose source graph holds src/ (garden src import src):
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1
-- source=2 home=3 gpu=4 _build/apps/compositor.g.bin
-- _build/apps/gateway.bin _build/apps/source.bin _build/apps/home.g.bin
-- _build/apps/gpu.bin, then garden input -f tests/home-live.input,
-- garden shot and garden halt; without incognito=1, and with -n <name>
-- for a store of the instance's own, the threads are there at the next
-- boot. Without a gateway, on the sample, the
-- frames are the pictures: ./run.sh compositor=0 gpu=2 home=1 frames=200
-- input=tests/home.input _build/apps/compositor.g.bin
-- _build/apps/home.g.bin _build/apps/gpu.bin, which lasts until vzrun's
-- timeout, since the home stays. The two scripts press by position, and
-- their positions are those of this layout on the offscreen display,
-- 1280 by 800: the sidebar 240 wide, the panel 280 from x 1000, the top
-- bar's arrows at x 152 and 184 (32 and 64 with the sidebar collapsed),
-- the thread slot from x 1005, the toggles at x 16 and 1264, the browser's
-- columns 272 wide from the main area's left edge, the row of them
-- scrolled to its end, a cell's toolbar's buttons 32 wide ending at x
-- 996 and centred at y 60, and Source's list of threads open in the
-- sample's walk; a change that moves what they press moves them.
-- run: home: on screen
-- and without a gateway, before it:
-- run: home: no gateway on the line: the sample's data (sys.home.sample)

-- The browser has the keys at the start, and the composer once it is
-- pressed or typed into (docs/home.md 5).
fn main = {
  var h = opened ()
  var w = std.ui.windowon (clone h.out) (clone h.inbox)
  toggle SOURCEROW
  toggle DATAROW
  if let held = h.gateway then {
    var g = held
    data.live = true
    data.begin ()
    data.machines[0] = data.Machine { here = true }
    data.add (ref data.machines[0].name) "This instance"
    data.nmachines = 1
    if let a = h.account then {
      var owner = a
      let tx, rx = channel std.scene.Msg
      let watch = go accountreplies (clone owner.inbox) tx
      serve (ref w) (ref g) (clone owner.out) rx
    }
    let idle, unused = channel std.scene.Msg
    serve (ref w) (ref g) idle unused
  }
  print "home: no gateway on the line: the sample's data (sys.home.sample)\n"
  data.begin ()
  toggle (machinerow 1)
  var frames = 0
  loop {
    if std.ui.due () then {
      std.ui.frame (ref w) { screen () }
      carry (ref w)
      frames = frames + 1
      if frames == 1 then print "home: on screen\n"
    } else std.ui.handle (try recv w.inbox)
  }
}

-- A closed channel does not wake a select. Forward EOF as an empty reply
-- so loss of the AP also releases a dialog waiting for its final receipt.
fn accountreplies inbox rchan std.scene.Msg, out wchan std.scene.Msg = {
  for packet in inbox { if !send out packet then return }
  let ended = send out (copy "")
}

-- The loop with a gateway: the requests that wait sent, then the window
-- described when it is due, else the next message, the compositor's or
-- the gateway's, whichever comes first.
fn serve w ref std.ui.Window, g ref std.gateway.Gateway, accountout wchan std.scene.Msg, inbox rchan std.scene.Msg = {
  var frames = 0
  loop {
    if signin.command.len > 0 then {
      let sent = send accountout (copy signin.command[0..signin.command.len])
      for i in 0..signin.command.len { signin.command[i] = 0 }
      trim signin.command
      if !sent then signin.disconnected ()
    }
    real.pump g
    if std.ui.due () then {
      std.ui.frame w { screen () }
      carry w
      frames = frames + 1
      if frames == 1 then print "home: on screen\n"
    } else {
      select {
        recv w.inbox m => std.ui.handle m
        recv g.inbox a => real.take g a
        recv inbox reply => signin.reply reply
      }
    }
  }
}

-- The ends init hands the home (std.gateway.open): a cell started as anything
-- else ends here.
fn opened -> std.gateway.Home = {
  if let h = std.gateway.open () then return h
  panic "home: FAILED: not started as the home: a root's line or a test run's names it with home=<cell> beside compositor= (apps/init.c, start_home)\n"
}

-- ---- The window ----

-- On the black ground of the chrome: the top bar across the window, and
-- under it the sidebar, the main area and the thread panel, which the
-- ground parts. The sidebar is a sixth of the window, 240 to 320 wide,
-- the panel a sixth, 280 to 320, each 0 while it is collapsed, and the
-- main area the rest. A side the window has no room for beside MAINMIN
-- of main area is not shown, as at a scale of 3 or 4 on a small display:
-- the sidebar goes first, and the panel only once the sidebar is gone,
-- so nothing is laid out past the window's edge. A side's toggle, and
-- the thread slot for the panel, do nothing while the window has no room
-- for that side: a press there would change what is wanted with nothing
-- to show for it, or show the other side. While the panel is not shown,
-- for that or by its toggle, no field has the keys: they are the
-- browser's.
fn screen = {
  let modal = signin.dialog
  let buffered = std.ui.keyn
  if modal then std.ui.keyn = 0
  data.wantthreads ()
  data.landings ()
  reread ()
  pursue ()
  arrive ()
  remember ()
  cell.showing = -1
  let wantp = if panelopen then look.max 280 (look.min 320 (std.ui.winw / 6)) else 0
  let wants = if sideopen then look.max 240 (look.min 320 (std.ui.winw / 6)) else 0
  panelfits = look.max 280 (look.min 320 (std.ui.winw / 6)) + MAINMIN <= std.ui.winw
  let pw = if panelfits then wantp else 0
  sidefits = pw == wantp && look.max 240 (look.min 320 (std.ui.winw / 6)) + pw + MAINMIN <= std.ui.winw
  let sw = if sidefits then wants else 0
  let mw = look.max 0 (std.ui.winw - sw - pw)
  panelshown = pw > 0
  if !panelshown then std.ui.letgo ()
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, color = look.CHROME }
  topbar sw mw pw
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = std.ui.FILL }
  if sw > 0 then sidebar.view sw
  std.ui.open std.ui.Box { w = mw, h = std.ui.FILL, clip = true }
  if selected == PageSource || selected == PageNode then source.view mw else if selected == PageCell then cell.view selcell mw else nothing ()
  std.ui.close ()
  if pw > 0 then panel.view pw
  std.ui.close ()
  std.ui.close ()
  if modal then {
    std.ui.keyn = buffered
    keywish = HOMEKEYS
    signin.view ()
  } else keys ()
}

-- ---- The keys ----
--
-- Who has the keys: the compositor gives them to whatever a press lands
-- on, the client whose picture is pressed or the home anywhere else, so
-- a press in Home's own parts takes them back by itself (docs/home.md
-- 5). Home asks for them in three cases no press says: an app its own
-- Run started is given them as its page is shown; and they are taken
-- back when the picture of a client that may have them is shown no more,
-- the main area gone to another place, the cell paused or ended, since
-- the compositor then gives them to no one, and when the cell they were
-- given to is gone, whose slot the next client would take them in. The
-- kit asks outside a description (std.ui.givekeys, std.ui.takekeys), so a
-- description leaves its wish in keywish and the loop carries it out
-- after the frame (carry).
const NOWISH int = -2

const HOMEKEYS int = -1

global keywish int = NOWISH

-- The cell whose picture the last description showed, and the cell Home
-- gave the keys to, -1 for none.
global lastshown int = -1

global keysat int = -1

-- The page of a cell that came selected (data.showcell), with the keys
-- when it is a run's of Home's.
fn arrive = {
  if data.showcell < 0 then return
  selectcell data.showcell
  if data.givekeys then {
    keywish = data.showcell
    keysat = data.showcell
  }
  data.showcell = -1
  data.givekeys = false
}

-- After the description: a wish to give the keys to a cell whose picture
-- it did not show is dropped, since the compositor gives a client that is
-- not shown no key and nothing would take them back: the main area has no
-- room for the picture beside the card, or the cell is paused. Given, no
-- field of Home's has them, so the composer's caret goes. The keys are
-- taken back when the picture shown last is shown no more, or the cell
-- given them is gone.
fn keys = {
  if keywish >= 0 && cell.showing != keywish then {
    keywish = NOWISH
    keysat = -1
  }
  if keywish >= 0 && std.ui.focus != 0 then {
    std.ui.letgo ()
    std.ui.again ()
  }
  if keysat >= 0 && data.cellindex keysat < 0 then {
    keysat = -1
    if keywish == NOWISH then keywish = HOMEKEYS
  }
  if lastshown >= 0 && cell.showing != lastshown && keywish == NOWISH then {
    keywish = HOMEKEYS
    keysat = -1
  }
  lastshown = cell.showing
}

fn carry w ref std.ui.Window = {
  if keywish == HOMEKEYS then std.ui.takekeys w else if keywish >= 0 then std.ui.givekeys w (u32 keywish)
  keywish = NOWISH
}

-- The main area when what is selected has no page yet: Data, Instances, a
-- machine.
fn nothing = {
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, pady = 24, color = look.WHITE }
  look.note "Nothing to show here yet."
  std.ui.close ()
}

-- The least of main area a side is shown beside: a column of the browser.
const MAINMIN int = 272

-- Whether the sidebar and the thread panel are wanted, or collapsed by
-- their toggles; whether the window has room for each; and whether this
-- description shows the panel, which is both.
global sideopen bool = true

global panelopen bool = true
global sidefits bool = true
global panelfits bool = true
global panelshown bool = true

-- ---- The top bar ----

-- Left to right, white on the ground: the sidebar's toggle, the Garden's
-- name and back and forward, at the right end of the sidebar's width, or
-- the arrows right after the toggle while the sidebar is collapsed; the
-- breadcrumb from the main area's left edge; the thread slot from the
-- panel's left edge, or right-aligned while the panel is collapsed; and
-- the panel's toggle at the far right.
fn topbar sw int, mw int, pw int = {
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = look.TOPBAR, across = std.ui.Center }
  var left = TOGGLEW + 2 * ARROWW + 5
  if sw > 0 then {
    left = sw
    std.ui.open std.ui.Box { row = true, w = sw, h = std.ui.FILL, across = std.ui.Center }
    if toggler 1 false then flipside ()
    std.ui.open std.ui.Box { w = std.ui.FILL }
    if data.live then signin.control () else std.ui.cut "Anne's Garden" look.ONCHROME std.ui.Start
    std.ui.close ()
    arrows ()
    std.ui.box std.ui.Box { w = 24 }
    std.ui.close ()
  } else {
    if toggler 1 true then flipside ()
    if data.live then {
      left = left + signin.width ()
      signin.control ()
    }
    arrows ()
    std.ui.box std.ui.Box { w = 5 }
  }
  let right = if pw > 0 then pw else look.min (slotw () + TOGGLEW) (look.max TOGGLEW (std.ui.winw - left))
  crumbs (look.max 0 (std.ui.winw - left - right))
  threadslot pw (right - TOGGLEW)
  std.ui.close ()
}

-- The width of a toggle's press, and of an arrow's.
const TOGGLEW int = 32

const ARROWW int = 32

-- A toggle keyed k, a small upright rectangle outlined a unit wide in
-- white, filled while what it toggles is collapsed. True when pressed.
fn toggler k int, filled bool -> bool = {
  let p = std.ui.press k std.ui.Box { w = TOGGLEW, h = look.TOPBAR, along = std.ui.Center, across = std.ui.Center }
  std.ui.open std.ui.Box { w = 10, h = 14, pad = 1, color = look.ONCHROME }
  std.ui.box std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, color = (if filled then look.ONCHROME else look.CHROME) }
  std.ui.close ()
  std.ui.close ()
  p.clicked
}

fn flipside = {
  if !sidefits then return
  sideopen = !sideopen
  std.ui.again ()
}

-- Back and forward ("History"): an arrow with nowhere to go is left
-- out, its place kept, since the kit draws an icon black or white only.
fn arrows = {
  if arrow 4 std.ui.icons.ChevronLeft (placeat > 0) then {
    placeat = placeat - 1
    visit places[placeat]
  }
  if arrow 5 std.ui.icons.ChevronRight (placeat + 1 < nplaces) then {
    placeat = placeat + 1
    visit places[placeat]
  }
}

fn arrow k int, icon std.ui.icons.Icon, can bool -> bool = {
  if !can then {
    std.ui.box std.ui.Box { w = ARROWW, h = ARROWW }
    return false
  }
  let p = std.ui.press k std.ui.Box { w = ARROWW, h = ARROWW, along = std.ui.Center, across = std.ui.Center }
  std.ui.icon icon true
  std.ui.close ()
  p.clicked
}

-- ---- History ----

-- A place the main area showed: what was selected, the current thread,
-- the node by its full name, the cell's id or the machine, and whether
-- Concluded Threads was itself the deepest selected.
type Place = rec
  kind Page,
  thread int,
  node buffer 128 byte,
  id int,
  concluded bool

-- The places, oldest first, PLACES at most, and the one shown.
const PLACES int = 64

global places arr PLACES Place = arr PLACES Place
global nplaces int = 0
global placeat int = -1

-- Whether the change of place being made came by an arrow key, whether
-- the last one recorded did, and whether the place shown is one back or
-- forward went to, not yet settled.
global keyed bool = false

global lastkeyed bool = false
global restoring bool = false

fn here -> Place = {
  var p = Place { kind = selected, thread = current, id = -1, concluded = onconcluded }
  if selected == PageNode && depth > 0 then p.node = data.fullname path[depth - 1]
  if selected == PageCell then p.id = selcell
  if selected == PageMachine then p.id = selmachine
  p
}

fn same a Place, b Place -> bool = a.kind == b.kind && a.thread == b.thread && a.id == b.id && a.concluded == b.concluded && data.same a.node b.node

-- At each description, once the place shown has settled (no node is
-- being pursued): a new place added after the one shown, which drops
-- what was forward, and the oldest when PLACES are kept; while arrow keys
-- move in a row, the place shown replaced instead, so that walking a
-- column is one step back; and a place back or forward went to replaced
-- by what stands for it now, the thread's page for a node gone.
fn remember = {
  if goal.len > 0 then return
  let p = here ()
  if restoring then {
    places[placeat] = p
    restoring = false
    keyed = false
    return
  }
  if nplaces > 0 && same places[placeat] p then {
    keyed = false
    return
  }
  if nplaces == 0 || !keyed || !lastkeyed then {
    if placeat + 1 == PLACES then {
      for i in 1..PLACES { places[i - 1] = places[i] }
      placeat = placeat - 1
    }
    placeat = placeat + 1
  }
  places[placeat] = p
  nplaces = placeat + 1
  lastkeyed = keyed
  keyed = false
}

-- Place p shown again: its thread made current, or main when it is gone,
-- then its node pursued by its full name, its cell or machine selected,
-- or Instances when that is gone, or its root selected.
fn visit p Place = {
  restoring = true
  lastkeyed = false
  let t = if p.thread < data.threads.len then p.thread else data.MAIN
  if t != current then pickthread t
  if p.kind == PageCell then {
    if data.cellindex p.id >= 0 then selectcell p.id else choose PageInstances
  } else if p.kind == PageMachine then {
    if p.id < data.nmachines then selectmachine p.id else choose PageInstances
  } else if p.kind == PageNode then {
    choose PageSource
    gonode p.node
  } else {
    choose p.kind
    if p.concluded then pickconcluded ()
  }
}

-- Where the main area is, room wide, cut at its end where it is longer:
-- for Source the current thread's name, then the namespaces and the node;
-- for a cell its machine's name and its label, then its id dim; Data,
-- Instances, or a machine's name.
fn crumbs room int = {
  std.ui.open std.ui.Box { row = true, w = room, h = std.ui.FILL, gap = look.GAP, across = std.ui.Center }
  var t = buffer 256 byte
  var id = buffer 64 byte
  if selected == PageSource || selected == PageNode then {
    crumb (ref t) data.threads[current].name false
    if selected == PageNode && depth > 0 then {
      crumb (ref t) " / " false
      let full = data.fullname path[depth - 1]
      crumb (ref t) full true
    }
  } else if selected == PageCell then {
    let c = data.cellindex selcell
    if c >= 0 then {
      crumb (ref t) data.machines[data.cells[c].machine].name false
      crumb (ref t) " / " false
      crumb (ref t) data.cells[c].label false
    } else crumb (ref t) "Cell" false
    id = look.num "" selcell
  } else if selected == PageData then crumb (ref t) "Data" false else if selected == PageInstances then crumb (ref t) "Instances" false else if selmachine < data.nmachines then crumb (ref t) data.machines[selmachine].name false
  let idw = if id.len > 0 then id.len * std.ui.font.CELLW + look.GAP else 0
  std.ui.open std.ui.Box { w = look.max 0 (look.min (t.len * std.ui.font.CELLW) (room - idw)) }
  std.ui.cut t look.ONCHROME std.ui.Start
  std.ui.close ()
  if id.len > 0 then std.ui.text id look.DIMCHROME
  std.ui.close ()
}

-- s added to the breadcrumb t, a full name's dots as " / " when dots is
-- set, as much as t holds.
fn crumb t ref buffer 256 byte, s str, dots bool = {
  for c in s {
    if dots && c == 46 then {
      for d in " / " { if t.len < 256 then push t d }
    } else if t.len < 256 then push t c
  }
}

-- The current thread's icon and name, which flips the thread menu, from
-- 5 right of the panel's left edge to 32 from the window's right, drawn
-- as the menu's head while the menu is open; then the panel's toggle at
-- the far right. While the panel is collapsed the slot is right-aligned
-- before the toggle, room wide, which is its name's width where the
-- window has that, and pressed it brings the panel back with the menu
-- open.
fn threadslot pw int, room int = {
  if pw > 0 then {
    std.ui.open std.ui.Box { row = true, w = pw, h = std.ui.FILL, across = std.ui.Center }
    std.ui.box std.ui.Box { w = 5 }
    slot (pw - 5 - TOGGLEW)
  } else {
    std.ui.open std.ui.Box { row = true, h = std.ui.FILL, across = std.ui.Center }
    slot room
  }
  if toggler 2 (!panelshown) && panelfits then {
    panelopen = !panelopen
    std.ui.again ()
  }
  std.ui.close ()
}

fn slot w int = {
  let th = data.threads[current]
  let p = std.ui.press 3 std.ui.Box { row = true, w = w, h = 28, padx = 8, gap = 6, across = std.ui.Center }
  if p.clicked then {
    if panelshown then menu = !menu else if panelfits && !panelopen then {
      panelopen = true
      menu = true
    }
    std.ui.again ()
  }
  let open = menu && panelshown
  if open then std.ui.paint look.SELCHROME
  std.ui.icon (if th.state == data.Branch then std.ui.icons.Branch else std.ui.icons.ThingsFilled) true
  std.ui.open std.ui.Box { w = std.ui.FILL }
  std.ui.cut th.name look.ONCHROME std.ui.Start
  std.ui.close ()
  if open then std.ui.icon std.ui.icons.Minus true
  std.ui.close ()
}

-- The slot's width while the panel is collapsed: its icon and the
-- thread's name, at most SLOTNAME wide.
fn slotw -> int = 16 + look.ICON + 6 + look.min SLOTNAME (data.threads[current].name.len * std.ui.font.CELLW)

const SLOTNAME int = 280

-- ---- The state ----

-- What the sidebar selects, and with it what the main area shows.
type Page = enum u32 PageSource#0 | PageNode#1 | PageCell#2 | PageData#3 | PageInstances#4 | PageMachine#5

global selected Page = PageSource

-- The cell selected, by id, and the machine.
global selcell int = 0

global selmachine int = 0

-- The node selected, as the entries on its path from the root: path[0]
-- in the first column, path[depth - 1] the node.
global path arr 8 int = arr 8 int

global depth int = 0

-- The current thread, an index of data.threads, and whether its menu is
-- open in the panel.
global current int = data.MAIN

global menu bool = false

-- The composer's text, and whether the chip of what is selected was
-- taken off it.
global draft std.ui.Field = std.ui.Field { }

global nochip bool = false

-- The rows of the sidebar that are closed, by key: Data, Instances, a
-- machine, a cell by its id.
const DATAROW int = -1

const INSTANCESROW int = -2
const SOURCEROW int = -3

fn machinerow m int -> int = -10 - m

global closed arr 64 int = arr 64 int
global nclosed int = 0

fn isclosed k int -> bool = {
  for i in 0..nclosed { if closed[i] == k then return true }
  false
}

-- Row k opened when it was closed, closed when it was open.
fn toggle k int = {
  for i in 0..nclosed {
    if closed[i] == k then {
      closed[i] = closed[nclosed - 1]
      nclosed = nclosed - 1
      std.ui.again ()
      return
    }
  }
  if nclosed < 64 then {
    closed[nclosed] = k
    nclosed = nclosed + 1
  }
  std.ui.again ()
}

-- ---- What a press changes ----

-- Selected: Source, Data, Instances (kind), a machine or a cell.
fn choose kind Page = {
  offconcluded ()
  selected = kind
  depth = 0
  nochip = false
  std.ui.again ()
}

fn selectmachine m int = {
  choose PageMachine
  selmachine = m
}

-- Cell id selected, its page asked for anew: a slot's cell may be
-- another since it was last shown.
fn selectcell id int = {
  choose PageCell
  selcell = id
  data.cellof = -1
}

-- What the next description brings into view in the columns, once: the
-- last column, after a press selected a node, which is where a namespace
-- opened; the row selected, after a key or a link did, which may be out
-- of sight.
global bringcolumn bool = false

global bringrow bool = false

-- Entry e selected in column level: the path up to it, then it.
fn selectnode level int, e int = {
  if level >= 8 then return
  path[level] = e
  depth = level + 1
  selected = PageNode
  nochip = false
  bringcolumn = true
  std.ui.again ()
}

-- The node a full name names selected, its path from the root, once the
-- namespaces on its way are in the table (pursue).
fn gonode full str = {
  goal = buffer 128 byte
  data.add128 (ref goal) full
  std.ui.again ()
}

-- The full name gonode was given, while the namespaces on its way are
-- asked for: empty for none.
global goal buffer 128 byte = buffer 128 byte

-- The way to goal walked, a namespace at a time: one not in the table yet
-- asked for, and the walk taken up again at the description after its
-- answer; at its end the node selected. A name the table does not have
-- is given up.
fn pursue = {
  if goal.len == 0 then return
  var parent = data.ROOT
  var s = 0
  while s < goal.len {
    data.wantcolumn parent
    if !data.listed parent then return
    var e = s
    while e < goal.len && goal[e] != 46 { e = e + 1 }
    let q = data.child parent goal[s..e]
    if q < 0 then {
      goal = buffer 128 byte
      return
    }
    parent = q
    s = e + 1
  }
  goal = buffer 128 byte
  selectentry parent
}

-- The source graph read again from its root when where it is read moved:
-- another thread made current, its ref found to exist, main moved by a
-- merge; or when the gateway told that it changed there (data.settle).
-- The node selected is selected again by its full name, once the
-- namespaces on its way are in the table.
fn reread = {
  if !data.live then return
  let w = data.readat current
  if data.settle current then data.listedat = buffer 64 byte
  if data.same w data.listedat then return
  var full = buffer 128 byte
  if selected == PageNode && depth > 0 then full = data.fullname path[depth - 1]
  data.sourceagain w
  depth = 0
  if selected == PageNode then selected = PageSource
  if full.len > 0 then gonode full
}

-- Entry e selected, its path from the root.
fn selectentry e int = {
  var chain = arr 8 int
  var n = 0
  var q = e
  while q >= 0 && n < 8 {
    chain[n] = q
    n = n + 1
    q = data.entries[q].parent
  }
  for k in 0..n { path[k] = chain[n - 1 - k] }
  depth = n
  offconcluded ()
  selected = PageNode
  nochip = false
  bringrow = true
  std.ui.again ()
}

-- Thread t made current, its menu closed; in the browser's first column
-- its row, or for a landed or discarded one Concluded Threads, and it
-- under that.
fn pickthread t int = {
  current = t
  menu = false
  let state = data.threads[t].state
  concluded = state == data.Landed || state == data.Discarded
  onconcluded = false
  data.rediff t
  std.ui.again ()
}

-- Whether Concluded Threads is selected in the browser's first column,
-- the current thread in the second when it is concluded, and whether the
-- row Concluded Threads is itself the deepest selected.
global concluded bool = false

global onconcluded bool = false

-- Concluded Threads selected in the browser, the deepest selected.
fn pickconcluded = {
  choose PageSource
  concluded = true
  onconcluded = true
}

-- Concluded Threads is no longer itself what is selected, when it was:
-- the first column shows the current thread's row again, under Concluded
-- Threads when that is a landed or a discarded one. Every change of what
-- is selected but pickconcluded's own comes here (choose, selectentry),
-- so that back, the sidebar's Source, Review changes and a link leave
-- that page.
fn offconcluded = {
  if !onconcluded then return
  onconcluded = false
  let state = data.threads[current].state
  concluded = state == data.Landed || state == data.Discarded
}

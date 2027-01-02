-- Garden Home presents the source browser, cells and persistent threads as a
-- display owner or compositor client. See docs/home.md and the live and sample input scripts
-- in tests/. Their coordinates follow the offscreen 1280 by 800 layout.
-- run: home: on screen
-- and without a gateway, before it:
-- run: home: no gateway on the line: the sample's data (sys.home.sample)

-- The browser has the keys at the start, and the composer once it is
-- pressed or typed into (docs/home.md 5).
fn main boot rchan std.gateway.Boot = {
  data.management = true
  var first = select {
    recv boot m => try m
    default => panic "home: FAILED: select the Home role with home=<cell>\n"
  }
  if let control = first.control then {
    if let ready = first.ready then {
      let display = try recv control
      local boot control ready display { }
    } else panic "home: missing display acknowledgement channel\n"
  } else {
    client (try std.gateway.remote boot first)
  }
}

-- The starter supplies both readers directly. The supervisor lends devices
-- and may offer a model client. It cannot substitute a gateway.
type Attempt = rec loans rchan Loans, boot opt rchan std.gateway.Boot

type Model = rec models opt wchan std.llm.Open, issue opt wchan std.wgpu.Grant
type Loans = rec display opt cap Display, scene opt cap Memory, model Model

-- Keep the entry in sys.home so conversations use the same persistent
-- keys as checkout Home. Personal is a named child of that same owner.
fn session start rchan Attempt = drawings.session start

-- Input follows all session grants and identifies this incarnation's
-- scene slot. The fresh GPU stream follows it on the same control port.
fn receive start rchan Attempt -> rchan std.gateway.Boot, rchan std.scene.host.Boot, wchan std.scene.host.Boot, std.scene.host.Boot, Model = {
  var attempt = try recv start
  var grant = try recv attempt.loans
  let reader = attempt.boot
  let boot = try reader
  var first = try recv boot
  drawings.preparer.tx = first.gpusend
  let inputreader = first.control
  let control = try inputreader
  let writer = first.ready
  let ready = try writer
  var input = try recv control
  assert input.kind == u32 BootInput
  let display = std.scene.host.Boot { kind = u32 BootDisplay, cell = input.cell, flags = sys.desktop.BOOT_DISPLAY_STAY | sys.desktop.BOOT_DISPLAY_GPU, display = grant.display, memory = grant.scene, input = input.input }
  boot, control, ready, display, Model { grant.model.models, grant.model.issue }
}

fn client h std.gateway.Home = {
  let w = std.ui.windowon (clone h.out) (clone h.inbox)
  run h w None
}

-- The UI and the display send to each other at any time. The UI waits for
-- the display to take what it sends. The display waits for the UI in no
-- send (std.scene.host.post, sys.desktop.offerpick), so the two never
-- wait on each other, whatever these channels hold.
fn local boot rchan std.gateway.Boot, control rchan std.scene.host.Boot, ready wchan std.scene.host.Boot, display std.scene.host.Boot, model Model = {
  use std.scene std.ui
  let out, commands = channel scene.Msg 2
  let replies, inbox = channel scene.Msg 2
  var h = std.gateway.Home { out = clone out, inbox = clone inbox }
  var gateway = try recv boot
  if let tx = gateway.send then if let rx = gateway.recv then {
    data.preview = gateway.cell != 0xFFFFFFFF
    h.gateway = Some std.gateway.Gateway { tx, rx }
  }
  if !std.gateway.optionalgrants boot (ref h) then panic "home: invalid bootstrap grant\n"
  var link = model
  if let models = link.models then h.llm = Some models
  let selected, copies = channel bool 1
  let assets, images = channel ui.Asset 1
  files.images = Some assets
  let picked, picks = channel sys.desktop.Pick 16
  activations = Some picks
  let _ = spawn coro sys.desktop.own display control ready (Some sys.desktop.Local { replies, images, selected, picked, link.issue }) (Some commands)
  try send out (encode scene.Up { kind = scene.MsgInfo })
  ui.start (try decode scene.Info (try recv inbox))
  var w = ui.Window { out = out, inbox = inbox }
  run h w (Some copies)
}

-- Keep the UI in one coroutine across all entry points. Inlining it in
-- the boot coroutine adds over 100 KiB to the desktop executable.
fn run h std.gateway.Home, w std.ui.Window, copies opt rchan bool = {
  appearance.reset ()
  let app = spawn coro desktop h w copies
  assert await app
}

global activations opt rchan sys.desktop.Pick

type Services = rec
  copies opt rchan bool,
  clipboard opt rchan arr byte,
  commands opt wchan std.scene.Msg,
  account opt rchan std.scene.Msg,
  deposits opt wchan std.scene.Msg,
  vault opt rchan std.scene.Msg,
  poked opt rchan int

-- The display task, when present, lives for the lifetime of the window.
-- With the llm cell Home answers its threads with the G model (sys.home.llm).
-- Sample windows are all in this scene. Only the outer manager
-- can direct keys to a different scene.
fn desktop connection std.gateway.Home, window std.ui.Window, copies opt rchan bool = {
  var h = connection
  var w = window
  toggle SOURCEROW
  toggle DATAROW
  var services = Services { copies = copies }
  if let port = h.peer then {
    link.given.out = Some std.gateway.Peer { clone port.out, clone port.inbox }
    if let pairs = h.pairs then link.given.pairs = Some std.gateway.Peer { clone pairs.out, clone pairs.inbox }
    projects.soon 0
  }
  if let port = h.clipboard then {
    services.clipboard = Some (clone port.inbox)
    h.clipboard = Some port
    clip.available = true
  }
  if let held = h.gateway then {
    var g = held
    data.live = true
    if files.available () then {
      files.ask (files.bywindow frame.FILES) files.Browse
      projects.soon 0
    }
    data.begin ()
    views.recall ()
    members { }
    serve w (ref g) (ref h) services
  }
  print "home: no gateway on the line: the sample's data (sys.home.sample)\n"
  data.begin ()
  toggle (machinerow 1)
  var frames = 0
  loop {
    if std.ui.due () then {
      draw w
      frames = frames + 1
      if frames == 1 then print "home: on screen\n"
    } else select {
      until (rail.deadline None) => std.ui.again ()
      recv w.inbox m => std.ui.handle (try m)
      recv activations picked => if let event = picked then frame.activate event else activations = None
      recv services.copies event => selection h services event
      recv services.clipboard reply => if let packet = reply then received h packet else cutoff h services
    }
  }
}

fn settled done document.Answer = match done.which {
  document.CLOCK => clock.answered done
  document.COLORS => appearance.answered appearance.OURS done
  _ => appearance.answered appearance.THEME done
}

fn selection h ref std.gateway.Home, services ref Services, event opt bool = {
  if event then {
    if let link = h.clipboard then {
      var port = link
      clip.selection port (sys.desktop.copied ())
      h.clipboard = Some port
    }
  } else services.copies = None
}

-- A paste goes as deep into the kit as Home does, so it borrows the packet.
fn received h ref std.gateway.Home, packet str = {
  if let link = h.clipboard then {
    var port = link
    clip.reply port packet
    h.clipboard = Some port
  }
}

fn cutoff h ref std.gateway.Home, services ref Services = {
  services.clipboard = None
  h.clipboard = None
  clip.gone ()
}

-- The loop with a gateway: the requests that wait sent, then the window
-- described when it is due, else the next message, the compositor's or
-- the gateway's, whichever comes first.
-- The vault's request first: a deposit comes before the BEGIN that names it.
-- A request never waits for its service, which would stop the window:
-- each is a select's case beside a default (docs/lang.md 4, "Limits"),
-- lost when 16 wait untaken in the service's queue, as it is when the
-- Channel closed.
-- workers.keeper runs as long as this does, on a boot that has the service.
fn serve w ref std.ui.Window, g ref std.gateway.Gateway, h ref std.gateway.Home, services ref Services = {
  if let a = h.account then {
    sharing.hasaccount = true
    services.commands = Some (clone a.out)
    services.account = Some (clone a.inbox)
  }
  if let k = h.vault then {
    sign_in.keeps = true
    services.deposits = Some (clone k.out)
    services.vault = Some (clone k.inbox)
  }
  if let models = h.llm then {
    let poke, poked = channel int 1
    llm.on = true
    data.agent = buffer 64 byte
    data.add (ref data.agent) llm.AGENT
    llm.ends = llm.Ends { models = Some models, poke = Some poke }
    services.poked = Some poked
  }
  if let door = h.service then workers.offer door
  let _ = if workers.offered then {
    workers.open ()
    Some (spawn coro workers.keeper)
  } else None
  var frames = 0
  loop {
    use std.ui
    if sign_in.outgoing.len > 0 then {
      let sent = select {
        send services.deposits (copy sign_in.outgoing[0..sign_in.outgoing.len]) ok => ok
        default => false
      }
      for i in 0..sign_in.outgoing.len { sign_in.outgoing[i] = 0 }
      trim sign_in.outgoing
      if !sent then sign_in.vaultgone ()
    }
    if sign_in.command.len > 0 then {
      let sent = select {
        send services.commands (copy sign_in.command[0..sign_in.command.len]) ok => ok
        default => false
      }
      for i in 0..sign_in.command.len { sign_in.command[i] = 0 }
      trim sign_in.command
      if !sent then sign_in.disconnected ()
    }
    if let link = h.clipboard then {
      var port = link
      clip.pump port
      h.clipboard = Some port
    } else clip.unavailable ()
    trial.advance ()
    review.advance ()
    versions.advance ()
    sharing.advance ()
    devices.advance ()
    llm.pump ()
    tests.advance g
    real.pump g
    if ui.due () then {
      draw w
      carry w
      frames = frames + 1
      if frames == 1 then print "home: on screen\n"
    } else {
      select {
        until (rail.deadline (files.deadline ())) => {
          let now = monotime ()
          if rail.holdkey != 0 then ui.again ()
          if let t = settings.tick then { if t <= now then ui.again () }
          if let t = cell.deadline () then { if t <= now then cell.poll () }
          if let t = files.tick then { if t <= now then files.updateclock () }
          if let t = projects.due then if t <= now then { projects.advance () }
        }
        recv w.inbox m => ui.handle (try m)
        recv files.answers result => files.answer result
        recv document.volume.answers done => settled (try done)
        recv projects.events event => {
          if let heard = event then {
            var e = heard
            agents.take g (ref e)
            hosted.take (ref e)
            projects.take (ref e)
          } else projects.events = None
        }
        recv link.heard news => link.take news
        recv review.reports report => review.take report
        recv relay.slots[0].asks question => relay.take 0 question
        recv relay.slots[1].asks question => relay.take 1 question
        recv relay.slots[2].asks question => relay.take 2 question
        recv tests.reports report => tests.take report
        recv versions.reports report => versions.take report
        recv files.preparing result => files.built result
        recv devices.desk.reports held => devices.answered held
        recv trial.results result => trial.ready result
        recv launch.results result => launch.ready result
        recv launch.started child => launch.open child
        await launch.windows[0].child _ => launch.close 0
        await launch.windows[1].child _ => launch.close 1
        await launch.windows[2].child _ => launch.close 2
        await launch.windows[3].child _ => launch.close 3
        await launch.windows[4].child _ => launch.close 4
        await launch.windows[5].child _ => launch.close 5
        recv files.queries query => if let hash = query then files.resolve hash else files.queries = None
        recv activations picked => if let event = picked then frame.activate event else activations = None
        recv g.inbox a => real.take g (try a)
        recv services.poked event => if event then { } else services.poked = None
        recv workers.news _ => { }
        recv services.account reply => if let packet = reply then accountreply packet else {
          members { count = (if visible.count == 0 then 0 else 1) }
          services.account = None
          services.commands = None
          sign_in.disconnected ()
        }
        recv services.vault reply => if let packet = reply then sign_in.kept packet else {
          services.vault = None
          services.deposits = None
          sign_in.vaultgone ()
        }
        recv services.copies event => selection h services event
        recv services.clipboard reply => if let packet = reply then received h packet else cutoff h services
      }
    }
  }
}

-- The display loop consumes this layout when it receives PRESENT.
-- Only the frame after admission may refer to the new image.
-- A description can repeat before layout. Step motion only once per frame.
fn draw w ref std.ui.Window = {
  use std.ui
  rail.advance (monotime ())
  if std.scene.host.home < 0 then ui.frame w {
    screen ()
  } else {
    let uploading = files.replaceimage
    if uploading then files.publish ()
    ui.describe { screen () }
    if uploading then {
      files.replaceimage = false
      ui.again ()
    }
    ui.present w
  }
  if rail.flying () || rail.transition || rail.fitting || rail.panning || (rail.direction != 0 || rail.band.shift != 0) && !rail.tracking then ui.again ()
}

-- ---- The window ----

fn dialog -> bool = programs.confirming || trial.modal () || revision.modal () || sign_in.dialog || sharing.modal () || editor.phase != editor.Closed

global hadmodal bool

-- Keep MAINMIN available for the main area. Hide the sidebar first, then the
-- thread panel. A side that cannot fit ignores its toggle. With no panel,
-- the browser takes the keys.
-- A dialog has the keys alone while it is open: the keys that came,
-- and the keys a Tab in its last field gives the field described next,
-- are kept from what is under it and handed to it, and no field
-- described before it is the one a Shift-Tab in its first goes to.
-- A dialog may end in this description or between frames on a reply.
fn screen = {
  use std.ui
  settings.tick = None
  appearance.shown = false
  let modal = dialog ()
  let buffered = ui.keyn
  let grabbed = ui.grabbing
  if modal then {
    ui.keyn = 0
    ui.grabbing = false
  }
  data.wantthreads ()
  if !data.live && data.nmachines == 0 then sample.instances ()
  let previous = data.showingcells
  data.showingcells = false
  data.landings ()
  reread ()
  pursue ()
  arrive ()
  remember ()
  for i in 0..cell.pages.len { cell.pages[i].visible = false }
  frame.desktop ()
  if modal then {
    ui.keyn = buffered
    ui.grabbing = grabbed
    ui.fieldbefore = 0
    keywish = HOMEKEYS
    if sign_in.dialog then sign_in.view () else if editor.phase != editor.Closed then editor.view () else if programs.confirming then programs.dialog () else if trial.modal () then trial.dialog () else if revision.modal () then revision.dialog () else sharing.view ()
  }
  if (modal || hadmodal) && !dialog () then frame.focus (frame.front ())
  hadmodal = dialog ()
  if previous != data.showingcells then data.cellsagain ()
}

-- The compositor directs pointer focus. Home explicitly focuses a client
-- launched by Run and takes focus back when its picture or cell disappears.
-- Record the request during layout and apply it after the frame in carry.
const NOWISH int = -2

const HOMEKEYS int = -1

global keywish int = NOWISH

-- An arriving client should leave the workspace’s browser selections alone.
fn arrive = {
  if data.showcell < 0 then return
  if !files.available () then opencell data.showcell data.showinc
  let c = data.cellindex data.showcell
  if c >= 0 && data.cells[c].incarnation == data.showinc && data.cells[c].client && !data.cells[c].home then frame.open data.showcell
  data.showcell = -1
}

fn carry w ref std.ui.Window = {
  appearance.tend ()
  hosted.tend ()
  if launch.closing >= 0 then {
    launch.requestclose launch.closing
    launch.closing = -1
  }
  if keywish == HOMEKEYS then std.ui.takekeys w else if keywish >= 0 then std.ui.givekeys w (u32 keywish)
  keywish = NOWISH
}

fn browser width int = {
  use std.ui
  let panelw = 1 + look.max 280 (look.min 320 (width / 5))
  let sidew = look.max 212 (look.min 272 (width / 5))
  panelfits = panelw + MAINMIN <= width
  let pw = if panelfits && panelopen then panelw else 0
  sidefits = sidew + pw + MAINMIN <= width
  let sw = if sidefits && sideopen then sidew else 0
  let mw = width - sw - pw
  panelshown = pw > 0
  if !panelshown then {
    if ui.focus != 0 && frame.front () == frame.HOME && !dialog () then ui.letgo ()
    menu = false
  }
  ui.box { w = ui.FILL, h = ui.FILL, color = look.colors.chrome } {
    topbar sw mw pw
    ui.rect { w = ui.FILL, h = 1, color = look.colors.chromerule }
    ui.box { row = true, w = ui.FILL, h = ui.FILL } {
      if sw > 0 then {
        sidebar.view (sw - 1)
        ui.rect { w = 1, h = ui.FILL, color = look.colors.chromerule }
      }
      ui.box { w = mw, h = ui.FILL, clip = true, color = look.colors.window } {
        if selected == PageSource || selected == PageNode then source.view mw else if selected == PageCell then cell.view selcell else overview ()
      }
      if pw > 0 then {
        ui.rect { w = 1, h = ui.FILL, color = look.colors.chromerule }
        panel.view (pw - 1)
      }
    }
  }
}

fn overview = {
  use std.ui
  ui.box { w = ui.FILL, h = ui.FILL, scroll = true, pad = 16, gap = 8 } {
    if selected == PageData then {
      ui.title "Data" look.colors.text
      if files.available () then {
        if look.button 109 "Open Drawings" false then frame.open frame.FILES
      } else ui.para "No files are available here." look.colors.soft
    } else if selected == PageMachine then {
      ui.title data.machines[selmachine].name look.colors.text
      if !data.live || data.machines[selmachine].here then {
        data.wantcells ()
        for i in 0..data.ncells {
          if data.cells[i].machine == selmachine && look.link (200 + i) data.cells[i].label look.colors.text then selectcell data.cells[i].id
        }
      }
    } else {
      ui.title "Instances" look.colors.text
      for i in 0..data.nmachines {
        if look.link (100 + i) data.machines[i].name look.colors.text then selectmachine i
      }
    }
  }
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

-- Left to right: the sidebar's toggle, the Garden's
-- name and back and forward, at the right end of the sidebar's width, or
-- the arrows right after the toggle while the sidebar is collapsed; the
-- breadcrumb from the main area's left edge; the thread slot from the
-- panel's left edge, or right-aligned while the panel is collapsed; and
-- the panel's toggle at the far right.
fn topbar sw int, mw int, pw int = {
  use std.ui
  ui.box { row = true, w = ui.FILL, h = look.TOPBAR, across = ui.Center } {
    var left = TOGGLEW + 2 * ARROWW + 5
    if sw > 0 then {
      left = sw
      ui.box { row = true, w = sw, h = ui.FILL, across = ui.Center } {
        if toggler 1 false then flipside ()
        ui.box { w = ui.FILL } { ui.cuttitle "My Garden" look.colors.text ui.Start }
        arrows ()
        ui.rect { w = 24 }
      }
    } else {
      if toggler 1 true then flipside ()
      arrows ()
      ui.rect { w = 5 }
    }
    let right = if pw > 0 then pw else look.min (slotw () + TOGGLEW) (look.max TOGGLEW (sw + mw + pw - left))
    crumbs (look.max 0 (sw + mw + pw - left - right))
    threadslot pw (right - TOGGLEW)
  }
}

-- The width of a toggle's press, and of an arrow's.
const TOGGLEW int = 32

const ARROWW int = 32

-- A toggle keyed k, a small upright rectangle outlined a unit wide in
-- black, filled while what it toggles is collapsed. True when pressed.
fn toggler k int, filled bool -> bool = {
  use std.ui
  let p = ui.press k { w = TOGGLEW, h = look.TOPBAR, along = ui.Center, across = ui.Center } {
    ui.box { w = 10, h = 14, pad = 1, color = look.colors.text } {
      ui.rect { w = ui.FILL, h = ui.FILL, color = (if filled then look.colors.text else look.colors.chrome) }
    }
  }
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
  use std.ui
  if !can then {
    ui.rect { w = ARROWW, h = ARROWW }
    return false
  }
  let p = ui.press k { w = ARROWW, h = ARROWW, along = ui.Center, across = ui.Center } {
    look.icon icon look.colors.text
  }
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
  incarnation u64,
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
  if selected == PageCell then {
    p.id = selcell
    p.incarnation = selinc
  }
  if selected == PageMachine then p.id = machinekey selmachine
  p
}

fn same a Place, b Place -> bool = a.kind == b.kind && a.thread == b.thread && a.id == b.id && a.incarnation == b.incarnation && a.concluded == b.concluded && data.same a.node b.node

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
  match p.kind {
    PageCell => opencell p.id p.incarnation
    PageMachine => restoremachine p.id
    PageNode => {
      choose PageSource
      gonode p.node
    }
    _ => {
      choose p.kind
      if p.concluded then pickconcluded ()
    }
  }
}

-- Where the main area is, room wide, cut at its end where it is longer:
-- for Source the current thread's name, then the namespaces and the node;
-- for a cell its machine's name and its label, then its id dim; Data,
-- Instances, or a machine's name.
fn crumbs room int = {
  use std.ui
  ui.box { row = true, w = room, h = ui.FILL, gap = look.GAP, across = ui.Center } {
    var t = buffer 256 byte
    var id = buffer 64 byte
    match selected {
      PageSource | PageNode => {
        crumb (ref t) data.threads[current].name false
        if selected == PageNode && depth > 0 then {
          crumb (ref t) " / " false
          let full = data.fullname path[depth - 1]
          crumb (ref t) full true
        }
      }
      PageCell => {
        let c = cell.selectedrow ()
        if c >= 0 then {
          crumb (ref t) data.machines[data.cells[c].machine].name false
          crumb (ref t) " / " false
          crumb (ref t) data.cells[c].label false
        } else crumb (ref t) "Cell" false
        id = look.num "" selcell
      }
      PageData => crumb (ref t) "Data" false
      PageInstances => crumb (ref t) "Instances" false
      _ => if selmachine < data.nmachines then crumb (ref t) data.machines[selmachine].name false
    }
    let idw = if id.len > 0 then look.wide id + look.GAP else 0
    ui.box { maxw = look.max 1 (room - idw) } { ui.cuttitle t look.colors.text ui.Start }
    if id.len > 0 then ui.text id look.colors.quiet
  }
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

-- The current thread's icon and name, which opens the thread menu, from
-- 5 right of the panel's left edge to 32 from the window's right, drawn
-- as the menu's head while the menu is open, with the menu under it;
-- then the panel's toggle at the far right. While the panel is collapsed the slot is right-aligned
-- before the toggle, room wide, which is its name's width where the
-- window has that, and pressed it brings the panel back with the menu
-- open.
fn threadslot pw int, room int = {
  use std.ui
  if pw > 0 then {
    ui.box { row = true, w = pw, h = ui.FILL, across = ui.Center } {
      ui.rect { w = 5 }
      slot (pw - 5 - TOGGLEW)
      if toggler 2 (!panelshown) && panelfits then {
        panelopen = !panelopen
        ui.again ()
      }
    }
  } else {
    ui.box { row = true, h = ui.FILL, across = ui.Center } {
      slot room
      if toggler 2 (!panelshown) && panelfits then {
        panelopen = !panelopen
        ui.again ()
      }
    }
  }
}

fn slot w int = {
  use std.ui
  let th = data.threads[current]
  let open = menu && panelshown
  let head = if open then ui.Box { row = true, w = w, h = MENUROW, padx = 6, gap = MENUGAP, across = ui.Center, color = look.colors.selected, radius = look.CARDROUND, square = ui.BOTTOM } else ui.Box { row = true, w = w, h = MENUROW, padx = 6, gap = MENUGAP, across = ui.Center, radius = look.ROUND }
  ui.press 3 head { p =>
    if p.clicked then {
      if panelshown then menu = !menu else if panelfits && !panelopen then {
        panelopen = true
        menu = true
      }
      ui.again ()
    }
    first {
      look.icon (if th.state == data.Branch then ui.icons.Branch else ui.icons.ThingsFilled) look.colors.text
    }
    ui.box { w = ui.FILL } { ui.cuttitle th.name look.colors.text ui.Start }
    if open then look.icon ui.icons.Minus look.colors.text
    if panelshown then {
      ui.menu 1 (ref menu) { w = ui.FILL } {
        ui.rect { h = 2 }
        threads ()
      }
    }
  }
}

-- ---- The menu of threads ----

-- A row of the slot and of its menu, and what parts its icons and its
-- name. A row is padded 6, and its first icon is 2 further in.
const MENUROW int = 28

const MENUGAP int = 6

fn first body (fn) = {
  std.ui.box { row = true } {
    std.ui.rect { w = 2 }
    body ()
  }
}

-- The list the slot opens, a menu (std.ui.menu) under it and as wide,
-- 2 below it, on the selected row's grey with its lower corners round:
-- the open threads, then Review changes, which shows the current
-- thread's page. Taller than half the window, the threads scroll. main,
-- stable, New thread and the archived threads are the browser's. The
-- open threads' changes are asked for, for their dots.
fn threads = {
  use std.ui
  var n = 0
  for t in 0..data.threads.len {
    if data.threads[t].state == data.Open then {
      data.wantchanges t
      n = n + 1
    }
  }
  ui.box { w = ui.FILL, pady = 4, color = look.colors.selected, radius = look.CARDROUND, square = ui.TOP } {
    if n > 0 then {
      ui.box { w = ui.FILL, h = look.min (n * MENUROW) (look.max MENUROW (ui.winh / 2 / MENUROW * MENUROW)), scroll = true } {
        for t in 0..data.threads.len { if data.threads[t].state == data.Open then threadrow t }
      }
      ui.box { w = ui.FILL, h = 10 } {
        ui.rect { h = 4 }
        ui.rect { w = ui.FILL, h = 2, color = look.colors.chromerule }
      }
    }
    ui.press 9999 { row = true, w = ui.FILL, h = MENUROW, padx = 6, gap = MENUGAP, across = ui.Center, radius = look.ROUND, hover = look.colors.hover } { p =>
      if p.clicked then {
        menu = false
        choose PageSource
      }
      first { look.blank () }
      ui.title "Review changes" look.colors.text
    }
  }
}

-- Open thread t in the menu's list: a check mark before the current one,
-- its icon, its name, fainter for the others and cut where it does not
-- fit, and a dot when it has changes. A press makes it current.
fn threadrow t int = {
  use std.ui
  ui.press (t + 1) { row = true, w = ui.FILL, h = MENUROW, padx = 6, gap = MENUGAP, across = ui.Center, radius = look.ROUND, hover = look.colors.hover } { p =>
    if p.clicked then pickthread t
    first { if t == current then look.icon ui.icons.Checkmark look.colors.text else look.blank () }
    look.icon ui.icons.ThingsFilled look.colors.text
    ui.cuttitle data.threads[t].name (if t == current then look.colors.text else look.colors.soft) ui.Start
    if data.changecount t > 0 then look.dot false
  }
}

-- The slot's width while the panel is collapsed: its icon and the
-- thread's name, at most SLOTNAME wide.
fn slotw -> int = 16 + look.ICON + 6 + look.min SLOTNAME (look.widetitle data.threads[current].name)

const SLOTNAME int = 280

-- ---- The state ----

-- What the sidebar selects, and with it what the main area shows.
type Page = enum#u32 PageSource#0 | PageNode#1 | PageCell#2 | PageData#3 | PageInstances#4 | PageMachine#5

global selected Page = PageSource

-- The cell selected, by id, and the machine.
global selcell int = 0

global selinc u64
global selmachine int = 0

-- The node selected, as the entries on its path from the root: path[0]
-- in the first column, path[depth - 1] the node.
global path arr 8 int = arr 8 int

global depth int = 0

-- The current thread, an index of data.threads, and whether its menu is
-- open under the top bar's slot. A panel that hides closes it: the menu
-- is the panel's, and does not come back with it.
global current int = data.MAIN

global menu bool = false

-- The most bytes of a message: what, with the chip's words before it,
-- a thread's text keeps whole (sys.home.data.say).
const DRAFT int = 256

-- The composer's field, of many lines, whose Enter sends, and its text;
-- and whether the chip of what is selected was taken off it.
global draft std.ui.Field = std.ui.Field { flags = std.ui.FIELD_MULTI | std.ui.FIELD_ENTER }

global drafttext arr DRAFT byte = arr DRAFT byte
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

-- History and presses keep a key for one continuously present boot.
-- Indices can move and a replacement can immediately occupy the same slot.
-- Above the cell keys (100000 + slot).
global nextmachine int = 1000000

global visible std.instances.View

fn machinekey m int -> int = if data.live && m > 0 then data.machines[m].key else 10 + m

fn restoremachine key int = {
  for i in 0..data.nmachines {
    if machinekey i == key then {
      selectmachine i
      return
    }
  }
  choose PageInstances
}

-- Sign-out can precede the next membership delivery. Withdraw the
-- previous account's rows and selection before Home draws again.
fn accountreply packet str = {
  if packet.len < 9 then return
  if packet[0] == std.account.MEMBERS then {
    if let rows = decode std.instances.View packet[9..packet.len] then members rows
  } else {
    sign_in.reply packet
    if packet[0] == std.account.STATUS && sign_in.name.len == 0 then members { }
  }
}

fn members rows std.instances.View = {
  if rows.count > 32 || rows.online > 1 || rows.online == 0 && rows.count > 1 then return
  let key = if selected == PageMachine then machinekey selmachine else 0
  var machines = arr 32 data.Machine
  machines[0].here = true
  data.add (ref machines[0].name) (if rows.count > 0 && rows.online == 0 then "Local (offline)" else "This instance")
  for i in 1..int rows.count {
    let id = rows.ids[i]
    let old = std.instances.find visible id
    if visible.generation == rows.generation && old > 0 then {
      machines[i] = data.machines[old]
    } else {
      machines[i].key = nextmachine
      nextmachine = nextmachine + 1
      data.add (ref machines[i].name) "Instance "
      let hex = "0123456789abcdef"
      for b in id[0..4] {
        push machines[i].name hex[int b / 16]
        push machines[i].name hex[int b % 16]
      }
    }
  }
  visible = rows
  workers.account (if rows.count > 0 then rows.generation else 0)
  data.machines = machines
  data.nmachines = if rows.count == 0 then 1 else int rows.count
  if key != 0 then restoremachine key
  std.ui.again ()
}

fn selectmachine m int = {
  choose PageMachine
  selmachine = m
}

-- Cell id selected, its page asked for anew: a slot's cell may be
-- another since it was last shown.
fn selectcell id int = {
  let i = data.cellindex id
  if i >= 0 then opencell id data.cells[i].incarnation
}

fn opencell id int, inc u64 = {
  choose PageCell
  cell.selectpage (ref cell.pages[0]) id inc
  selinc = inc
  selcell = id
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

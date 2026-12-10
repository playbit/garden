-- sys.home.sample: Home's sample data when it has no gateway (docs/home.md 7).
-- The design supplies three machines and their cells, a source tree of
-- System, Apps and AnneOS, and threads with conversations, changes and
-- landed entries.

const MAIN_HASH str = "7MSibQx2RvWcN4uLzA9kYbT3pEoJ8fHgDmV6sKa1Gq5"
const SLIDER_HASH str = "Qx4nT2aBcR9vWkLm7ZpYs3EdFgH5jUtN8oPq6Ai1Ve"
const PROGRAM_HASH str = "Kp3vX9mNq2RtYs7LcWb4DeFgH8jZaU5oPi6Ak1Bv3Cx"

-- ---- Instances ----

fn instances = {
  machine "MacBook M5" true
  cell 1 "GPU" data.NOPARENT 0 data.NoScreen "" "sys.gpu.main" false true
  cell 2 "Network" data.NOPARENT 0 data.NoScreen "" "sys.gateway.main" false true
  cell 3 "Garden Home" data.NOPARENT 0 data.HoldsScreen "" "sys.home.main" true true
  cell 4 "AnneOS Desktop" data.NOPARENT 0 data.ScreenClient "" "AnneOS.Desktop.main" true false
  cell 1202 "Crash Reporter" 4 0 data.NoScreen "main" "AnneOS.CrashReporter.main" false false
  cell 1234 "Text Edit" 4 0 data.NoScreen "Brush size slider" "AnneOS.TextEdit.main" true false
  cell 1240 "Notes" 4 0 data.NoScreen "main" "Apps.Notes.main" true false
  cell 1251 "Mine Sweeper" 4 0 data.NoScreen "main" "AnneOS.MineSweeper.main" true false
  cell 1263 "Mole Game" 4 0 data.NoScreen "main" "Apps.MoleGame.main" true false
  machine "MacBook M5 (instance 2)" false
  cell 21 "GPU" data.NOPARENT 1 data.NoScreen "" "sys.gpu.main" false true
  cell 22 "Network" data.NOPARENT 1 data.NoScreen "" "sys.gateway.main" false true
  cell 23 "Garden Home" data.NOPARENT 1 data.HoldsScreen "" "sys.home.main" true true
  machine "Pi 500" false
  cell 31 "GPU" data.NOPARENT 2 data.NoScreen "" "sys.gpu.main" false true
  cell 32 "Network" data.NOPARENT 2 data.NoScreen "" "sys.gateway.main" false true
  cell 33 "Garden Home" data.NOPARENT 2 data.ScreenClient "" "sys.home.main" true true
  cell 34 "Desktop 2000" data.NOPARENT 2 data.HoldsScreen "" "Apps.Desktop2000.main" true false
  cell 3401 "Mole Game" 34 2 data.NoScreen "stable" "Apps.MoleGame.main" true false
}

fn machine name str, here bool = {
  data.machines[data.nmachines] = data.Machine { here = here }
  data.add (ref data.machines[data.nmachines].name) name
  data.nmachines = data.nmachines + 1
}

-- A cell of the sample: a client has a picture, which the sample stands
-- in for (sys.home.cell), a role is neither paused nor stopped, and the
-- first machine's Garden Home is this one. A cell started under another
-- is charged to that one's share of memory, which holds a few MiB for
-- each id and may hold 512.
fn cell id int, label str, parent int, m int, screen data.ScreenState, follows str, program str, client bool, role bool = {
  let i = data.ncells
  let share = if parent == data.NOPARENT then id else parent
  data.cells[i] = data.Cell { id = id, share = share, held = (1 + share % 97) * 1572864, limit = 536870912, parent = parent, machine = m, screen = screen, client = client, role = role, home = id == 3 }
  data.add (ref data.cells[i].label) label
  data.add (ref data.cells[i].follows) follows
  data.add128 (ref data.cells[i].program) program
  data.ncells = data.ncells + 1
}

-- The page of cell id: the same for every cell, the design's.
fn cellpage id int = {
  capability 1 "Clock" "Read"
  capability 2 "Channel" "Read + Write"
}

fn capability handle int, kind str, rights str = {
  let i = data.ncaps
  data.caps[i] = data.Capability { handle = handle }
  data.add (ref data.caps[i].kind) kind
  data.add (ref data.caps[i].rights) rights
  data.ncaps = i + 1
}

-- ---- Source ----

fn source = {
  let system = entry data.ROOT data.Namespace "System" "" "The system's own definitions, which every program has." ""
  entry system data.Function "print" "args" "Writes its arguments to the cell's log." ""
  entry system data.Function "clock" "-> int" "The time since the cell started, in ticks." ""
  let apps = entry data.ROOT data.Namespace "Apps" "" "Apps from others, added by hash." ""
  let notes = entry apps data.Program "Notes" "" "Notes, kept and found by any word in them." ""
  entry notes data.Function "main" "" "Shows the notes." "show notes"
  let mole = entry apps data.Program "MoleGame" "" "Whack the moles." ""
  entry mole data.Function "main" "" "Starts a round." "play ()"
  let anne = entry data.ROOT data.Namespace "AnneOS" "" "Anne's own desktop and the apps on it." ""
  let crash = entry anne data.Program "CrashReporter" "" "Shows a cell's fault record." ""
  entry crash data.Function "main" "" "Waits for a fault and shows it." "report (wait ())"
  let desktop = entry anne data.Program "Desktop" "" "Anne's desktop." ""
  entry desktop data.Function "main" "" "Holds the display." "lib.window \"Desktop\" ()"
  let lib = entry anne data.Namespace "lib" "" "What the apps of AnneOS share." ""
  entry lib data.Function "window" "title str, bar" "Opens a window with a title and a toolbar." ""
  let sweeper = entry anne data.Program "MineSweeper" "" "The mines of a board, found by flags." ""
  entry sweeper data.Function "main" "" "Plays a board." "lib.window \"Mine Sweeper\" board"
  let edit = entry anne data.Program "TextEdit" "" "A text editor with a brush." ""
  entry edit data.Persistent "starts" "int" "How many times Text Edit started." "persist starts int"
  entry edit data.Persistent "brushsize" "float" "The brush's size." "persist brushsize float"
  entry edit data.Function "main" "" "Markdown comment for the \"main\" node here" "starts = starts + 1\nbrushsize = brushsize + 0.5\ncommit starts brushsize\nprint \"settings: start \" starts \", brushsize \" brushsize \"\\n\"\nlib.window \"Text Edit\" toolbar"
  let bar = entry edit data.Namespace "toolbar" "" "Markdown comment for the \"toolbar\" namespace here" ""
  entry bar data.TypeDef "metrics" "rec" "The toolbar's measures." "type metrics = rec height int, gap int"
  entry bar data.Function "toolbar" "" "The toolbar: its buttons and the brush's size." "row metrics.gap {\n  button \"Bold\"\n  slider brushsize 1 64\n}"
  entry bar data.Function "helper" "x int -> int" "A helper of the toolbar's." "x * metrics.gap"
  entry edit data.Function "slider" "v ref float, lo float, hi float" "A slider from lo to hi." "drag v lo hi"
}

fn entry parent int, kind data.EntryKind, name str, sig str, comment str, text str -> int = {
  let i = data.nentries
  data.entries[i] = data.Entry { parent = parent, kind = kind }
  data.add (ref data.entries[i].name) name
  data.add (ref data.entries[i].sig) sig
  data.addtext (ref data.entries[i].comment) comment
  data.addtext (ref data.entries[i].text) text
  data.add (ref data.entries[i].source) (if kind == data.Function then SLIDER_HASH else MAIN_HASH)
  if kind == data.Function then data.add (ref data.entries[i].program) PROGRAM_HASH
  data.nentries = i + 1
  i
}

-- Entry i's edges: what its text names and what names it.
fn node i int = {
  let full = data.fullname i
  if data.same full "AnneOS.TextEdit.main" then {
    edge data.RefersTo data.Persistent "AnneOS.TextEdit.starts"
    edge data.RefersTo data.Persistent "AnneOS.TextEdit.brushsize"
    edge data.RefersTo data.Namespace "AnneOS.TextEdit.toolbar"
    edge data.RefersTo data.Function "AnneOS.lib.window"
    edge data.RefersTo data.Function "System.print"
    edge data.ReferredBy data.Program "AnneOS.TextEdit.APP"
  } else if data.same full "AnneOS.TextEdit.toolbar" then edge data.ReferredBy data.Function "AnneOS.TextEdit.main" else if data.same full "AnneOS.TextEdit.toolbar.toolbar" then {
    edge data.RefersTo data.TypeDef "AnneOS.TextEdit.toolbar.metrics"
    edge data.RefersTo data.Function "AnneOS.TextEdit.slider"
    edge data.RefersTo data.Persistent "AnneOS.TextEdit.brushsize"
    edge data.ReferredBy data.Function "AnneOS.TextEdit.main"
  } else if data.same full "AnneOS.MineSweeper.main" || data.same full "AnneOS.Desktop.main" then edge data.RefersTo data.Function "AnneOS.lib.window"
}

fn edge dir data.Direction, kind data.EntryKind, name str = {
  let i = data.nrefs
  data.refs[i] = data.Ref { dir = dir, kind = kind }
  data.add128 (ref data.refs[i].name) name
  data.nrefs = i + 1
}

-- ---- Threads ----

fn threads = {
  data.add (ref data.agent) "Claude"
  let main = thread "main" "What every cell runs unless it follows something else. Threads land here." data.Branch "14 min" MAIN_HASH
  data.shown[main].behind = 3
  thread "stable" "What a cell that follows stable runs: main, when it was last promoted." data.Branch "Yesterday" "5JxYb2nKqAtR8vWm3ZcLs7EdFgH9jUoN4pPq6Ai1Ve"
  let memory = thread "Text Edit's memory" "Why the cell's memory grows. A reload to main waits for you." data.Open "Just now" MAIN_HASH
  say memory data.Person 0 "Why does Text Edit's memory keep growing?"
  say memory data.Note 0 "Started thread from main"
  say memory data.Agent 0 "It keeps every brush stroke in toolbar and never drops one. main has a fix; this cell follows Brush size slider, which does not have it yet."
  say memory data.Person 0 "Move it to main"
  say memory data.Card 1234 "Reload Text Edit on MacBook M5 at main? The cell restarts and keeps its data."
  let slider = thread "Brush size slider" "Adds a slider for brush size to TextEdit's toolbar. Checks, and runs as Text Edit." data.Open "14 min" SLIDER_HASH
  say slider data.Person 0 "Add a slider for brush size to the toolbar"
  say slider data.Note 0 "Started thread from main"
  say slider data.Agent 0 "Changed toolbar and added slider. It checks, and runs as Text Edit on this computer."
  say slider data.Person 0 "let it go up to 64"
  say slider data.Agent 0 "Done."
  change slider data.Function "AnneOS.TextEdit.toolbar.toolbar" 1 1 false
  change slider data.Function "AnneOS.TextEdit.slider" 0 0 true
  let mole = thread "Mole Game start time" "Make Mole Game start faster." data.Open "2 hours" MAIN_HASH
  say mole data.Person 0 "Mole Game takes a second to start. Make it start faster."
  say mole data.Note 0 "Started thread from main"
  say mole data.Agent 0 "It loads every level before the first. I can load the first alone and the rest after it is on screen."
  let disk = thread "What uses the disk" "The three largest stores under Data, and which cells hold them." data.Open "Yesterday" MAIN_HASH
  say disk data.Person 0 "What uses the disk?"
  say disk data.Note 0 "Started thread from main"
  say disk data.Agent 0 "The three largest stores under Data are Notes' (1.2 GiB), Mole Game's (310 MiB) and Text Edit's (88 MiB)."
  let scores = thread "Mine Sweeper high scores" "Keeps the ten best times." data.Landed "Yesterday" MAIN_HASH
  say scores data.Person 0 "Keep the best times in Mine Sweeper"
  say scores data.Note 0 "Started thread from main"
  say scores data.Agent 0 "Mine Sweeper keeps the ten best times now. Merged into main."
  let search = thread "Notes search" "Finds a note by any word in it." data.Landed "Mon Nov 16" MAIN_HASH
  let fault = thread "Crash Reporter fault record" "Shows the fault record in place of a hex dump." data.Landed "Nov 10, 2026" MAIN_HASH
  let pi = thread "Mole Game on the Pi" "Draws at the Pi's 60 Hz." data.Landed "Nov 9, 2026" MAIN_HASH
  push data.landed pi
  push data.landed fault
  push data.landed search
  push data.landed scores
}

fn thread name str, summary str, state data.ThreadState, time str, source str -> int = {
  let t = data.threads.len
  var th = data.Thread { state = state }
  data.add (ref th.name) name
  data.addsummary (ref th.summary) summary
  if state != data.Branch then data.add (ref th.origin) "main"
  push data.threads th
  data.shown[t] = data.Shown { }
  data.add (ref data.shown[t].time) time
  data.add (ref data.shown[t].source) source
  data.add (ref data.shown[t].checks) "pass"
  t
}

fn say t int, who data.MessageAuthor, cell int, text str = {
  let author = if who == data.Agent || who == data.Card then "Claude" else if who == data.Note then "Home" else "Anne"
  if !data.post t who cell author text then print "home: the sample is larger than the store\n"
}

fn change t int, kind data.EntryKind, name str, added int, removed int, new bool = data.change t kind name added removed new false

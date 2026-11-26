-- tests.uidemo: the kit alone (docs/home.md 5). A
-- compositor client written with ui: a sidebar of twenty rows with icons
-- and indentation, where a click selects a row; a paragraph wrapped to the
-- main area's width; a field to type into, whose Enter shows what was
-- typed; a line that says how many records the last frame sent; and a
-- column of a hundred rows that the wheel scrolls. First it describes a
-- window of 2,000 elements 21 times, all new, ten times the same again
-- and ten times with one text changed, and prints what that took, the
-- kit's numbers of docs/measurements/home-kit.md. Then every frame prints
-- its records. It stays until the instance halts.
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1 gpu=2
-- _build/apps/compositor.g.bin _build/apps/gateway.bin _build/apps/gpu.bin,
-- _build/garden load _build/tests/uidemo.g.bin client, then garden input -f
-- tests/uidemo.input
-- run: uidemo: 2000 elements, new: build <us> us, layout <us> us, reconcile <us> us, <n> records
-- run: uidemo: 2000 elements, the same, mean of 10: build <us> us, layout <us> us, reconcile <us> us, 0 records; slowest <us> us
-- run: uidemo: 2000 elements, one changed, mean of 10: ... 1 records; slowest <us> us
-- run: uidemo: on screen
-- run: uidemo: frame <n>: <r> records, <p> puts, <d> deletes

-- What a list of apps shows of this program, and the program.
const APP App = App { name = "UI demo", about = "The kit's rows, scrolling, wrapped text and a field", main = prog main }

fn main = {
  var w = std.ui.window ()
  bench (ref w)
  std.ui.again ()
  var frame = 0
  loop {
    if std.ui.due () then {
      std.ui.frame (ref w) { screen () }
      frame = frame + 1
      if frame == 1 then print "uidemo: on screen\n"
      print "uidemo: frame " frame ": " std.ui.records " records, " std.ui.puts " puts, " std.ui.deletes " deletes\n"
      last = std.ui.records
    } else std.ui.handle (try recv w.inbox)
  }
}

-- ---- The screen ----

const WHITE u64 = 0x3C003C003C003C00
const BLACK u64 = 0x3C00000000000000
const PAPER u64 = 0x3C003B513B713B71
const SIDEBAR u64 = 0x3C003A993AC63AC6
const SELECTED u64 = 0x3C00386F389F389F
const HOVER u64 = 0x3C00399239C939C9
const INK u64 = 0x3C00236523652365
const QUIET u64 = 0x3C00312F312F312F
const LINE u64 = 0x3C0038DA390C390C
const STRIPE u64 = 0x3C003ABA3AE83AE8
const FIELD u64 = 0x3C003C003C003C00

-- The sidebar's rows.
const ROWS int = 20

global selected int = 0
global name std.ui.Field = std.ui.Field { }
global said std.ui.Field = std.ui.Field { }
global last int = 0

fn screen = {
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = std.ui.FILL, color = PAPER }
  sidebar ()
  std.ui.rule LINE
  page ()
  std.ui.close ()
}

-- Twenty rows, indented by depth: the selected one grey, the one held
-- down black with its icon and text white.
fn sidebar = {
  std.ui.open std.ui.Box { w = 240, h = std.ui.FILL, color = SIDEBAR, pad = 8, gap = 2 }
  std.ui.text "Garden" QUIET
  for i in 0..ROWS {
    let p = std.ui.press i std.ui.Box { row = true, w = std.ui.FILL, h = 24, padx = 8 + 16 * depth i, gap = 8, across = std.ui.Center }
    if p.clicked && selected != i then {
      selected = i
      std.ui.again ()
    }
    if p.held then std.ui.paint BLACK else if selected == i then std.ui.paint SELECTED else if p.hovered then std.ui.paint HOVER
    std.ui.icon (glyph i) p.held
    std.ui.text (label i) (if p.held then WHITE else INK)
    std.ui.close ()
  }
  std.ui.close ()
}

-- The main area: a heading, a paragraph, the field, the records line and
-- the scrolling column.
fn page = {
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, pad = 16, gap = 12 }
  std.ui.text (label selected) INK
  std.ui.para "Garden Home describes its window anew whenever something changed, by calling the kit: there is no tree of widgets that Home keeps and patches. The kit lays the description out, compares it with what the compositor holds, and sends the node records that differ. A word longer than a line, Supercalifragilisticexpialidociousandthensomemoretomakeitlonger, is broken where the line ends." QUIET
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, gap = 8, across = std.ui.Center }
  std.ui.text "Name" INK
  if std.ui.field 1 (ref name) std.ui.Box { w = std.ui.FILL, h = 24, padx = 6, pady = 4, color = FIELD } INK then {
    said = name
    std.ui.again ()
  }
  std.ui.close ()
  std.ui.text (if said.len == 0 then "Enter puts what the field holds here" else said.text[0..said.len]) QUIET
  std.ui.text (records ()) QUIET
  std.ui.rule LINE
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, scroll = true, color = WHITE }
  for i in 0..100 {
    std.ui.key i
    std.ui.open std.ui.Box { row = true, w = std.ui.FILL, h = 24, padx = 8, gap = 8, across = std.ui.Center, color = (if i % 2 == 0 then WHITE else STRIPE) }
    std.ui.icon std.ui.icons.File false
    std.ui.text (number "Row " i) INK
    std.ui.close ()
  }
  std.ui.close ()
  std.ui.close ()
}

-- The line of the records the last frame sent.
fn records -> buffer 64 byte = {
  var t = number "The last frame sent " last
  for c in " records" { push t c }
  t
}

-- s and then v in decimal.
fn number s str, v int -> buffer 64 byte = {
  var t = buffer 64 byte
  for c in s { push t c }
  var d = arr 20 byte
  var m = 20
  var x = v
  loop {
    m = m - 1
    d[m] = digit (x % 10)
    x = x / 10
    if x == 0 then break
  }
  for k in m..20 { push t d[k] }
  t
}

-- The sidebar's rows: a tree of three roots, each with what is under it.
fn depth i int -> int = if i == 0 || i == 8 || i == 10 then 0 else if i == 1 || i == 4 || i == 11 || i == 16 then 1 else 2

fn glyph i int -> std.ui.icons.Icon = if depth i == 0 then std.ui.icons.FolderOpen else if depth i == 1 then std.ui.icons.Folder else std.ui.icons.File
fn label i int -> str = if i == 0 then "Source" else if i == 1 then "apps" else if i == 2 then "compositor" else if i == 3 then "home" else if i == 4 then "tests" else if i == 5 then "clicker" else if i == 6 then "uidemo" else if i == 7 then "hello" else if i == 8 then "Data" else if i == 9 then "settings" else if i == 10 then "Instances" else if i == 11 then "this Mac" else if i == 12 then "compositor" else if i == 13 then "gateway" else if i == 14 then "gpu" else if i == 15 then "uidemo" else if i == 16 then "another" else if i == 17 then "init" else if i == 18 then "replicator" else "source"

-- ---- The kit's numbers ----

-- 2,000 elements described 21 times, each frame waited for: all new,
-- then ten times the same again, then ten times with one text changed;
-- the means of the last two and the slowest of each, in microseconds.
fn bench w ref std.ui.Window = {
  var sums = arr 6 int
  var worst = arr 2 int
  for round in 0..21 {
    std.ui.frame w { many round }
    while std.ui.inflight { std.ui.handle (try recv w.inbox) }
    let b = us std.ui.buildticks
    let l = us std.ui.layoutticks
    let r = us std.ui.reconcileticks
    if round == 0 then print "uidemo: " std.ui.count " elements, new: build " b " us, layout " l " us, reconcile " r " us, " std.ui.records " records\n" else {
      let k = if round <= 10 then 0 else 1
      sums[k * 3] = sums[k * 3] + b
      sums[k * 3 + 1] = sums[k * 3 + 1] + l
      sums[k * 3 + 2] = sums[k * 3 + 2] + r
      if b + l + r > worst[k] then worst[k] = b + l + r
      if round == 10 || round == 20 then {
        let what = if k == 0 then "the same" else "one changed"
        print "uidemo: " std.ui.count " elements, " what ", mean of 10: build " (sums[k * 3] / 10) " us, layout " (sums[k * 3 + 1] / 10) " us, reconcile " (sums[k * 3 + 2] / 10) " us, " std.ui.records " records; slowest " worst[k] " us\n"
      }
    }
  }
}

fn us t int -> int = t * 1000000 / hz ()

-- A column of 666 pressable rows, each an icon and a text: 1 + 1 + 666 * 3
-- elements with the root. From round 11 on, row 7's text changes every
-- round.
fn many round int = {
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL }
  for i in 0..666 {
    std.ui.press i std.ui.Box { row = true, w = std.ui.FILL, h = 20, gap = 4 }
    std.ui.icon std.ui.icons.File false
    std.ui.text (number (if round > 10 && i == 7 && round % 2 == 1 then "Changed " else "Element ") i) INK
    std.ui.close ()
  }
  std.ui.close ()
}

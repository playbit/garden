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
  use std.ui
  var w = ui.window ()
  bench (ref w)
  ui.again ()
  var frame = 0
  loop {
    if ui.due () then {
      ui.frame (ref w) { screen () }
      frame = frame + 1
      if frame == 1 then print "uidemo: on screen\n"
      print "uidemo: frame " frame ": " ui.records " records, " ui.puts " puts, " ui.deletes " deletes\n"
      last = ui.records
    } else ui.handle (try recv w.inbox)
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
global nametext arr 256 byte = arr 256 byte
global said arr 256 byte = arr 256 byte
global saidlen int = 0
global last int = 0

fn screen = {
  use std.ui
  ui.box ui.Box { row = true, w = ui.FILL, h = ui.FILL, color = PAPER } {
    sidebar ()
    ui.rule LINE
    page ()
  }
}

-- Twenty rows, indented by depth: the selected one grey, the one held
-- down black with its icon and text white.
fn sidebar = {
  use std.ui
  ui.box ui.Box { w = 240, h = ui.FILL, color = SIDEBAR, pad = 8, gap = 2 } {
    ui.text "Garden" QUIET
    for i in 0..ROWS {
      ui.press i ui.Box { row = true, w = ui.FILL, h = 24, padx = 8 + 16 * depth i, gap = 8, across = ui.Center, watch = true } { p =>
        if p.clicked && selected != i then {
          selected = i
          ui.again ()
        }
        if p.held then ui.paint BLACK else if selected == i then ui.paint SELECTED else if p.hovered then ui.paint HOVER
        ui.icon (glyph i) p.held
        ui.text (label i) (if p.held then WHITE else INK)
      }
    }
  }
}

-- The main area: a heading, a paragraph, the field, the records line and
-- the scrolling column.
fn page = {
  use std.ui
  ui.box ui.Box { w = ui.FILL, h = ui.FILL, pad = 16, gap = 12 } {
    ui.text (label selected) INK
    ui.para "Garden Home describes its window anew whenever something changed, by calling the kit: there is no tree of widgets that Home keeps and patches. The kit lays the description out, compares it with what the compositor holds, and sends the node records that differ. A word longer than a line, Supercalifragilisticexpialidociousandthensomemoretomakeitlonger, is broken where the line ends." QUIET
    ui.box ui.Box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
      ui.text "Name" INK
      if ui.field 1 (ref name) nametext ui.Box { w = ui.FILL, h = 24, padx = 6, pady = 4, color = FIELD } INK then {
        for i in 0..name.len { said[i] = nametext[i] }
        saidlen = name.len
        ui.again ()
      }
    }
    ui.text (if saidlen == 0 then "Enter puts what the field holds here" else said[0..saidlen]) QUIET
    ui.text (records ()) QUIET
    ui.rule LINE
    ui.box ui.Box { w = ui.FILL, h = ui.FILL, scroll = true, color = WHITE } {
      for i in 0..100 {
        ui.key i
        ui.box ui.Box { row = true, w = ui.FILL, h = 24, padx = 8, gap = 8, across = ui.Center, color = (if i % 2 == 0 then WHITE else STRIPE) } {
          ui.icon ui.icons.File false
          ui.text (number "Row " i) INK
        }
      }
    }
  }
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
    use std.ui
    ui.frame w { many round }
    while ui.inflight { ui.handle (try recv w.inbox) }
    let b = us ui.buildticks
    let l = us ui.layoutticks
    let r = us ui.reconcileticks
    if round == 0 then print "uidemo: " ui.count " elements, new: build " b " us, layout " l " us, reconcile " r " us, " ui.records " records\n" else {
      let k = if round <= 10 then 0 else 1
      sums[k * 3] = sums[k * 3] + b
      sums[k * 3 + 1] = sums[k * 3 + 1] + l
      sums[k * 3 + 2] = sums[k * 3 + 2] + r
      if b + l + r > worst[k] then worst[k] = b + l + r
      if round == 10 || round == 20 then {
        let what = if k == 0 then "the same" else "one changed"
        print "uidemo: " ui.count " elements, " what ", mean of 10: build " (sums[k * 3] / 10) " us, layout " (sums[k * 3 + 1] / 10) " us, reconcile " (sums[k * 3 + 2] / 10) " us, " ui.records " records; slowest " worst[k] " us\n"
      }
    }
  }
}

fn us t int -> int = t * 1000000 / cpuHz ()

-- A column of 666 pressable rows, each an icon and a text: 1 + 1 + 666 * 3
-- elements with the root. From round 11 on, row 7's text changes every
-- round.
fn many round int = {
  use std.ui
  ui.box ui.Box { w = ui.FILL, h = ui.FILL } {
    for i in 0..666 {
      ui.press i ui.Box { row = true, w = ui.FILL, h = 20, gap = 4 } {
        ui.icon ui.icons.File false
        ui.text (number (if round > 10 && i == 7 && round % 2 == 1 then "Changed " else "Element ") i) INK
      }
    }
  }
}

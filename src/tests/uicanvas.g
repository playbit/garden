-- tests.uicanvas: the kit's canvas (std.ui.canvas, docs/ui_plan.md 3.6)
-- with no compositor: each description's records and display lists
-- go into scene 0 of std.scene.store, the compositor's own, which
-- must take them.
--   ./run.sh incognito=1 _build/tests/uicanvas.g.bin
-- run: ui: more than 262144 bytes of draws on a canvas: the rest are not drawn
-- run: uicanvas: a canvas was one node with a list of three draws, drawn once for a version though its description ran twice, not at all when it moved, and anew when it came back; a list too long was cut at 1365 draws, which the log said once
-- run: uicanvas: of five canvases of 1041 draws a description drew four and the next the fifth, each once, and again so at their next version; a sixth, past the scene's megabyte, kept what it had and the program went on
-- run: ui: more than 1048576 bytes of canvases' lists in the scene: a canvas shows the list it had
-- run: uicanvas: a canvas in a kept block whose node lost its list was drawn at the next description, which kept no block, and a canvas beside it that had its list was not drawn again
-- run: uicanvas: a canvas in a kept block had its new version's list, and a new one its first, from a description that ran twice, and the later list where the runs had two versions; one whose key was a box's between had its list again; a box below nothing was one of no height and a draw with no number or no colour was not drawn; and a canvas in a box that moved by a curve was neither put nor drawn
-- run: uicanvas: a chart of 1000 marks as a canvas: one node, <n> us and <n> bytes all new, <n> us and <n> bytes with new data, <n> us when nothing changed
-- run: uicanvas: a chart of 1000 marks as elements: 1000 nodes, <n> us and <n> bytes all new, <n> us and <n> bytes with new data, <n> us when nothing changed
-- run: uicanvas: a canvas new in a description that was sent in two passes, for want of ids, had its list by the second, and nothing more was due
-- run: uicanvas: a canvas whose key was a box's came back where four others took a description's room, and had its list from the next; one after four canvases, and after 64, that have no node and took a description's room had its list from the next, which ran no block but its own, and nothing more was due
-- run: uicanvas: of 200 canvases new at every description and one after them whose version stayed, a description drew 64 from where the last ended: the one that stayed had its list at the fourth and was drawn once, and every other was drawn by then and twice by the eighth; of eight of 1041 draws, four a description, and one after them it had its list at the third; one that waited before a canvas with another key at every description was drawn at the next and that canvas with it, and nothing more was due; and one after two that were a canvas and a box in turn was drawn at the next, and the canvas of the two with it or a description later; and where a description that ran twice had another version for each of eight by its second run, the four it drew had what it drew, the one after the eight its list at the third, and each of the eight a list every other description, so too where every other description ran twice; and a canvas before the eight whose version was one its node had in a description's first run and another by its second, drawn once, did not keep the place: each of the eight was drawn three times or more in nine descriptions; and in a description sent in two passes the next drew from the first canvas that waited, one that had its node in the second pass
const INK u64 = 0x3C00000000000000

-- What the window shows: 0 one canvas, 1 five, 2 one in a kept block, 3
-- a chart as a canvas, 4 the chart as elements, 5 nothing, 6 4000 boxes
-- that are others at each version, under a canvas after the first, 7
-- one in a kept block of its own version, 8 one whose key a box has
-- while swap is set, 9 one of boxes with numbers a node does not carry,
-- 10 one in a box that moves by a curve, 11 four of 1041 draws and
-- after them one whose key a box has while swap is set, 12 four of 1041
-- draws, or 64 of one draw while many is set, in a box that clips to no
-- height, and after it one that shows, 13 two hundred of one draw in
-- ten rows and after them one whose version stays, 14 eight of 1041
-- draws and after them one whose version stays, 15 four of 1041 draws,
-- one of one draw and one whose key is another at each description
-- (fresh), 17 the four, two elements of which one is a canvas and the
-- other a box, the other way about at each description, and one of one
-- draw. Then the version of its canvas, whether the canvas is moved
-- aside, draws more than a list holds, whether the next description
-- asks to be run again, whether there is a sixth canvas, whether the
-- run after one that asked for it has the next version, and whether a
-- box has the canvas's key. With flips, modes 14 and 15 have a small
-- canvas before the others whose version is 1 in a description's first
-- run of two (first) and 2 otherwise. 18 four of 1041 draws, 4000 boxes
-- in a box whose key is the version's, a canvas whose key is fresh's
-- and one of one draw.
global mode int = 0

global version u64 = 1
global aside bool = false
global long bool = false
global twice bool = false
global sixth bool = false
global bump bool = false
global swap bool = false
global many bool = false
global nought f32 = 0

-- How many times each canvas's block ran, the width the text drawn
-- last had, and the last description's records and lists.
global runs arr 8 int = arr 8 int

-- How many times the block of each of mode 13's two hundred ran, or
-- of mode 14's eight, and which key mode 15's last canvas has.
global ran arr 200 int = arr 200 int

global fresh int = 0
global flips bool = false
global first bool = false
global wide int = 0
global puts int = 0
global lists int = 0
global full int = 0
global lastput std.scene.Node = std.scene.Node { kind = std.scene.Group }

-- The bytes of the ring's records a description's changes are.
global bytes int = 0

const MARKS int = 1000

-- How high mark i of the chart is at this version: 1 to 97 units.
fn high i int -> int = 1 + (i * 7 + int version * 13) % 97

fn view = {
  use std.ui std.ui.draw
  first = twice
  if twice then {
    twice = false
    ui.again ()
  } else if bump then {
    bump = false
    version = version + 1
  }
  match mode {
    0 => {
      ui.box ui.Box { padx = (if aside then 30 else 0) } {
        ui.canvas 1 200 100 version {
          runs[0] = runs[0] + 1
          draw.box 0 0 10 10 2 110
          wide = draw.text 4 20 "Hi" INK
          draw.box 20 0 10 10 0 111
          if long then { for _ in 0..1400 { draw.box 0 0 1 1 0 113 } }
        }
      }
    }
    1 => {
      for q in 0..(if sixth then 6 else 5) {
        ui.canvas (10 + q) 40 35 version {
          runs[1 + q] = runs[1 + q] + 1
          for i in 0..1041 { draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 (u64 (120 + q)) }
        }
      }
    }
    2 => {
      ui.memo 5 1 ui.Box { } {
        ui.canvas 6 20 20 1 {
          runs[6] = runs[6] + 1
          draw.box 0 0 5 5 0 130
        }
      }
      ui.canvas 7 20 20 1 {
        runs[7] = runs[7] + 1
        draw.box 0 0 5 5 0 131
      }
    }
    3 => {
      ui.canvas 20 MARKS 100 version {
        for i in 0..MARKS { draw.box (f32 i) (f32 (100 - high i)) 1 (f32 (high i)) 0 140 }
      }
    }
    4 => {
      ui.box ui.Box { row = true, h = 100, across = ui.End } {
        for i in 0..MARKS { ui.rect ui.Box { w = 1, h = high i, color = 140 } }
      }
    }
    6 => {
      if version > 1 then {
        ui.canvas 30 20 20 version {
          runs[0] = runs[0] + 1
          draw.box 0 0 5 5 0 150
        }
      }
      ui.key (40 + int version)
      ui.box ui.Box { } { for _ in 0..4000 { ui.rect ui.Box { w = 1, h = 1, color = 151 } } }
    }
    7 => {
      ui.memo 5 version ui.Box { } {
        ui.canvas 6 20 20 version {
          runs[6] = runs[6] + 1
          draw.box 0 0 5 5 0 (200 + version)
        }
      }
    }
    8 => {
      if swap then {
        ui.key 1
        ui.rect ui.Box { w = 20, h = 20, color = 160 }
      } else {
        ui.canvas 1 20 20 7 {
          runs[0] = runs[0] + 1
          draw.box 0 0 5 5 0 161
        }
      }
    }
    9 => {
      ui.canvas 1 20 20 version {
        draw.box 0 4 10 (-3) (-1) 170
        draw.box (nought / nought) 0 1 1 0 171
        draw.box 0 0 (nought / nought) 1 0 172
        draw.box 20000000 0 1 1 0 173
        draw.box (-20000000) 0 1 1 0 179
        draw.box 0 (nought / nought) 1 1 0 175
        draw.box 0 20000000 1 1 0 181
        draw.box 0 (-20000000) 1 1 0 182
        draw.box 0 0 1 1 0 0x7C00
        draw.box 0 0 1 1 0 0x7C000000
        draw.box 0 0 1 1 0 0x7C0000000000
        draw.box 0 0 1 20000000 0 176
        draw.box 0 0 1 1 20000000 177
        let _ = draw.text (nought / nought) 0 "x" INK
        draw.box 0 0 (-2) 6 0 178
        draw.box 0 0 1 1 0 174
      }
    }
    10 => {
      ui.box ui.Box { row = true } {
        ui.rect ui.Box { w = (if aside then 120 else 0) }
        ui.box ui.Box { curve = std.scene.EaseOut, duration = 300 } {
          ui.canvas 1 50 50 version {
            runs[0] = runs[0] + 1
            draw.box 0 0 5 5 0 180
          }
        }
      }
    }
    11 => {
      for q in 0..4 {
        ui.canvas (10 + q) 40 35 version {
          runs[1 + q] = runs[1 + q] + 1
          for i in 0..1041 { draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 (u64 (120 + q)) }
        }
      }
      if swap then {
        ui.key 1
        ui.rect ui.Box { w = 20, h = 20, color = 160 }
      } else {
        ui.canvas 1 20 20 7 {
          runs[0] = runs[0] + 1
          draw.box 0 0 5 5 0 161
        }
      }
    }
    12 => {
      ui.box ui.Box { h = 30 } {
        ui.rect ui.Box { h = 30 }
        ui.box ui.Box { clip = true, w = 50, h = ui.FILL } {
          for q in 0..(if many then 64 else 4) {
            ui.canvas (10 + q) 40 35 version {
              runs[1] = runs[1] + 1
              for i in 0..(if many then 1 else 1041) {
                draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 190
              }
            }
          }
        }
      }
      ui.canvas 1 20 20 version {
        runs[0] = runs[0] + 1
        draw.box 0 0 5 5 0 191
      }
    }
    13 => {
      for row in 0..10 {
        ui.box ui.Box { row = true } {
          for q in 0..20 {
            ui.canvas (10 + row * 20 + q) 4 4 version {
              ran[row * 20 + q] = ran[row * 20 + q] + 1
              draw.box 0 0 2 2 0 192
            }
          }
        }
      }
      ui.canvas 1 20 20 7 {
        runs[0] = runs[0] + 1
        draw.box 0 0 5 5 0 193
      }
    }
    14 | 15 => {
      if flips then {
        ui.canvas 9 6 6 (if first then 1 else 2) {
          runs[7] = runs[7] + 1
          draw.box 0 0 2 2 0 200
        }
      }
      for q in 0..(if mode == 14 then 8 else 4) {
        ui.canvas (10 + q) 40 35 version {
          ran[q] = ran[q] + 1
          for i in 0..1041 { draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 194 }
        }
      }
      ui.canvas 1 20 20 (if mode == 14 then 7 else version) {
        runs[0] = runs[0] + 1
        draw.box 0 0 5 5 0 195
      }
      if mode == 15 then {
        ui.canvas (1000 + fresh) 6 6 1 {
          runs[7] = runs[7] + 1
          draw.box 0 0 2 2 0 196
        }
      }
    }
    18 => {
      for q in 0..4 {
        ui.canvas (10 + q) 40 35 version {
          for i in 0..1041 { draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 201 }
        }
      }
      ui.key (40 + int version)
      ui.box ui.Box { } { for _ in 0..4000 { ui.rect ui.Box { w = 1, h = 1, color = 151 } } }
      ui.canvas (1000 + fresh) 6 6 1 {
        runs[7] = runs[7] + 1
        draw.box 0 0 2 2 0 202
      }
      ui.canvas 1 20 20 version {
        runs[0] = runs[0] + 1
        draw.box 0 0 5 5 0 203
      }
    }
    17 => {
      for q in 0..4 {
        ui.canvas (10 + q) 40 35 version {
          for i in 0..1041 { draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 197 }
        }
      }
      for q in 0..2 {
        if (fresh + q) % 2 == 0 then {
          ui.canvas (20 + q) 6 6 1 {
            runs[7] = runs[7] + 1
            draw.box 0 0 2 2 0 198
          }
        } else {
          ui.key (20 + q)
          ui.rect ui.Box { w = 6, h = 6, color = 160 }
        }
      }
      ui.canvas 1 20 20 version {
        runs[0] = runs[0] + 1
        draw.box 0 0 5 5 0 199
      }
    }
    _ => { }
  }
}

-- A description of the window: its records and its lists into the
-- scene, which must take each, but a list it has no room for (full):
-- the kit is told as a compositor's refusal tells it.
fn frame = {
  use std.ui std.scene std.scene.store
  puts = 0
  bytes = 0
  ui.describe { view () }
  ui.changes { remove id n payload =>
    puts = puts + 1
    if !remove then lastput = n
    bytes = bytes + (if remove then 32 else (16 + scene.NODE_BYTES + payload.len + 15) / 16 * 16)
    if remove then {
      if !store.delete 0 id then panic "uicanvas: FAILED: the scene has no node to delete\n"
    } else if store.put 0 n payload 0 scene.NoReason != scene.NoReason then panic "uicanvas: FAILED: the scene refused a record\n"
  }
  lists = ui.ndrawn
  for i in 0..ui.ndrawn {
    bytes = bytes + (24 + ui.drawns[i].len + 15) / 16 * 16
    let why = store.list 0 ui.drawns[i].id (ui.drawnbytes i) 0 ui.drawns[i].len
    if why == scene.BadFull then {
      full = full + 1
      ui.listfull ()
    } else if why != scene.NoReason then panic "uicanvas: FAILED: the scene refused a list\n"
  }
}

-- The scene's canvas number q, in the order of the nodes' ids: its
-- place among the store's nodes, or -1.
fn canvasat q int -> int = {
  use std.scene.store
  var left = q
  for i in 0..store.NODES {
    if store.nodes[i].used && store.nodes[i].n.kind == std.scene.Canvas then {
      if left == 0 then return i
      left = left - 1
    }
  }
  -1
}

-- Draw i of the list the scene keeps for the canvas at c.
fn drawof c int, i int -> std.scene.Node = {
  use std.scene
  let off = scene.store.nodes[c].listat + i * scene.NODE_BYTES
  try decode scene.Node scene.store.lists[0].bytes[off..off + scene.NODE_BYTES]
}

-- One canvas: a node of its size, with the three draws of its block
-- as the scene's list for it, a box, the run of a line and a second
-- box. The block is run once for a version: not at a description
-- that changes nothing, not when the canvas moves, which is a put of
-- its node alone, once when the version changes, which is a list
-- alone, and once when that description is run again. Draws past a
-- list's end are not in it, and the log says so. A canvas that was not
-- described has no node and no list, and is drawn when it is
-- described again, at the version it had.
fn one = {
  use std.scene.store std.scene std.ui
  frame ()
  var c = canvasat 0
  assert c >= 0 && canvasat 1 < 0 && runs[0] == 1 && lists == 1 && wide > 8
  assert store.nodes[c].n.w == 200 && store.nodes[c].n.h == 100 && store.nodes[c].n.x == 0 && store.nodes[c].listn == 3
  assert (drawof c 0).kind == scene.Box && (drawof c 0).w == 10 && (drawof c 0).color == 110 && (drawof c 0).radii[0] == 2
  let run = try decode scene.Node store.lists[0].bytes[store.nodes[c].listat + 192..store.nodes[c].listat + 384]
  assert run.kind == scene.GlyphRun && run.textsize == 24 && run.saidsize == 0 && run.x >= 4 && run.color == INK
  let last = try decode scene.Node store.lists[0].bytes[store.nodes[c].listat + 416..store.nodes[c].listat + 608]
  assert last.kind == scene.Box && last.x == 20 && last.color == 111 && store.nodes[c].listlen == 608
  frame ()
  assert puts == 0 && lists == 0 && runs[0] == 1 && !ui.changed
  aside = true
  frame ()
  assert puts == 1 && lists == 0 && runs[0] == 1 && store.nodes[c].n.x == 30 && store.nodes[c].listn == 3
  version = 2
  frame ()
  assert puts == 0 && lists == 1 && runs[0] == 2
  version = 3
  twice = true
  frame ()
  assert puts == 0 && lists == 1 && runs[0] == 3 && !twice && !ui.redraw
  long = true
  version = 4
  frame ()
  assert lists == 1 && runs[0] == 4 && store.nodes[c].listn == 1365 && (drawof c 0).color == 110 && ui.saiddrawlost
  frame ()
  assert lists == 0 && ui.saiddrawlost
  long = false
  version = 5
  frame ()
  assert lists == 1 && store.nodes[c].listn == 3 && store.lists[0].live == 608 && !ui.saiddrawlost
  mode = 5
  frame ()
  assert canvasat 0 < 0 && store.lists[0].live == 0 && lists == 0
  mode = 0
  frame ()
  c = canvasat 0
  assert c >= 0 && runs[0] == 6 && lists == 1 && store.nodes[c].listn == 3
  mode = 5
  frame ()
  print "uicanvas: a canvas was one node with a list of three draws, drawn once for a version though its description ran twice, not at all when it moved, and anew when it came back; a list too long was cut at 1365 draws, which the log said once\n"
}

-- Five canvases of 1041 draws, 199,872 bytes each, are less than a
-- scene keeps and more than a description has room to draw, which is
-- room for the longest list after what it drew: it draws four, and
-- the next description, which is due with nothing else changed, draws
-- the fifth. Each block is run once. So it is again when all five
-- have a new version: the fifth keeps the list it had for one
-- description, which is due. A sixth is past the megabyte a scene
-- keeps: its list is refused, it shows what it had, nothing, the log
-- says so, nothing more is due, and a refusal of a list's record from
-- a compositor is taken the same way.
fn five = {
  use std.scene.store std.scene std.ui
  mode = 1
  version = 1
  frame ()
  assert lists == 4 && ui.changed && canvasat 4 >= 0 && store.nodes[canvasat 4].listn == 0 && store.nodes[canvasat 3].listn == 1041
  frame ()
  assert lists == 1 && !ui.changed
  for q in 0..5 {
    assert runs[1 + q] == 1 && store.nodes[canvasat q].listn == 1041 && (drawof (canvasat q) 1040).color == u64 (120 + q)
  }
  frame ()
  assert lists == 0 && puts == 0
  version = 2
  frame ()
  assert lists == 4 && ui.changed && ui.redraw && runs[5] == 1
  frame ()
  assert lists == 1 && !ui.changed && !ui.redraw
  for q in 0..5 { assert runs[1 + q] == 2 && store.nodes[canvasat q].listn == 1041 }
  sixth = true
  frame ()
  assert lists == 1 && full == 1 && ui.saidfull && runs[6] == 1 && store.nodes[canvasat 5].listn == 0 && store.lists[0].live == 5 * 199872
  frame ()
  assert lists == 0 && full == 1 && runs[6] == 1 && !ui.changed
  scene.seq = 77
  ui.listwritten ()
  ui.handle (encode scene.Refused { kind = scene.MsgRefused, what = scene.RefusedRecord, seq = 77, reason = scene.BadFull })
  sixth = false
  mode = 5
  frame ()
  assert store.lists[0].live == 0
  runs[6] = 0
  print "uicanvas: of five canvases of 1041 draws a description drew four and the next the fifth, each once, and again so at their next version; a sixth, past the scene's megabyte, kept what it had and the program went on\n"
}

-- A canvas in a kept block (std.ui.memo) is not described while the
-- block is kept, so nothing asks whether its node has a list. When the
-- node is new and has none, as after the kit gave every node a new
-- id, the next description is due and keeps no block: the canvas is
-- drawn, and a canvas beside the block that has its list is not. The
-- node's loss is made here by hand.
fn kept = {
  use std.ui
  mode = 2
  frame ()
  assert runs[6] == 1 && runs[7] == 1 && lists == 2
  frame ()
  assert runs[6] == 1 && lists == 0 && !ui.changed
  let c = if (drawof (canvasat 0) 0).color == 130 then canvasat 0 else canvasat 1
  assert (drawof c 0).color == 130
  ui.sent[c + 1].listed = false
  ui.changed = true
  frame ()
  assert runs[6] == 1 && lists == 0 && ui.changed && ui.redraw
  frame ()
  assert runs[6] == 2 && runs[7] == 1 && lists == 1 && !ui.redraw
  frame ()
  assert runs[6] == 2 && runs[7] == 1 && lists == 0 && !ui.changed
  print "uicanvas: a canvas in a kept block whose node lost its list was drawn at the next description, which kept no block, and a canvas beside it that had its list was not drawn again\n"
}

-- A description that is run again (std.ui.again) gives a canvas the
-- list an earlier run of its block drew, where the later run kept the
-- block: at a new version, and when the canvas is new. When the
-- program has another version by the later run, the canvas is drawn
-- in both and has the later list. A key that was
-- a canvas's, then a box's, then the canvas's again has no list in the
-- scene, which made the node anew for the box: the canvas is drawn
-- again at the version it had. A box drawn with a width, a height or a
-- radius below nothing has none, and a draw with a place or a size
-- that is no number, or past what a node may carry, or with a red, a
-- green or a blue that is none, is not drawn: the scene takes the
-- list. A canvas in a box that goes to another place by a curve is
-- neither put nor drawn: the box's group is put, with its motion.
fn again = {
  use std.scene.store std.ui
  mode = 5
  frame ()
  runs[6] = 0
  mode = 7
  version = 1
  twice = true
  frame ()
  var c = canvasat 0
  assert c >= 0 && runs[6] == 1 && lists == 1 && store.nodes[c].listn == 1 && (drawof c 0).color == 201 && !ui.changed && !ui.redraw
  version = 2
  frame ()
  assert runs[6] == 2 && lists == 1 && (drawof c 0).color == 202
  version = 3
  twice = true
  frame ()
  assert runs[6] == 3 && lists == 1 && (drawof c 0).color == 203 && !ui.changed && !ui.redraw
  frame ()
  assert runs[6] == 3 && lists == 0 && puts == 0
  version = 4
  twice = true
  bump = true
  frame ()
  assert version == 5 && runs[6] == 5 && lists == 1 && (drawof c 0).color == 205 && !ui.changed && !ui.redraw
  frame ()
  assert runs[6] == 5 && lists == 0 && puts == 0
  mode = 5
  frame ()
  mode = 8
  runs[0] = 0
  frame ()
  assert runs[0] == 1 && lists == 1 && store.nodes[canvasat 0].listn == 1
  swap = true
  frame ()
  assert canvasat 0 < 0 && lists == 0
  swap = false
  frame ()
  c = canvasat 0
  assert c >= 0 && runs[0] == 2 && lists == 1 && store.nodes[c].listn == 1 && (drawof c 0).color == 161 && !ui.changed
  mode = 5
  frame ()
  mode = 9
  frame ()
  c = canvasat 0
  assert lists == 1 && store.nodes[c].listn == 3 && (drawof c 0).color == 170 && (drawof c 0).w == 10 && (drawof c 0).h == 0 && (drawof c 0).radii[0] == 0
  assert (drawof c 1).color == 178 && (drawof c 1).w == 0 && (drawof c 1).h == 6 && (drawof c 2).color == 174
  mode = 5
  frame ()
  mode = 10
  aside = false
  runs[0] = 0
  frame ()
  c = canvasat 0
  assert runs[0] == 1 && lists == 1 && store.nodes[c].n.x == 0
  aside = true
  frame ()
  assert puts == 1 && lists == 0 && runs[0] == 1 && lastput.kind == std.scene.Group && lastput.x == 120 && lastput.curve == std.scene.EaseOut && lastput.duration == 300 && store.nodes[c].n.x == 0 && store.nodes[c].listn == 1
  aside = false
  mode = 5
  frame ()
  print "uicanvas: a canvas in a kept block had its new version's list, and a new one its first, from a description that ran twice, and the later list where the runs had two versions; one whose key was a box's between had its list again; a box below nothing was one of no height and a draw with no number or no colour was not drawn; and a canvas in a box that moved by a curve was neither put nor drawn\n"
}

-- A description with more new nodes than ids are free is sent in two
-- passes, the second after the nodes that went gave their ids back
-- (std.ui.changes). A canvas that is new in it has its list by the
-- second, and nothing more is due.
fn swept = {
  mode = 6
  version = 1
  runs[0] = 0
  frame ()
  assert canvasat 0 < 0 && lists == 0
  version = 2
  frame ()
  let c = canvasat 0
  assert puts > 8000 && std.ui.dropped == 0 && c >= 0 && runs[0] == 1 && lists == 1 && !std.ui.redraw
  assert std.scene.store.nodes[c].listn == 1 && (drawof c 0).color == 150
  frame ()
  assert puts == 0 && lists == 0 && runs[0] == 1 && !std.ui.changed
  mode = 5
  version = 1
  frame ()
  print "uicanvas: a canvas new in a description that was sent in two passes, for want of ids, had its list by the second, and nothing more was due\n"
}

-- How many nodes the scene has.
fn nodes -> int = {
  var n = 0
  for i in 0..std.scene.store.NODES { if std.scene.store.nodes[i].used then n = n + 1 }
  n
}

-- The nodes the last cost's window added to the scene.
global added int = 0

-- The microseconds the window's description takes in mode m, the
-- scene's store taking its records, and the records' bytes: when all
-- of it is new, when the chart's data changed, the least of eight,
-- and when nothing changed, the least of eight.
fn cost m int -> int, int, int, int, int = {
  mode = 5
  frame ()
  added = nodes ()
  mode = m
  version = 100
  var t0 = cpuTicks ()
  frame ()
  let fresh = (cpuTicks () - t0) * 1000000 / cpuHz ()
  let all = bytes
  var changed = 0
  var sent = 0
  for i in 0..8 {
    version = version + 1
    t0 = cpuTicks ()
    frame ()
    let us = (cpuTicks () - t0) * 1000000 / cpuHz ()
    if i == 0 || us < changed then changed = us
    sent = bytes
  }
  var idle = 0
  for i in 0..8 {
    t0 = cpuTicks ()
    frame ()
    let us = (cpuTicks () - t0) * 1000000 / cpuHz ()
    assert bytes == 0
    if i == 0 || us < idle then idle = us
  }
  added = nodes () - added
  fresh, all, changed, sent, idle
}

-- What a chart costs its program as one canvas and as an element a
-- mark (docs/measurements/ui-canvas.md). The canvas is one node and
-- its list one record, and a description that changes nothing does
-- not run its block.
fn costs = {
  let fresh, all, changed, sent, idle = cost 3
  assert added == 1 && all == 208 + 32 + MARKS * 192 && sent == 32 + MARKS * 192
  print "uicanvas: a chart of " MARKS " marks as a canvas: one node, " fresh " us and " all " bytes all new, " changed " us and " sent " bytes with new data, " idle " us when nothing changed\n"
  let fresh2, all2, changed2, sent2, idle2 = cost 4
  assert added == MARKS && all2 == MARKS * 208 && sent2 == MARKS * 208
  print "uicanvas: a chart of " MARKS " marks as elements: " added " nodes, " fresh2 " us and " all2 " bytes all new, " changed2 " us and " sent2 " bytes with new data, " idle2 " us when nothing changed\n"
}

-- The scene's canvas that is w wide: its place among the store's
-- nodes, or -1.
fn sized w f32 -> int = {
  use std.scene.store
  for i in 0..store.NODES {
    if store.nodes[i].used && store.nodes[i].n.kind == std.scene.Canvas && store.nodes[i].n.w == w then return i
  }
  -1
}

-- A canvas that found no room in a description is drawn at the next,
-- which draws from it on. One whose key was a canvas's, then a box's,
-- comes back as a canvas in a description where four others have a new
-- version and take its room: its node has no list, the next description
-- is due and runs its block. One that shows after canvases that have no
-- node, in a box that clips to no height, whose blocks take a
-- description's room, the bytes of four lists or all 64 lists: the next
-- description runs its block and none of theirs, and nothing more is
-- due. A description in which none waits runs theirs again.
fn waits = {
  use std.scene.store std.ui
  mode = 5
  frame ()
  for q in 0..8 { runs[q] = 0 }
  mode = 11
  version = 1
  frame ()
  assert lists == 4 && ui.redraw && runs[0] == 0 && sized 20 >= 0 && store.nodes[sized 20].listn == 0
  frame ()
  assert lists == 1 && runs[0] == 1 && !ui.changed && store.nodes[sized 20].listn == 1
  swap = true
  frame ()
  assert lists == 0 && sized 20 < 0
  swap = false
  version = 2
  frame ()
  assert lists == 4 && runs[0] == 1 && ui.redraw && ui.changed && sized 20 >= 0 && store.nodes[sized 20].listn == 0
  frame ()
  assert lists == 1 && runs[0] == 2 && !ui.redraw && !ui.changed && store.nodes[sized 20].listn == 1 && runs[1] == 2
  frame ()
  assert lists == 0 && runs[0] == 2 && !ui.changed
  for way in 0..2 {
    mode = 5
    frame ()
    runs[0] = 0
    runs[1] = 0
    many = way == 1
    let hid = if many then 64 else 4
    mode = 12
    version = version + 1
    frame ()
    assert runs[1] == hid && runs[0] == 0 && lists == 0 && ui.redraw && ui.changed && canvasat 0 == sized 20 && canvasat 1 < 0
    frame ()
    assert runs[1] == hid && runs[0] == 1 && lists == 1 && !ui.redraw && !ui.changed && store.nodes[sized 20].listn == 1
    frame ()
    assert runs[1] == 2 * hid && runs[0] == 1 && lists == 0 && !ui.changed
  }
  many = false
  mode = 5
  frame ()
  print "uicanvas: a canvas whose key was a box's came back where four others took a description's room, and had its list from the next; one after four canvases, and after 64, that have no node and took a description's room had its list from the next, which ran no block but its own, and nothing more was due\n"
}

-- More canvases wait than two descriptions draw: two hundred, each with
-- a new version at every description, and after them one whose version
-- stays. A description draws 64 from where the last ended, so the last
-- canvas has its list at the fourth description, with the eight left of
-- the two hundred; each of the two hundred was drawn by then, and by
-- the eighth each was drawn twice and the one that stays not again. So
-- with lists of which four are a description's room: of eight with a
-- new version at every description and one after them that stays, the
-- last has its list at the third description, which draws from it on,
-- and the eight are drawn four a description. Four that take the room,
-- one more that waits and then a canvas whose key is another at every
-- description: the next description draws from the one that waits on,
-- so it and the new canvas are drawn and nothing more is due, where a
-- rule that knew a waiting canvas by its key drew the new one never and
-- left every description due. And four, then two elements of which one
-- is a canvas and the other a box, the other way about at each
-- description, then the one more: where the first of the two waited,
-- the next description draws the second and the one after them; where
-- the second waited, the next draws from its place, the first is before
-- it and has its list a description later. And a description that runs
-- twice (again) with another version for each of the eight by its
-- second run, the room spent in its first: the four it drew have what
-- it drew, a list of the version before, and still wait; the next draws
-- from the fifth, which it did not draw, and the third the one after
-- the eight, whose version stays. From then on a description draws
-- four, each of the eight every other time. So too where every other
-- description runs twice: the four that are only ever drawn at a
-- version they have no longer by the description's end have a list each
-- time all the same. Last, a small canvas before the eight whose
-- version is 1 in the first run of every description and 2 in its
-- second: the first description draws it at 1, and from then on its
-- node has that list in every first run and the eight spend the room,
-- so it waits at every description's end and is never drawn at 2. It is
-- the first that waits undrawn after the start, so the place comes to
-- it, and does not stay: the description after draws from the fifth of
-- the eight, and each of the eight is drawn every third description at
-- least, the first four again in the one the place spends on the small
-- canvas. And a description sent in two passes, for want of ids: four
-- take the room, 4000 boxes under a new key take the ids, and after
-- them are a canvas with a new key, which has its node in the second
-- pass only, and one with a new version. The next description draws
-- from the first of the two, which the first pass could not name, so
-- both have their lists from it and nothing more is due.
fn turns = {
  use std.scene.store std.ui
  mode = 5
  frame ()
  runs[0] = 0
  mode = 13
  for d in 0..8 {
    version = version + 1
    frame ()
    assert lists == (if d % 4 < 3 then 64 else if d == 3 then 9 else 8) && ui.redraw && runs[0] == (if d < 3 then 0 else 1)
    if d == 3 || d == 7 then {
      assert store.nodes[sized 20].listn == 1
      for c in 0..200 { assert ran[c] > d / 4 }
    }
  }
  mode = 5
  frame ()
  runs[0] = 0
  for q in 0..8 { ran[q] = 0 }
  mode = 14
  for d in 0..8 {
    version = version + 1
    frame ()
    assert lists == (if d == 2 then 1 else 4) && ui.redraw && runs[0] == (if d < 2 then 0 else 1)
  }
  assert store.nodes[sized 20].listn == 1
  for q in 0..8 { assert ran[q] >= 3 }
  for flip in 0..2 {
    mode = 5
    frame ()
    runs[0] = 0
    runs[7] = 0
    ran[0] = 0
    mode = 15 + 2 * flip
    for round in 0..2 {
      version = version + 1
      for d in 0..3 {
        fresh = fresh + 1
        frame ()
        assert runs[0] == round + (if d < 1 then 0 else 1)
        if flip == 0 then {
          assert lists == (if d == 0 then 4 else 3 - d) && ui.redraw == (d == 0)
          assert ran[0] == round + 1 && runs[7] == 2 * round + d
        } else {
          assert lists == (if d == 0 then 4 else if d == 1 then 1 + round else 1)
          assert ui.redraw == (d == 0 || d == 1 && round == 0)
          assert runs[7] == (if round == 0 then d / 2 else 1 + d)
        }
      }
      assert store.nodes[sized 20].listn == 1
    }
  }
  mode = 5
  frame ()
  runs[0] = 0
  mode = 14
  for q in 0..8 { ran[q] = 0 }
  for d in 0..6 {
    twice = true
    bump = true
    frame ()
    assert lists == (if d == 2 then 1 else 4) && ui.redraw && runs[0] == (if d < 2 then 0 else 1)
    assert store.nodes[sized 40].listn == 1041
  }
  for d in 0..4 {
    twice = d % 2 == 0
    bump = twice
    frame ()
    assert lists == 4 && ui.redraw && runs[0] == 1
  }
  for q in 0..8 { assert ran[q] >= 4 }
  assert store.nodes[sized 20].listn == 1
  mode = 5
  frame ()
  runs[0] = 0
  runs[7] = 0
  for q in 0..8 { ran[q] = 0 }
  mode = 14
  flips = true
  for _ in 0..9 {
    twice = true
    bump = true
    frame ()
  }
  flips = false
  assert runs[7] == 1 && runs[0] == 1 && store.nodes[sized 20].listn == 1
  for q in 0..8 { assert ran[q] >= 3 }
  mode = 5
  frame ()
  runs[0] = 0
  runs[7] = 0
  mode = 18
  for _ in 0..3 { frame () }
  assert runs[7] == 1 && runs[0] == 1 && !ui.redraw
  version = version + 1
  fresh = fresh + 1
  let before = puts
  frame ()
  assert lists == 4 && runs[7] == 1 && runs[0] == 1 && ui.redraw && puts > before + 8000
  frame ()
  assert lists == 2 && runs[7] == 2 && runs[0] == 2 && !ui.redraw
  mode = 5
  frame ()
  print "uicanvas: of 200 canvases new at every description and one after them whose version stayed, a description drew 64 from where the last ended: the one that stayed had its list at the fourth and was drawn once, and every other was drawn by then and twice by the eighth; of eight of 1041 draws, four a description, and one after them it had its list at the third; one that waited before a canvas with another key at every description was drawn at the next and that canvas with it, and nothing more was due; and one after two that were a canvas and a box in turn was drawn at the next, and the canvas of the two with it or a description later; and where a description that ran twice had another version for each of eight by its second run, the four it drew had what it drew, the one after the eight its list at the third, and each of the eight a list every other description, so too where every other description ran twice; and a canvas before the eight whose version was one its node had in a description's first run and another by its second, drawn once, did not keep the place: each of the eight was drawn three times or more in nine descriptions; and in a description sent in two passes the next drew from the first canvas that waited, one that had its node in the second pass\n"
}

fn main = {
  var name = arr 32 byte
  std.ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 800, h = 400 } name
  std.scene.store.make 0
  one ()
  five ()
  kept ()
  again ()
  costs ()
  swept ()
  waits ()
  turns ()
}

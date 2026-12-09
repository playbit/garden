-- tests.uicanvas: the kit's canvas (std.ui.canvas, docs/ui_plan.md 3.6)
-- with no compositor: each description's records and display lists
-- go into scene 0 of std.scene.store, the compositor's own, which
-- must take them.
--   ./run.sh incognito=1 _build/tests/uicanvas.g.bin
-- run: ui: more than 262144 bytes of draws on a canvas: the rest are not drawn
-- run: uicanvas: a canvas was one node with a list of three draws, drawn once for a version though its description ran twice, not at all when it moved, and anew when it came back; a list too long was cut at 1365 draws
-- run: uicanvas: of five canvases of 1041 draws a description drew four and the next the fifth, each once
-- run: uicanvas: a canvas in a kept block whose node lost its list was drawn at the next description, which kept no block, and a canvas beside it that had its list was not drawn again
-- run: uicanvas: a chart of 1000 marks as a canvas: one node, <n> us and <n> bytes all new, <n> us and <n> bytes with new data, <n> us when nothing changed
-- run: uicanvas: a chart of 1000 marks as elements: 1000 nodes, <n> us and <n> bytes all new, <n> us and <n> bytes with new data, <n> us when nothing changed
-- run: uicanvas: a canvas new in a description that was sent in two passes, for want of ids, had its list by the second, and nothing more was due
const INK u64 = 0x3C00000000000000

-- What the window shows: 0 one canvas, 1 five, 2 one in a kept block,
-- 3 a chart as a canvas, 4 the chart as elements, 5 nothing, 6 4000
-- boxes that are others at each version, under a canvas after the
-- first. Then the
-- version of its canvas, whether the canvas is moved aside, draws more
-- than a list holds, and whether the next description asks to be run
-- again.
global mode int = 0

global version u64 = 1
global aside bool = false
global long bool = false
global twice bool = false

-- How many times each canvas's block ran, the width the text drawn
-- last had, and the last description's records and lists.
global runs arr 8 int = arr 8 int

global wide int = 0
global puts int = 0
global lists int = 0

-- The bytes of the ring's records a description's changes are.
global bytes int = 0

const MARKS int = 1000

-- How high mark i of the chart is at this version: 1 to 97 units.
fn high i int -> int = 1 + (i * 7 + int version * 13) % 97

fn view = {
  use std.ui std.ui.draw
  if twice then {
    twice = false
    ui.again ()
  }
  if mode == 0 then {
    ui.box ui.Box { padx = (if aside then 30 else 0) } {
      ui.canvas 1 200 100 version {
        runs[0] = runs[0] + 1
        draw.box 0 0 10 10 2 110
        wide = draw.text 4 20 "Hi" INK
        draw.node std.scene.Node { kind = std.scene.Box, x = 20, w = 10, h = 10, color = 111, bordercolor = 112, border = 1 }
        if long then { for _ in 0..1400 { draw.box 0 0 1 1 0 113 } }
      }
    }
  } else if mode == 1 then {
    for q in 0..5 {
      ui.canvas (10 + q) 40 35 1 {
        runs[1 + q] = runs[1 + q] + 1
        for i in 0..1041 { draw.box (f32 (i % 40)) (f32 (i / 40)) 1 1 0 (u64 (120 + q)) }
      }
    }
  } else if mode == 2 then {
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
  } else if mode == 3 then {
    ui.canvas 20 MARKS 100 version {
      for i in 0..MARKS { draw.box (f32 i) (f32 (100 - high i)) 1 (f32 (high i)) 0 140 }
    }
  } else if mode == 4 then {
    ui.box ui.Box { row = true, h = 100, across = ui.End } {
      for i in 0..MARKS { ui.rect ui.Box { w = 1, h = high i, color = 140 } }
    }
  } else if mode == 6 then {
    if version > 1 then {
      ui.canvas 30 20 20 version {
        runs[0] = runs[0] + 1
        draw.box 0 0 5 5 0 150
      }
    }
    ui.key (40 + int version)
    ui.box ui.Box { } { for _ in 0..4000 { ui.rect ui.Box { w = 1, h = 1, color = 151 } } }
  }
}

-- A description of the window: its records and its lists into the
-- scene, which must take each.
fn frame = {
  use std.ui std.scene.store std.scene
  puts = 0
  bytes = 0
  ui.describe { view () }
  ui.changes { remove id n payload =>
    puts = puts + 1
    bytes = bytes + (if remove then 32 else (16 + scene.NODE_BYTES + payload.len + 15) / 16 * 16)
    if remove then {
      if !store.delete 0 id then panic "uicanvas: FAILED: the scene has no node to delete\n"
    } else if store.put 0 n payload 0 scene.NoReason != scene.NoReason then panic "uicanvas: FAILED: the scene refused a record\n"
  }
  lists = ui.ndrawn
  for i in 0..ui.ndrawn {
    bytes = bytes + (24 + ui.drawns[i].len + 15) / 16 * 16
    if store.list 0 ui.drawns[i].id (ui.drawnbytes i) 0 ui.drawns[i].len != scene.NoReason then panic "uicanvas: FAILED: the scene refused a list\n"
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
-- as the scene's list for it, a box, the run of a line and a box with
-- a border. The block is run once for a version: not at a description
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
  assert last.kind == scene.Box && last.x == 20 && last.border == 1 && last.bordercolor == 112 && store.nodes[c].listlen == 608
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
  assert lists == 1 && runs[0] == 4 && store.nodes[c].listn == 1365 && (drawof c 0).color == 110
  long = false
  version = 5
  frame ()
  assert lists == 1 && store.nodes[c].listn == 3 && store.lists[0].live == 608
  mode = 5
  frame ()
  assert canvasat 0 < 0 && store.lists[0].live == 0 && lists == 0
  mode = 0
  frame ()
  c = canvasat 0
  assert c >= 0 && runs[0] == 6 && lists == 1 && store.nodes[c].listn == 3
  mode = 5
  frame ()
  print "uicanvas: a canvas was one node with a list of three draws, drawn once for a version though its description ran twice, not at all when it moved, and anew when it came back; a list too long was cut at 1365 draws\n"
}

-- Five canvases of 1041 draws, 199,872 bytes each, are less than a
-- scene keeps and more than a description has room to draw, which is
-- room for the longest list after what it drew: it draws four, and
-- the next description, which is due with nothing else changed, draws
-- the fifth. Each block is run once.
fn five = {
  use std.scene.store std.ui
  mode = 1
  frame ()
  assert lists == 4 && ui.changed && canvasat 4 >= 0 && store.nodes[canvasat 4].listn == 0 && store.nodes[canvasat 3].listn == 1041
  frame ()
  assert lists == 1 && !ui.changed
  for q in 0..5 {
    assert runs[1 + q] == 1 && store.nodes[canvasat q].listn == 1041 && (drawof (canvasat q) 1040).color == u64 (120 + q)
  }
  frame ()
  assert lists == 0 && puts == 0
  mode = 5
  frame ()
  print "uicanvas: of five canvases of 1041 draws a description drew four and the next the fifth, each once\n"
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

fn main = {
  var name = arr 32 byte
  std.ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 800, h = 400 } name
  std.scene.store.make 0
  one ()
  five ()
  kept ()
  costs ()
  swept ()
}

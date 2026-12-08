-- run: scenesurface: a surface was placed over everything, kept on the display and out of its parent's clip; a new one ended the others but those it is in; an ended one stayed away until it was put anew; a fifth was refused; a key pressed while one showed was the compositor's until it was up
-- Surfaces in the scene store and host (cell/scene.h, "Surfaces"), with
-- no display: what a put takes, where a frame places a surface and what
-- a pick finds there, which surfaces a new one ends and who is to be
-- told, that an ended one is placed again only once it is deleted and
-- put anew, and which keys are the compositor's for an open chain.
-- A surface, a row of its that asks for input and one that does not:
-- there the surface takes the pointer itself.
-- Kept on the display: past the far edges, before the near ones, and
-- one longer than the display from the near end.
-- A surface in the surface is placed after it, and ends nothing.
-- Another surface that is in neither ends both, oldest first, and they
-- are placed no more, nor what is under them.
-- Put again it is the same surface, ended still; deleted and put anew
-- it is a new one, which ends the other.
-- Four surfaces a scene, the ended ones too.
-- A surface of another scene ends them all; and a host ends every one.
-- An end that did not go, its program's queue being full, is kept and
-- goes at the next telling, once though the surface was deleted, put
-- and ended again meanwhile; one whose surface was deleted since is
-- told to nobody. A frame is asked for once for what was ended. A list
-- of ends that is full of surfaces deleted since has room for the next.
-- An ended surface takes nothing of the pointer in the frame that still
-- shows it, and that frame is no chain. A scene's surfaces are counted
-- through deletes, a put as another kind and back, and a scene's end.
-- A scene that goes takes what was to be told of it. A surface deleted
-- and put anew since a frame is no row of that frame: it is no chain
-- and takes nothing there. And a frame made with no host, whose above
-- nobody set, is picked as tiles' rows.
global lone std.scene.store.Frame

fn main = {
  use std.scene.store std.scene std.scene.host sys.desktop
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  store.setperiod host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  store.make 0
  host.visible = 1
  let ok = scene.NoReason
  assert store.put 0 scene.Node { id = 1, kind = scene.Box, w = 200, h = 200, flags = scene.NODE_INPUT } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 2, kind = scene.Group, order = 1, x = 50, y = 60, w = 20, h = 20 } "" 0 ok == ok
  let menu = scene.Node { id = 10, parent = 2, kind = scene.Surface, x = 10, y = 20, w = 80, h = 40 }
  var bad = menu
  bad.flags = scene.NODE_INPUT
  assert store.put 0 bad "" 0 ok == scene.BadKind
  bad = menu
  bad.w = 0
  assert store.put 0 bad "" 0 ok == scene.BadKind
  bad = menu
  bad.color = 0x3C00000000000000
  assert store.put 0 bad "" 0 ok == scene.BadKind
  bad = menu
  bad.blur = 2
  assert store.put 0 bad "" 0 ok == scene.BadKind
  assert store.surfaces 0 == 0 && store.nends == 0
  host.compose 1 1 0 0 false 1 1 1 false
  let f = ref host.snapshots[1].frame
  assert f.rows.len == 2 && f.above == 2 && f.drawn == 2 && !host.chain ()
  let under = host.pickframe host.snapshots[1] 70 85 (-1)
  assert under.node == 1 && !under.above && (desktop.chained under).slot == 0
  let before = desktop.chainkey (pressed 31 1)
  assert store.put 0 menu "" 0 ok == ok
  assert store.put 0 scene.Node { id = 11, parent = 10, kind = scene.Box, w = 80, h = 20, color = 0x3C00000000000000, flags = scene.NODE_INPUT } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 12, parent = 10, kind = scene.Box, order = 1, y = 20, w = 80, h = 20, color = 0x3C00000000000000 } "" 0 ok == ok
  assert store.surfaces 0 == 1 && store.nends == 0
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows.len == 5 && f.above == 2 && f.drawn == 5 && host.chain ()
  assert f.rows[2].tree.node.id == 10 && f.rows[2].tree.x == 60 && f.rows[2].tree.y == 80 && f.rows[2].tree.visw == 80 && f.rows[2].tree.vish == 40
  assert f.rows[3].tree.node.id == 11 && f.rows[4].tree.node.id == 12 && f.rows[4].tree.y == 100 && f.rows[4].tree.visw == 80
  let first = host.pickframe host.snapshots[1] 70 85 (-1)
  let second = host.pickframe host.snapshots[1] 139 119 (-1)
  let out = host.pickframe host.snapshots[1] 20 20 (-1)
  assert first.node == 11 && first.above && second.node == 10 && second.above && out.node == 1 && !out.above
  assert (desktop.chained first).node == 11 && (desktop.chained out).slot < 0
  assert store.put 0 scene.Node { id = 3, kind = scene.Group, order = 2, w = 200, h = 200 } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 4, parent = 3, kind = scene.Group, w = 200, h = 200 } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 5, parent = 4, kind = scene.Group, w = 200, h = 200 } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 6, parent = 5, kind = scene.Group, w = 200, h = 200, flags = scene.NODE_SCROLL, contentw = 200, contenth = 900 } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 13, parent = 10, kind = scene.Group, order = 2, w = 80, h = 40, flags = scene.NODE_SCROLL, contentw = 80, contenth = 400 } "" 0 ok == ok
  host.compose 1 1 0 0 false 1 1 1 false
  let wheeled = host.pickframe host.snapshots[1] 70 85 0
  let beside = host.pickframe host.snapshots[1] 20 20 0
  assert wheeled.node == 13 && wheeled.above && beside.node == 6 && !beside.above && (desktop.chained beside).slot < 0
  assert store.delete 0 3 && store.delete 0 13
  host.compose 1 1 0 0 false 1 1 1 false
  var far = menu
  far.x = 190
  far.y = 180
  assert store.put 0 far "" 0 ok == ok
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows[2].tree.x == 116 && f.rows[2].tree.y == 156 && f.rows[3].tree.x == 116 && f.rows[4].tree.y == 176 && store.nends == 0
  far.x = -500
  far.y = -500
  far.w = 300
  assert store.put 0 far "" 0 ok == ok
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows[2].tree.x == 4 && f.rows[2].tree.y == 4 && f.rows[2].tree.visw == 196
  assert store.put 0 menu "" 0 ok == ok
  assert store.put 0 scene.Node { id = 20, parent = 10, kind = scene.Surface, x = 80, w = 50, h = 50 } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 21, parent = 20, kind = scene.Box, w = 50, h = 50, color = 0x3C00000000000000 } "" 0 ok == ok
  host.compose 1 1 0 0 false 1 1 1 false
  assert store.nends == 0 && f.rows.len == 7 && f.above == 2 && f.rows[5].tree.node.id == 20 && f.rows[5].tree.x == 140 && f.rows[5].tree.y == 80 && f.rows[6].tree.node.id == 21
  let inner = host.pickframe host.snapshots[1] 150 125 (-1)
  assert inner.node == 20 && inner.above
  assert store.put 0 scene.Node { id = 30, kind = scene.Surface, order = 2, x = 5, y = 5, w = 30, h = 30 } "" 0 ok == ok
  assert store.nends == 2 && store.ends[0].slot == 0 && store.ends[0].id == 10 && store.ends[1].id == 20 && store.surfaces 0 == 3
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows.len == 3 && f.rows[2].tree.node.id == 30 && host.chain ()
  store.nends = 0
  assert store.put 0 scene.Node { id = 22, parent = 20, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  assert store.nends == 1 && store.ends[0].id == 22 && store.isended 0 22 && !store.isended 0 30 && store.surfaces 0 == 4
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows.len == 3 && f.rows[2].tree.node.id == 30 && host.chain ()
  assert store.delete 0 22 && !store.isended 0 22 && store.surfaces 0 == 3
  store.nends = 0
  assert store.put 0 menu "" 0 ok == ok
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows.len == 3 && store.nends == 0
  assert store.delete 0 10 && store.surfaces 0 == 1
  assert store.put 0 menu "" 0 ok == ok
  assert store.nends == 1 && store.ends[0].id == 30
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows.len == 3 && f.rows[2].tree.node.id == 10
  assert store.put 0 scene.Node { id = 40, parent = 10, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  assert store.put 0 scene.Node { id = 41, parent = 40, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  assert store.surfaces 0 == 4 && store.nends == 1
  assert store.put 0 scene.Node { id = 42, parent = 41, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == scene.BadFull
  assert store.nodeof 0 42 < 0 && store.nends == 1
  host.compose 1 1 0 0 false 1 1 1 false
  assert f.rows.len == 5 && f.rows[3].tree.node.id == 40 && f.rows[4].tree.node.id == 41
  host.clients[1] = host.Client { used = true, gen = 1 }
  store.stamps[1] = store.Stamp { gen = 1 }
  store.make 1
  store.nends = 0
  assert store.put 1 scene.Node { id = 7, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  assert store.nends == 3 && store.ends[0].id == 10 && store.ends[1].id == 40 && store.ends[2].id == 41
  host.compose 1 1 0 0 false 1 1 1 false
  assert host.chain () && f.drawn - f.above == 1 && f.rows[f.above].slot == 1
  assert !before && desktop.chainkey (pressed 30 1) && desktop.chainkey (pressed 30 2) && desktop.chainkey (pressed 1 1) && desktop.chainkey (pressed 33 1) && !desktop.chainkey (pressed 800 1)
  assert !desktop.chainkey (pressed 31 2) && !desktop.chainkey (pressed 31 0)
  store.nends = 0
  let ended = store.endings
  let onx = f.rows[f.above].tree.visx + 1
  let ony = f.rows[f.above].tree.visy + 1
  assert (host.pickframe host.snapshots[1] onx ony (-1)).above
  store.endall ()
  assert !host.chain () && !(host.pickframe host.snapshots[1] onx ony (-1)).above
  assert store.nends == 1 && store.ends[0].slot == 1 && store.ends[0].id == 7 && store.endings == ended + 1
  store.endall ()
  assert store.nends == 1 && store.endings == ended + 1
  host.compose 1 1 0 0 false 1 1 1 false
  assert !host.chain () && f.above == f.drawn
  assert desktop.chainkey (pressed 30 2) && desktop.chainkey (pressed 30 0) && !desktop.chainkey (pressed 30 0) && !desktop.chainkey (pressed 30 1)
  assert desktop.chainkey (pressed 1 0) && !desktop.chainkey (pressed 1 1) && !desktop.chainkey (pressed 1 0)
  assert !desktop.chainkey (pressed 33 1) && !desktop.chainkey (pressed 33 0)
  let fwdtx, _ = channel host.Fwd
  var peers = host.PeerCaps { fwdtx = fwdtx }
  peers.txs[1] = Some (deaf ())
  host.dirty = false
  host.tellends peers
  assert host.dirty && store.nends == 1
  host.dirty = false
  host.tellends peers
  assert !host.dirty && store.nends == 1
  assert store.delete 1 7 && store.put 1 scene.Node { id = 7, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  store.endall ()
  assert store.nends == 1
  let tx, rx = channel scene.Msg 2
  peers.txs[1] = Some tx
  host.tellends peers
  assert host.dirty && store.nends == 0
  let heard = try decode scene.Ended (try recv rx)
  assert heard.kind == scene.MsgEnded && heard.node == 7 && select {
    recv rx _ => false
    default => true
  }
  assert store.put 1 scene.Node { id = 8, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  store.endall ()
  assert store.nends == 1 && store.ends[0].id == 8
  assert store.delete 1 8
  host.tellends peers
  assert store.nends == 0 && select {
    recv rx _ => false
    default => true
  }
  assert store.put 1 scene.Node { id = 8, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  for e in 0..store.ends.len { store.ends[e] = store.End { 0, u32 (200 + e) } }
  store.nends = store.ends.len
  store.endall ()
  assert store.nends == 1 && store.ends[0].slot == 1 && store.ends[0].id == 8
  store.clearnodes 1
  assert store.nends == 0 && store.surfaces 1 == 0
  for id in 1..5 {
    assert store.put 1 scene.Node { id = u32 id, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  }
  assert store.surfaces 1 == 4 && store.put 1 scene.Node { id = 5, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == scene.BadFull
  assert store.put 1 scene.Node { id = 2, kind = scene.Group, w = 9, h = 9 } "" 0 ok == ok && store.surfaces 1 == 3
  assert store.put 1 scene.Node { id = 5, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok && store.surfaces 1 == 4
  assert store.put 1 scene.Node { id = 2, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == scene.BadFull
  assert store.delete 1 3 && store.put 1 scene.Node { id = 2, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok && store.surfaces 1 == 4
  assert store.isopen 1 2 && !store.isopen 1 1 && !store.isopen 1 4 && !store.isopen 1 5 && !store.isopen 1 3
  store.clearnodes 1
  assert store.surfaces 1 == 0 && store.put 1 scene.Node { id = 4, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok && store.surfaces 1 == 1
  store.clearnodes 1
  assert store.put 1 scene.Node { id = 4, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  host.compose 1 1 0 0 false 1 1 1 false
  let anewx = f.rows[f.above].tree.visx + 1
  let anewy = f.rows[f.above].tree.visy + 1
  assert host.chain () && f.drawn - f.above == 1 && (host.pickframe host.snapshots[1] anewx anewy (-1)).above
  assert store.delete 1 4 && store.put 1 scene.Node { id = 4, kind = scene.Surface, w = 9, h = 9 } "" 0 ok == ok
  assert store.isopen 1 4 && !host.chain () && !(host.pickframe host.snapshots[1] anewx anewy (-1)).above
  host.compose 1 1 0 0 false 1 1 1 false
  assert host.chain () && (host.pickframe host.snapshots[1] anewx anewy (-1)).above
  store.clearnodes 1
  assert store.put 1 scene.Node { id = 1, kind = scene.Box, w = 100, h = 100, flags = scene.NODE_INPUT } "" 0 ok == ok
  store.open lone 1 1 1 1
  store.advance 1 1
  store.place lone 1 std.paint.Clip { 0, 0, 100, 100, 0 } 0
  lone.drawn = lone.rows.len
  assert lone.above == 0 && lone.drawn == 1 && store.pick lone 50 50 (-1) == 0
  store.clearnodes 1
  store.nends = 0
  print "scenesurface: a surface was placed over everything, kept on the display and out of its parent's clip; a new one ended the others but those it is in; an ended one stayed away until it was put anew; a fifth was refused; a key pressed while one showed was the compositor's until it was up\n"
}

-- A program's Channel that takes nothing: its reader is gone.
fn deaf -> wchan std.scene.Msg = {
  let tx, _ = channel std.scene.Msg 2
  tx
}

-- Key code as the input port says it: value 1 pressed, 2 repeated, 0 up.
fn pressed code u32, value i32 -> sys.InputRecord = sys.InputRecord { kind = sys.Key, code = code, value = value }

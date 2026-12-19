-- One quiet press and 1,000 descendants. Same source on both rings.
const BASE u64 = 0x3C00000000000000
const RED u64 = 0x3C00000000003C00
const BLUE u64 = 0x3C003C0000000000

global button u32 = 0
global child u32 = 0
global puts int = 0

fn describe hover u64 = {
  use std.ui std.scene
  ui.describe {
    ui.press 1 { w = 1280, h = 800, color = BASE } {
      for _ in 0..25 {
        ui.box { row = true, w = 1280, h = 32 } {
          for _ in 0..40 { ui.rect { w = 32, h = 32, color = BASE, hover = hover, pressed = (if hover == RED then BLUE else RED) } }
        }
      }
    }
  }
  puts = 0
  ui.changes { remove id n payload =>
    assert !remove && scene.store.put 0 n payload 0 scene.NoReason == scene.NoReason
    if n.flags & scene.NODE_INPUT != 0 then {
      assert n.flags & scene.NODE_QUIET != 0
      button = id
    } else if n.kind == scene.Box then child = id
    puts = puts + 1
  }
}

fn main = {
  use std.ui std.scene std.scene.host std.scene.store
  ui.start { kind = scene.MsgInfo, w = 1280, h = 800 }
  store.make 0
  host.mode = host.Mode { w = 1280, h = 800, period = 16666667 }
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  let m = try memcreate scene.RING_SIZE
  let v = try map m
  var write = 0
  var read = 0
  var change = 0
  var compose = 0
  var diff = 0
  var size = 0
  describe (u64 BASE)
  assert button != 0 && child != 0 && ui.nstates == 2000
  let i = store.node 0 child
  for round in 0..105 {
    let hover = if round % 2 == 0 then u64 RED else u64 BLUE
    let pressed = if hover == RED then u64 BLUE else u64 RED
    let start = cpuTicks ()
    describe hover
    assert puts == 0
    assert ui.nstates == 2000
    let sent = cpuTicks ()
    store v 8 (u64 0)
    for j in 0..ui.nstates { assert scene.trystate v ui.stateouts[j] }
    let wrote = cpuTicks ()
    size = int (load u64 v 8)
    var off = scene.RING_HEADER
    while off < scene.RING_HEADER + size {
      let r = try decode host.RecordHead v[off..off + 16]
      assert host.applied 0 r v (off + 16) (int r.size - 16) == scene.NoReason
      off = off + int r.size
    }
    let applied = cpuTicks ()
    if round >= 5 {
      diff = diff + (sent - start)
      write = write + (wrote - sent)
      read = read + (applied - wrote)
    }
    describe hover
    assert ui.nstates == 0 && puts == 0
    for phase in 0..4 {
      let h = if phase == 3 then u32 0 else button
      let p = if phase == 1 then button else u32 0
      let a = cpuTicks ()
      assert store.point 0 h p
      let b = cpuTicks ()
      let id = 4 * round + phase + 1
      host.compose id (u64 id) 0 0 false 1 1 1 false
      let c = cpuTicks ()
      assert !store.point 0 h p && host.snapshots[id % 2].frame.rows.len >= 1000
      assert (store.shown i).color == (if phase == 3 then BASE else if phase == 1 then pressed else hover)
      if round >= 5 {
        change = change + (b - a)
        compose = compose + (c - b)
      }
    }
  }
  print "ink bytes " size " diff/write/apply ns " (diff * 10000000 / cpuHz ()) " " (write * 10000000 / cpuHz ()) " " (read * 10000000 / cpuHz ()) " point/compose ns " (change * 2500000 / cpuHz ()) " " (compose * 2500000 / cpuHz ()) "\n"
}

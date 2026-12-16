-- The fixture creates typed host.Up Channels. Keep that scene adapter
-- here until the kit can open a G-created connection directly.
type Window = rec out wchan std.scene.host.Up, inbox rchan std.scene.Msg

type State = enum#u32 Closed#0 | Live#1 | Away#2 | Canceled#3 | Failed#4
type Action = enum#u32 Stay#0 | Join#1 | Close#2 | Back#3 | Pause#4 | Replace#5 | Leave#6
type Request = rec action Action, reply wchan bool

type Resources = rec
  window Window,
  drawing sketch.drawing.Drawing,
  second bool,
  ask wchan Request,
  status rchan State

-- No frame is outstanding here. Decide before presenting
-- so an approved exit never waits on another frame.
fn main resources Resources = {
  use std.scene sketch.client std.ui std.scene.host
  var r = resources
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try send r.window.out host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
  try send r.window.out host.Up { kind = u32 scene.MsgInfo }
  let info = try decode scene.Info (try recv r.window.inbox)
  ui.start info (arr 32 byte)
  second = r.second
  if second then client.ink = 2
  other = try recv r.status
  client.begin (ref r.drawing)
  print "sketch: scene " (int info.cell) " replayed " client.lines " strokes\n"
  loop {
    if ui.due () then {
      if client.dirty then publish (ref r.window)
      ui.describe {
        client.screen (if second then 0x3C003AD73B1A3B2C else client.SOFT) { controls () }
      }
      if let cmd = request then {
        request = None
        let reply, stop = channel bool 1
        try send r.ask Request { cmd, reply }
        if try recv stop then exit 0
      }
      ui.changes { remove id n text =>
        if remove then assert scene.trydelete bytes id else scene.put bytes n text
      }
      for i in 0..ui.nstates { assert scene.trystate bytes ui.stateouts[i] }
      try send r.window.out host.Up { kind = u32 scene.MsgPresent }
      ui.inflight = true
    }
    select {
      recv r.window.inbox msg => client.handle (ref r.drawing) (try msg)
      recv r.drawing.updates update => client.update (try update)
      recv r.status status => {
        other = try status
        ui.again ()
      }
    }
  }
}

-- Send an immutable copy only once per displayed frame. Identical
-- pixels name the same resource, including when erasing blank paper.
fn publish w ref Window = {
  use sketch.client std.scene sketch.drawing
  client.dirty = false
  let name = sha256 client.pixels[0..client.BYTES]
  if scene.samename client.image.name name then return
  let memory = try memcreate client.BYTES
  let bytes = try map memory
  std.blit bytes[0..client.BYTES] client.pixels[0..client.BYTES]
  let resource = scene.store.Resource { kind = u32 scene.ImageResource, w = u32 drawing.SIDE, h = u32 drawing.SIDE, format = scene.FORMAT_RGBA8, size = u64 client.BYTES, hash = name }
  try send w.out scene.host.Up { kind = u32 scene.MsgResource, resource = resource, object = Some (clone memory) }
  if client.image.w != 0 then try send w.out scene.host.Up { kind = u32 scene.MsgRelease, resource = scene.store.Resource { hash = client.image.name } }
  client.image = std.ui.image.Image { name, drawing.SIDE, drawing.SIDE }
}

global second bool
global other State
global request opt Action

fn button key int, label str, primary bool -> bool = {
  use sketch.client std.ui
  let p = ui.press key { row = true, h = 34, padx = 16, radius = 17, across = ui.Center, color = (if primary then client.BLUE else client.WHITE), hover = (if primary then client.INK else client.RULE) } { _ =>
    ui.title label (if primary then client.WHITE else client.INK)
  }
  p.clicked
}

fn controls = {
  use std.ui
  ui.text (if second then "Leo" else "Mira") 0x3C0033A1312F3040
  ui.rect { w = ui.FILL }
  match other {
    Live => {
      if button 1 "Pause" false then request = Some Pause
      if button 2 "Replace" false then request = Some Replace
      if button 3 "Leave" false then request = Some Leave
    }
    Closed => if button 5 (if second then "Join as Mira" else "Join as Leo") true then request = Some Join
    Away => {
      if button 6 (if second then "Close Mira" else "Close Leo") false then request = Some Close
      if button 7 (if second then "Resume Mira" else "Resume Leo") true then request = Some Back
    }
    Canceled => {
      ui.text (if second then "Mira closed" else "Leo closed") sketch.client.INK
      if button 8 "End outage" false then request = Some Back
    }
    Failed => if button 9 (if second then "Retry Mira" else "Retry Leo") true then request = Some Join
  }
}

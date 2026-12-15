-- The fixture creates typed host.Up Channels. Keep that scene adapter
-- here until the kit can open a G-created connection directly.
type Window = rec out wchan std.scene.host.Up, inbox rchan std.scene.Msg

type Controls = rec join opt wchan bool, joined opt rchan bool
type Resources = rec window Window, drawing sketch.drawing.Drawing, controls Controls

const REPLACE int = 1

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
  if let sendjoin = r.controls.join then {
    first = true
    r.controls.join = Some sendjoin
  } else client.ink = 2
  client.begin (ref r.drawing)
  loop {
    if ui.due () then {
      if client.dirty then publish (ref r.window)
      ui.describe {
        client.screen (if first then client.SOFT else 0x3C003AD73B1A3B2C) { controls () }
      }
      if request then {
        request = false
        if let join = r.controls.join then {
          try send join true
          r.controls.join = Some join
        }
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
      recv r.controls.joined status => {
        joined = try status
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

global first bool = false
global joined bool = false
global request bool = false

fn button key int, label str, primary bool -> bool = {
  use sketch.client std.ui
  let p = ui.press key { row = true, h = 34, padx = 16, radius = 17, across = ui.Center, color = (if primary then client.BLUE else client.WHITE), hover = (if primary then client.INK else client.RULE) } { _ =>
    ui.title label (if primary then client.WHITE else client.INK)
  }
  p.clicked
}

fn controls = {
  use std.ui
  ui.text (if first then "Mira" else "Leo") 0x3C0033A1312F3040
  ui.rect { w = ui.FILL }
  if first then {
    if joined then ui.title "Drawing together" sketch.client.INK else if button 1 "Join as Leo" true then {
      request = true
      joined = true
      ui.again ()
    }
  } else {
    if button 2 "Replace" false then exit REPLACE
    if button 3 "Leave" false then exit 0
  }
}

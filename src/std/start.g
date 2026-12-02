-- Optional service grants queued by init for an ordinary program. Each
-- service can take its grant once, in either order.
fn hasgrants -> bool

global readboot bool

type Grants = rec
  reading opt rchan bool,
  clip opt clipboard.Link,
  compartment opt clipboard.Link,
  sceneout opt wchan scene.Msg,
  scenein opt rchan scene.Msg

global grants Grants

fn read = {
  if readboot || !hasgrants () then return
  let state = ref grants
  if let waiting = state.reading then {
    state.reading = Some (clone waiting)
    let _ = recv waiting
    return
  }
  let done, waiting = channel bool
  state.reading = Some waiting
  let _, boot = endpoint gateway.Boot
  for next in boot {
    var g = next
    if g.kind != u32 sys.BootClient then break
    if g.flags == 0 then {
      grants.sceneout = g.send
      grants.scenein = g.recv
    } else if let tx = g.gpusend then if let rx = g.gpurecv then {
      if g.flags == 0x80000000 then {
        grants.clip = Some clipboard.Link { tx, rx }
      } else if g.flags == 0x20000000 then grants.compartment = Some clipboard.Link { tx, rx }
    }
  }
  readboot = true
  state.reading = None
  drop done
}
